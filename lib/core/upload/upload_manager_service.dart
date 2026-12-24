import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../api/api_client.dart';
import '../database/app_database.dart';
import '../notifications/notification_service.dart';
import '../utils/formatters.dart';

class UploadCancelToken {
  bool _cancelled = false;
  HttpClientRequest? _activeHttpRequest;

  bool get isCancelled => _cancelled;

  void attachRequest(HttpClientRequest request) {
    _activeHttpRequest = request;
  }

  void cancel() {
    _cancelled = true;
    try {
      _activeHttpRequest?.abort();
    } catch (_) {}
  }
}

class UploadItemOutcome {
  const UploadItemOutcome({
    required this.uploadId,
    required this.fileName,
    required this.succeeded,
    required this.duplicateSkipped,
    required this.cancelled,
    this.documentId,
    this.errorMessage,
  });

  final int uploadId;
  final String fileName;
  final bool succeeded;
  final bool duplicateSkipped;
  final bool cancelled;
  final int? documentId;
  final String? errorMessage;
}

typedef SingleUploadProgressCallback =
    void Function(int uploadedBytes, int totalBytes);

class UploadManagerService {
  UploadManagerService({
    required this.db,
    required this.notifications,
    required this.apiClient,
  });

  final AppDatabase db;
  final NotificationService notifications;
  final TrackProApiClient apiClient;

  final Map<int, UploadCancelToken> _activeTokens = {};

  bool isTaskActive(int uploadId) => _activeTokens.containsKey(uploadId);

  void cancelUpload(int uploadId) {
    _activeTokens[uploadId]?.cancel();
  }

  void cancelAllActive() {
    for (final token in _activeTokens.values) {
      token.cancel();
    }
  }

  /// Uploads a file from [sourcePath] into PrivateVault's local storage
  /// (and optionally streams it over HTTP multipart to the configured cloud
  /// server when [uploadToCloud] is true), reporting real byte-level progress
  /// and posting real Android system notifications.
  Future<UploadItemOutcome> uploadFile({
    required String sourcePath,
    required String originalName,
    required String mimeType,
    required String category,
    String? precomputedSha256,
    int? folderId,
    bool uploadToCloud = false,
    bool deleteSourceAfterLocalCommit = false,
    bool preventDuplicates = true,
    SingleUploadProgressCallback? onProgress,
  }) async {
    await db.initialize();
    final srcFile = File(sourcePath);
    if (!await srcFile.exists()) {
      throw FileSystemException('Source file is no longer available', sourcePath);
    }
    final sizeBytes = await srcFile.length();
    if (sizeBytes <= 0) {
      throw const FormatException('Cannot upload an empty (0-byte) file');
    }

    final sha256 =
        (precomputedSha256 != null && precomputedSha256.isNotEmpty)
        ? precomputedSha256
        : await _computeFileSha256(srcFile);

    final targetMode = uploadToCloud ? 'local_and_cloud' : 'local';

    // Duplicate prevention check
    if (preventDuplicates) {
      final existingDoc = await db.findDocumentBySha256(sha256);
      final existingByNameSize =
          existingDoc ??
          await db.findDocumentByNameAndSize(originalName, sizeBytes);
      if (existingByNameSize != null) {
        if (!uploadToCloud) {
          if (deleteSourceAfterLocalCommit) {
            try {
              await srcFile.delete();
            } catch (_) {}
          }
          return UploadItemOutcome(
            uploadId: 0,
            fileName: originalName,
            succeeded: true,
            duplicateSkipped: true,
            cancelled: false,
            documentId: existingByNameSize.id,
          );
        }
        final existingCloud = await db.findCompletedUploadBySha256(
          sha256,
          targetMode,
        );
        if (existingCloud != null) {
          return UploadItemOutcome(
            uploadId: existingCloud.id,
            fileName: originalName,
            succeeded: true,
            duplicateSkipped: true,
            cancelled: false,
            documentId: existingByNameSize.id,
          );
        }
      }
    }

    final uploadId = await db.createUploadRecord(
      fileName: originalName,
      sourcePath: sourcePath,
      mimeType: mimeType,
      category: category,
      sizeBytes: sizeBytes,
      target: targetMode,
      status: 'uploading',
      sha256Hash: sha256,
    );

    return _executeUploadTask(
      uploadId: uploadId,
      srcFile: srcFile,
      originalName: originalName,
      mimeType: mimeType,
      category: category,
      sizeBytes: sizeBytes,
      sha256: sha256,
      folderId: folderId,
      uploadToCloud: uploadToCloud,
      deleteSourceAfterLocalCommit: deleteSourceAfterLocalCommit,
      existingDocumentId: null,
      onProgress: onProgress,
    );
  }

  /// Retries a previously failed or cancelled upload task from `upload_history`.
  Future<UploadItemOutcome> retryUpload(
    int uploadId, {
    SingleUploadProgressCallback? onProgress,
  }) async {
    final record = await db.findUploadRecordById(uploadId);
    if (record == null) {
      throw StateError('Upload record not found');
    }

    File? srcFile;
    if (record.sourcePath != null && record.sourcePath!.isNotEmpty) {
      final candidate = File(record.sourcePath!);
      if (await candidate.exists()) {
        srcFile = candidate;
      }
    }
    if (srcFile == null && record.documentId != null) {
      final doc = await db.findDocumentById(record.documentId!);
      if (doc != null) {
        final docsDir = await getApplicationDocumentsDirectory();
        final vaultFile = resolveVaultFile(docsDir, doc.relativePath);
        if (await vaultFile.exists()) {
          srcFile = vaultFile;
        }
      }
    }
    if (srcFile == null) {
      await db.failUploadRecord(
        id: uploadId,
        errorMessage: 'Original source file is no longer available on disk',
      );
      return UploadItemOutcome(
        uploadId: uploadId,
        fileName: record.fileName,
        succeeded: false,
        duplicateSkipped: false,
        cancelled: false,
        errorMessage: 'Original source file is no longer available on disk',
      );
    }

    final sizeBytes = await srcFile.length();
    final sha = record.sha256Hash ?? await _computeFileSha256(srcFile);
    await db.updateUploadProgress(
      id: uploadId,
      uploadedBytes: 0,
      status: 'uploading',
    );

    return _executeUploadTask(
      uploadId: uploadId,
      srcFile: srcFile,
      originalName: record.fileName,
      mimeType: record.mimeType,
      category: record.category,
      sizeBytes: sizeBytes,
      sha256: sha,
      folderId: null,
      uploadToCloud: record.target != 'local',
      deleteSourceAfterLocalCommit: false,
      existingDocumentId: record.documentId,
      onProgress: onProgress,
    );
  }

  Future<UploadItemOutcome> _executeUploadTask({
    required int uploadId,
    required File srcFile,
    required String originalName,
    required String mimeType,
    required String category,
    required int sizeBytes,
    required String sha256,
    required int? folderId,
    required bool uploadToCloud,
    required bool deleteSourceAfterLocalCommit,
    required int? existingDocumentId,
    SingleUploadProgressCallback? onProgress,
  }) async {
    final token = UploadCancelToken();
    _activeTokens[uploadId] = token;
    File? tempPartFile;
    int? savedDocId = existingDocumentId;
    File? committedVaultFile;

    await notifications.requestPermissionIfNeeded();
    await notifications.notifyUploadProgress(
      uploadId: uploadId,
      fileName: originalName,
      percent: 0,
      description: uploadToCloud
          ? 'Saving locally & uploading to cloud...'
          : 'Saving into PrivateVault storage...',
    );

    try {
      final docsDir = await getApplicationDocumentsDirectory();

      // Phase 1: Chunked local storage write (unless already saved locally on a cloud retry)
      if (savedDocId == null) {
        final scope = db.userStorageScope;
        final targetDir = Directory(
          p.join(docsDir.path, 'vault_files', scope, category),
        );
        if (!await targetDir.exists()) {
          await targetDir.create(recursive: true);
        }
        final storedName = await _uniqueFileName(targetDir, originalName);
        final destination = File(p.join(targetDir.path, storedName));
        tempPartFile = File(
          p.join(
            targetDir.path,
            '.$storedName.${DateTime.now().microsecondsSinceEpoch}.part',
          ),
        );

        var written = 0;
        var lastNotifiedPct = -1;
        final sink = tempPartFile.openWrite();
        try {
          await for (final chunk in srcFile.openRead()) {
            if (token.isCancelled) {
              throw const _UploadCancelledException();
            }
            sink.add(chunk);
            written += chunk.length;
            final effectiveUploaded = uploadToCloud ? (written ~/ 2) : written;
            onProgress?.call(effectiveUploaded, sizeBytes);

            final pct = ((effectiveUploaded * 100) ~/ sizeBytes).clamp(0, 99);
            if (pct >= lastNotifiedPct + 12) {
              lastNotifiedPct = pct;
              await db.updateUploadProgress(
                id: uploadId,
                uploadedBytes: effectiveUploaded,
              );
              await notifications.notifyUploadProgress(
                uploadId: uploadId,
                fileName: originalName,
                percent: pct,
                description:
                    '${formatBytes(effectiveUploaded)} of ${formatBytes(sizeBytes)}',
              );
            }
          }
          await sink.flush();
        } finally {
          await sink.close();
        }

        if (token.isCancelled) {
          throw const _UploadCancelledException();
        }

        final verifiedLen = await tempPartFile.length();
        if (verifiedLen != sizeBytes) {
          throw FileSystemException(
            'Upload interrupted before all bytes were written',
            originalName,
          );
        }
        await tempPartFile.rename(destination.path);
        tempPartFile = null;
        committedVaultFile = destination;

        savedDocId = await db.importDocument(
          name: originalName,
          originalName: originalName,
          relativePath: p.posix.join(
            'vault_files',
            db.userStorageScope,
            category,
            storedName,
          ),
          mimeType: mimeType,
          sizeBytes: sizeBytes,
          category: category,
          folderId: folderId,
          sha256Hash: sha256,
        );

        // Persist vault file path in upload record so cloud retries still succeed
        // even after the temporary share-staging copy is cleaned up!
        await db.customStatement(
          'UPDATE upload_history SET document_id = ?, source_path = ? WHERE id = ?',
          [savedDocId, destination.path, uploadId],
        );

        if (deleteSourceAfterLocalCommit && srcFile.path != destination.path) {
          try {
            if (await srcFile.exists()) await srcFile.delete();
          } catch (_) {}
        }
      } else {
        final existingDoc = await db.findDocumentById(savedDocId);
        if (existingDoc != null) {
          committedVaultFile = resolveVaultFile(
            docsDir,
            existingDoc.relativePath,
          );
        }
      }

      // Phase 2: Real HTTP Multipart Streaming Upload when Cloud Upload is enabled
      if (uploadToCloud) {
        final fileForCloud = committedVaultFile ?? srcFile;
        await _streamToCloudBackend(
          uploadId: uploadId,
          file: fileForCloud,
          originalName: originalName,
          mimeType: mimeType,
          category: category,
          totalFileBytes: sizeBytes,
          token: token,
          onProgress: onProgress,
        );
      }

      await db.completeUploadRecord(
        id: uploadId,
        sizeBytes: sizeBytes,
        documentId: savedDocId,
        sha256Hash: sha256,
        preservedSourcePath: committedVaultFile?.path ?? srcFile.path,
      );
      onProgress?.call(sizeBytes, sizeBytes);

      final isImg = mimeType.startsWith('image/');
      await notifications.notifyUploadCompleted(
        uploadId: uploadId,
        fileName: originalName,
        description: uploadToCloud
            ? 'Saved to PrivateVault & synced to cloud (${formatBytes(sizeBytes)})'
            : 'Saved to PrivateVault (${formatBytes(sizeBytes)}) — Tap to open',
        docId: savedDocId,
        isImage: isImg,
      );

      return UploadItemOutcome(
        uploadId: uploadId,
        fileName: originalName,
        succeeded: true,
        duplicateSkipped: false,
        cancelled: false,
        documentId: savedDocId,
      );
    } on _UploadCancelledException {
      if (tempPartFile != null && await tempPartFile.exists()) {
        try {
          await tempPartFile.delete();
        } catch (_) {}
      }
      await db.cancelUploadRecord(uploadId);
      await notifications.cancel(notifications.uploadNotificationId(uploadId));
      return UploadItemOutcome(
        uploadId: uploadId,
        fileName: originalName,
        succeeded: false,
        duplicateSkipped: false,
        cancelled: true,
        documentId: savedDocId,
        errorMessage: 'Upload cancelled',
      );
    } catch (error) {
      if (tempPartFile != null && await tempPartFile.exists()) {
        try {
          await tempPartFile.delete();
        } catch (_) {}
      }
      final friendlyError = _formatNetworkOrIoError(error);
      await db.failUploadRecord(id: uploadId, errorMessage: friendlyError);
      await notifications.notifyUploadFailed(
        uploadId: uploadId,
        fileName: originalName,
        error: friendlyError,
      );
      return UploadItemOutcome(
        uploadId: uploadId,
        fileName: originalName,
        succeeded: false,
        duplicateSkipped: false,
        cancelled: false,
        documentId: savedDocId,
        errorMessage: friendlyError,
      );
    } finally {
      _activeTokens.remove(uploadId);
    }
  }

  Future<void> _streamToCloudBackend({
    required int uploadId,
    required File file,
    required String originalName,
    required String mimeType,
    required String category,
    required int totalFileBytes,
    required UploadCancelToken token,
    SingleUploadProgressCallback? onProgress,
  }) async {
    await apiClient.loadBaseUrl();
    final endpoint = Uri.parse('${apiClient.baseUrl}/api/files/upload');
    final boundary =
        '----PrivateVaultUpload${DateTime.now().microsecondsSinceEpoch}';

    final preamble = utf8.encode(
      '--$boundary\r\n'
      'Content-Disposition: form-data; name="category"\r\n\r\n'
      '$category\r\n'
      '--$boundary\r\n'
      'Content-Disposition: form-data; name="files"; filename="$originalName"\r\n'
      'Content-Type: $mimeType\r\n\r\n',
    );
    final epilogue = utf8.encode('\r\n--$boundary--\r\n');

    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 12);
    try {
      final req = await client.postUrl(endpoint);
      token.attachRequest(req);
      req.headers.set(
        HttpHeaders.contentTypeHeader,
        'multipart/form-data; boundary=$boundary',
      );
      req.contentLength = preamble.length + totalFileBytes + epilogue.length;

      final jwt = await apiClient.getToken();
      if (jwt != null && jwt.isNotEmpty) {
        req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $jwt');
      }

      req.add(preamble);
      var networkSent = 0;
      var lastPct = 50;
      await for (final chunk in file.openRead()) {
        if (token.isCancelled) {
          req.abort();
          throw const _UploadCancelledException();
        }
        req.add(chunk);
        await req.flush();
        networkSent += chunk.length;
        final combinedBytes =
            (totalFileBytes ~/ 2) + (networkSent ~/ 2);
        onProgress?.call(
          combinedBytes.clamp(0, totalFileBytes),
          totalFileBytes,
        );
        final pct = ((combinedBytes * 100) ~/ totalFileBytes).clamp(50, 99);
        if (pct >= lastPct + 10) {
          lastPct = pct;
          await db.updateUploadProgress(
            id: uploadId,
            uploadedBytes: combinedBytes,
          );
          await notifications.notifyUploadProgress(
            uploadId: uploadId,
            fileName: originalName,
            percent: pct,
            description:
                'Cloud upload: ${formatBytes(networkSent)} / ${formatBytes(totalFileBytes)}',
          );
        }
      }
      req.add(epilogue);

      final res = await req.close().timeout(const Duration(seconds: 30));
      final body = await utf8.decoder.bind(res).join();
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw HttpException(
          'Cloud server returned HTTP ${res.statusCode}${body.isEmpty ? "" : ": $body"}',
          uri: endpoint,
        );
      }
    } finally {
      client.close(force: token.isCancelled);
    }
  }

  String _formatNetworkOrIoError(Object error) {
    if (error is SocketException) {
      return 'Network disconnected or cloud server unreachable (${error.message}). Saved locally; tap Retry when online.';
    }
    if (error is TimeoutException) {
      return 'Connection timed out while uploading. Tap Retry when network is stable.';
    }
    if (error is HandshakeException) {
      return 'TLS connection failed (${error.message}).';
    }
    if (error is HttpException) {
      return error.message;
    }
    if (error is FileSystemException) {
      return error.message;
    }
    return '$error';
  }

  Future<String> _computeFileSha256(File file) async {
    final bytes = await file.readAsBytes();
    final digest = await Sha256().hash(bytes);
    return digest.bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  Future<String> _uniqueFileName(Directory dir, String originalName) async {
    final clean = p
        .basename(originalName)
        .replaceAll(RegExp(r'[\x00-\x1f]'), '_')
        .trim();
    final base = clean.isEmpty
        ? 'upload_${DateTime.now().millisecondsSinceEpoch}'
        : clean;
    final stem = p.basenameWithoutExtension(base);
    final ext = p.extension(base);
    var candidate = base;
    var index = 1;
    while (await File(p.join(dir.path, candidate)).exists()) {
      candidate = '${stem}_$index$ext';
      index++;
    }
    return candidate;
  }
}

class _UploadCancelledException implements Exception {
  const _UploadCancelledException();
}
