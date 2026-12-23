import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdfx/pdfx.dart';

class SharedIncomingFile {
  const SharedIncomingFile({
    required this.id,
    required this.batchId,
    required this.originalName,
    required this.stagedPath,
    required this.mimeType,
    required this.extension,
    required this.category,
    required this.sizeBytes,
    required this.sha256,
    required this.receivedAt,
  });

  factory SharedIncomingFile.fromMap(Map<Object?, Object?> map) {
    return SharedIncomingFile(
      id: (map['id'] as String?) ?? '',
      batchId: (map['batchId'] as String?) ?? '',
      originalName: (map['originalName'] as String?) ?? 'Shared_File',
      stagedPath: (map['stagedPath'] as String?) ?? '',
      mimeType: (map['mimeType'] as String?) ?? 'application/octet-stream',
      extension: (map['extension'] as String?) ?? 'FILE',
      category: (map['category'] as String?) ?? 'Other',
      sizeBytes: (map['sizeBytes'] as int?) ?? 0,
      sha256: (map['sha256'] as String?) ?? '',
      receivedAt: DateTime.fromMillisecondsSinceEpoch(
        (map['receivedAtMs'] as int?) ?? DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }

  final String id;
  final String batchId;
  final String originalName;
  final String stagedPath;
  final String mimeType;
  final String extension;
  final String category;
  final int sizeBytes;
  final String sha256;
  final DateTime receivedAt;

  bool get isImage {
    if (mimeType.startsWith('image/')) return true;
    final lower = originalName.toLowerCase();
    return lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.png') ||
        lower.endsWith('.webp') ||
        lower.endsWith('.gif') ||
        lower.endsWith('.bmp') ||
        lower.endsWith('.heic');
  }

  bool get isPdf =>
      mimeType == 'application/pdf' ||
      mimeType.contains('pdf') ||
      originalName.toLowerCase().endsWith('.pdf');
}

class SharedIncomingBatch {
  const SharedIncomingBatch({required this.files, required this.errors});

  final List<SharedIncomingFile> files;
  final List<String> errors;
}

class ShareReceiverService {
  ShareReceiverService() {
    _channel.setMethodCallHandler(_handleNativeCall);
  }

  static const MethodChannel _channel = MethodChannel(
    'com.privatevault/share_receiver',
  );

  final StreamController<SharedIncomingBatch> _batchController =
      StreamController<SharedIncomingBatch>.broadcast();
  final Map<String, File> _stagedThumbCache = {};
  final Map<String, Future<File?>> _inFlightThumbs = {};
  Future<void> _pdfQueue = Future<void>.value();

  Stream<SharedIncomingBatch> get onSharedBatchReceived =>
      _batchController.stream;

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    if (call.method == 'onSharedFilesReceived') {
      final raw = call.arguments;
      if (raw is Map) {
        final rawFiles = raw['files'];
        final rawErrors = raw['errors'];
        final files = rawFiles is List
            ? rawFiles
                  .whereType<Map>()
                  .map(
                    (m) => SharedIncomingFile.fromMap(
                      Map<Object?, Object?>.from(m),
                    ),
                  )
                  .where((f) => f.id.isNotEmpty && f.stagedPath.isNotEmpty)
                  .toList()
            : <SharedIncomingFile>[];
        final errors = rawErrors is List
            ? rawErrors.whereType<String>().toList()
            : <String>[];
        _batchController.add(SharedIncomingBatch(files: files, errors: errors));
      }
    }
  }

  Future<List<SharedIncomingFile>> getPendingSharedFiles() async {
    try {
      final raw = await _channel.invokeMethod<List<Object?>>(
        'getPendingSharedFiles',
      );
      if (raw == null) return const [];
      return raw
          .whereType<Map>()
          .map((m) => SharedIncomingFile.fromMap(Map<Object?, Object?>.from(m)))
          .where((f) => f.id.isNotEmpty && f.stagedPath.isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<void> removePendingSharedFiles(
    List<String> ids, {
    bool deleteFiles = true,
  }) async {
    if (ids.isEmpty) return;
    try {
      await _channel.invokeMethod<void>('removePendingSharedFiles', {
        'ids': ids,
        'deleteFiles': deleteFiles,
      });
    } catch (_) {}
  }

  Future<void> clearAllPendingSharedFiles({bool deleteFiles = true}) async {
    try {
      await _channel.invokeMethod<void>('clearAllPendingSharedFiles', {
        'deleteFiles': deleteFiles,
      });
    } catch (_) {}
  }

  /// Generates & caches PDF first-page thumbnails and resized image previews
  /// for staged incoming shared files before upload.
  Future<File?> getStagedPreviewThumbnail(SharedIncomingFile item) {
    if (!item.isImage && !item.isPdf) return Future<File?>.value(null);
    final cached = _stagedThumbCache[item.id];
    if (cached != null && cached.existsSync()) {
      return Future<File?>.value(cached);
    }
    final active = _inFlightThumbs[item.id];
    if (active != null) return active;

    final fut = _renderStagedThumbnail(item);
    _inFlightThumbs[item.id] = fut;
    fut.whenComplete(() => _inFlightThumbs.remove(item.id));
    return fut;
  }

  Future<File?> _renderStagedThumbnail(SharedIncomingFile item) async {
    try {
      final source = File(item.stagedPath);
      if (!await source.exists() || await source.length() == 0) return null;

      final tempRoot = await getTemporaryDirectory();
      final dir = Directory(p.join(tempRoot.path, 'shared_thumbs'));
      if (!await dir.exists()) await dir.create(recursive: true);
      final thumbFile = File(p.join(dir.path, 'share_${item.id}.jpg'));
      if (await thumbFile.exists() && await thumbFile.length() > 0) {
        _stagedThumbCache[item.id] = thumbFile;
        return thumbFile;
      }

      Uint8List? bytes;
      if (item.isPdf) {
        final completer = Completer<Uint8List?>();
        _pdfQueue = _pdfQueue.then((_) async {
          PdfDocument? doc;
          PdfPage? page;
          try {
            doc = await PdfDocument.openFile(source.path);
            if (doc.pagesCount < 1) {
              completer.complete(null);
              return;
            }
            page = await doc.getPage(1);
            final scale = 340.0 / (page.width > 0 ? page.width : 340.0);
            final rendered = await page.render(
              width: (page.width * scale).clamp(180.0, 520.0),
              height: (page.height * scale).clamp(180.0, 720.0),
              format: PdfPageImageFormat.jpeg,
              backgroundColor: '#FFFFFF',
              quality: 82,
            );
            completer.complete(rendered?.bytes);
          } catch (_) {
            if (!completer.isCompleted) completer.complete(null);
          } finally {
            try {
              await page?.close();
            } catch (_) {}
            try {
              await doc?.close();
            } catch (_) {}
          }
        });
        bytes = await completer.future;
      } else if (item.isImage) {
        final raw = await source.readAsBytes();
        bytes = await Isolate.run<Uint8List?>(() {
          final decoded = img.decodeImage(raw);
          if (decoded == null) return null;
          final resized = decoded.width >= decoded.height
              ? img.copyResize(
                  decoded,
                  width: decoded.width > 340 ? 340 : decoded.width,
                )
              : img.copyResize(
                  decoded,
                  height: decoded.height > 340 ? 340 : decoded.height,
                );
          return Uint8List.fromList(img.encodeJpg(resized, quality: 82));
        });
      }

      if (bytes == null || bytes.isEmpty) return null;
      await thumbFile.writeAsBytes(bytes, flush: true);
      _stagedThumbCache[item.id] = thumbFile;
      return thumbFile;
    } catch (_) {
      return null;
    }
  }

  void dispose() {
    _batchController.close();
  }
}
