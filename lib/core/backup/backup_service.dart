import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:drift/drift.dart' show Variable;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../database/app_database.dart';
import '../security/vault_security.dart';

typedef BackupProgressCallback = void Function(double progress, String stage);

class BackupDocumentManifestItem {
  const BackupDocumentManifestItem({
    required this.id,
    required this.name,
    required this.originalName,
    required this.relativePath,
    required this.mimeType,
    required this.sizeBytes,
    required this.category,
    required this.isScanned,
    required this.isFavourite,
    required this.createdAtMs,
    this.folderId,
  });

  factory BackupDocumentManifestItem.fromJson(Map<String, dynamic> row) {
    return BackupDocumentManifestItem(
      id: (row['id'] as int?) ?? 0,
      name: (row['name'] as String?) ?? 'Document',
      originalName:
          (row['originalName'] as String?) ??
          (row['name'] as String?) ??
          'Document',
      relativePath: (row['relativePath'] as String?) ?? '',
      mimeType: (row['mimeType'] as String?) ?? 'application/octet-stream',
      sizeBytes: (row['sizeBytes'] as int?) ?? 0,
      category: (row['category'] as String?) ?? 'Other',
      isScanned: row['isScanned'] == true,
      isFavourite: row['isFavourite'] == true,
      createdAtMs:
          (row['createdAt'] as int?) ?? DateTime.now().millisecondsSinceEpoch,
      folderId: row['folderId'] as int?,
    );
  }

  final int id;
  final String name;
  final String originalName;
  final String relativePath;
  final String mimeType;
  final int sizeBytes;
  final String category;
  final bool isScanned;
  final bool isFavourite;
  final int createdAtMs;
  final int? folderId;
}

class BackupPreview {
  const BackupPreview({
    required this.documents,
    required this.folders,
    required this.passwords,
    required this.createdAt,
    required this.archiveSizeBytes,
    required this.integrityVerified,
    required this.manifestItems,
  });

  final int documents;
  final int folders;
  final int passwords;
  final DateTime createdAt;
  final int archiveSizeBytes;
  final bool integrityVerified;
  final List<BackupDocumentManifestItem> manifestItems;
}

class BackupRestoreSummary {
  const BackupRestoreSummary({
    required this.restoredFiles,
    required this.renamedDuplicates,
    required this.skippedExactDuplicates,
    required this.completeRestore,
  });

  final int restoredFiles;
  final int renamedDuplicates;
  final int skippedExactDuplicates;
  final bool completeRestore;
}

class BackupService {
  BackupService(this.db, this.security);
  final AppDatabase db;
  final VaultSecurity security;

  File _resolveVaultFile(Directory dir, String relativePath) {
    final segments = _validatedSegments(relativePath);
    return File(p.joinAll([dir.path, ...segments]));
  }

  Future<Directory> getLocalBackupsDirectory() async {
    final docsDir = await getApplicationDocumentsDirectory();
    final dir = Directory(
      p.join(docsDir.path, 'backups', db.userStorageScope),
    );
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  /// Creates an encrypted, integrity-checked `.pvault` archive.
  /// If [selectedDocumentIds] is provided, only those documents are packed.
  /// If [password] is null or empty, encrypts locally using the active vault
  /// master key (used for one-tap local & automatic backups).
  Future<Uint8List> createArchive(
    String? password, {
    Set<int>? selectedDocumentIds,
    BackupProgressCallback? onProgress,
  }) async {
    onProgress?.call(0.05, 'Preparing encryption keys...');
    final random = Random.secure();
    final salt = List<int>.generate(32, (_) => random.nextInt(256));
    final nonce = List<int>.generate(12, (_) => random.nextInt(256));

    final vaultKey = security.masterKey;
    if (vaultKey == null) {
      throw StateError('Unlock vault before creating a backup');
    }

    final useLocalKey = password == null || password.isEmpty;
    final encryptionKey = useLocalKey
        ? vaultKey
        : await security.deriveBackupKey(password, salt);

    onProgress?.call(0.15, 'Reading database metadata...');
    final dirs = await getApplicationDocumentsDirectory();
    final folderRows = await db.watchFolders().first;
    final allDocumentRows = await db.watchDocuments().first;
    final documentRows = selectedDocumentIds == null
        ? allDocumentRows
        : allDocumentRows
              .where((doc) => selectedDocumentIds.contains(doc.id))
              .toList();
    final passwordRows = await db.watchPasswords().first;
    final settingMap = await db.getAllSettings();
    final categoryRows = await db
        .customSelect(
          'SELECT id, name, type FROM categories WHERE user_id = ?',
          variables: [Variable.withInt(db.activeUserId)],
        )
        .get();
    final tagRows = await db
        .customSelect(
          'SELECT dt.id, dt.document_id, dt.tag FROM document_tags dt '
          'INNER JOIN documents d ON d.id = dt.document_id '
          'WHERE d.user_id = ?',
          variables: [Variable.withInt(db.activeUserId)],
        )
        .get();

    final files = <String, String>{};
    final fileHashes = <String, String>{};
    for (var i = 0; i < documentRows.length; i++) {
      final document = documentRows[i];
      final ratio = documentRows.isEmpty ? 1.0 : (i + 1) / documentRows.length;
      onProgress?.call(
        0.20 + (0.55 * ratio),
        'Packing ${document.name} (${i + 1}/${documentRows.length})...',
      );
      final normalizedRel = p.posix.joinAll(
        _validatedSegments(document.relativePath),
      );
      final file = _resolveVaultFile(dirs, normalizedRel);
      if (!await file.exists()) {
        throw FileSystemException(
          'A vault document is missing; backup was not created',
          file.path,
        );
      }
      final contents = await file.readAsBytes();
      final fileDigest = await Sha256().hash(contents);
      files[normalizedRel] = base64Url.encode(contents);
      fileHashes[normalizedRel] = base64Url.encode(fileDigest.bytes);
    }

    onProgress?.call(0.80, 'Computing integrity checksum...');
    final createdAtMs = DateTime.now().millisecondsSinceEpoch;
    final payloadMap = {
      'format': 'PrivateVault',
      'version': 3,
      'createdAt': createdAtMs,
      'selective': selectedDocumentIds != null,
      'vaultKey': base64Url.encode(vaultKey),
      'folders': folderRows
          .map(
            (r) => {
              'id': r.id,
              'name': r.name,
              'parentId': r.parentId,
              'isFavourite': r.isFavourite,
              'createdAt': r.createdAt.millisecondsSinceEpoch,
            },
          )
          .toList(),
      'documents': documentRows
          .map(
            (r) => {
              'id': r.id,
              'name': r.name,
              'originalName': r.originalName,
              'relativePath': p.posix.joinAll(
                _validatedSegments(r.relativePath),
              ),
              'mimeType': r.mimeType,
              'sizeBytes': r.sizeBytes,
              'folderId': r.folderId,
              'isFavourite': r.isFavourite,
              'isScanned': r.isScanned,
              'category': r.category,
              'createdAt': r.createdAt.millisecondsSinceEpoch,
              'updatedAt': r.updatedAt.millisecondsSinceEpoch,
            },
          )
          .toList(),
      'passwords': passwordRows.map((r) => r.toJson()).toList(),
      'settings': settingMap.entries
          .map((e) => {'key': e.key, 'value': e.value})
          .toList(),
      'categories': categoryRows
          .map(
            (r) => {
              'name': r.read<String>('name'),
              'type': r.read<String>('type'),
            },
          )
          .toList(),
      'tags': tagRows
          .map(
            (r) => {
              'documentId': r.read<int>('document_id'),
              'id': r.read<int>('id'),
              'tag': r.read<String>('tag'),
            },
          )
          .toList(),
      'files': files,
      'fileHashes': fileHashes,
    };

    final payloadBytes = utf8.encode(jsonEncode(payloadMap));
    final payloadSha256 = await Sha256().hash(payloadBytes);

    onProgress?.call(0.90, 'Encrypting archive...');
    final box = await AesGcm.with256bits().encrypt(
      payloadBytes,
      secretKey: SecretKey(encryptionKey),
      nonce: nonce,
    );
    final archive = jsonEncode({
      'magic': 'PVault',
      'version': 3,
      'createdAt': createdAtMs,
      'itemCount': documentRows.length,
      'kdf': useLocalKey ? 'VaultMasterKey' : 'Argon2id',
      'memory': 65536,
      'iterations': 3,
      'parallelism': 2,
      'salt': base64Url.encode(salt),
      'nonce': base64Url.encode(nonce),
      'payloadSha256': base64Url.encode(payloadSha256.bytes),
      'cipherText': base64Url.encode(box.cipherText),
      'mac': base64Url.encode(box.mac.bytes),
    });
    onProgress?.call(1.0, 'Backup ready');
    return utf8.encode(archive);
  }

  /// Creates and stores a backup directly inside app-private backup storage
  /// and records it in `backup_history`.
  Future<BackupRecordRow> createAndSaveLocalBackup({
    String? password,
    Set<int>? selectedDocumentIds,
    bool isAutomatic = false,
    BackupProgressCallback? onProgress,
  }) async {
    final bytes = await createArchive(
      password,
      selectedDocumentIds: selectedDocumentIds,
      onProgress: onProgress,
    );
    final preview = await previewArchive(bytes, password);
    final backupsDir = await getLocalBackupsDirectory();
    final prefix = isAutomatic ? 'auto_backup' : 'manual_backup';
    final fileName =
        '${prefix}_${DateTime.now().millisecondsSinceEpoch}.pvault';
    final outFile = File(p.join(backupsDir.path, fileName));
    await outFile.writeAsBytes(bytes, flush: true);

    if (isAutomatic) {
      await _pruneOldAutoBackups(backupsDir, keepLatest: 3);
    }

    final id = await db.recordBackup(
      fileName: fileName,
      filePath: outFile.path,
      sizeBytes: bytes.length,
      itemCount: preview.documents,
      isAutomatic: isAutomatic,
      successful: true,
    );
    final history = await db.watchBackupHistory().first;
    return history.firstWhere((r) => r.id == id);
  }

  Future<void> _pruneOldAutoBackups(
    Directory backupsDir, {
    int keepLatest = 3,
  }) async {
    final autoFiles = <File>[];
    await for (final entity in backupsDir.list()) {
      if (entity is File && p.basename(entity.path).startsWith('auto_backup_')) {
        autoFiles.add(entity);
      }
    }
    autoFiles.sort((a, b) => b.path.compareTo(a.path));
    for (final old in autoFiles.skip(keepLatest)) {
      try {
        await old.delete();
      } catch (_) {}
    }
  }

  static bool archiveRequiresPassword(Uint8List bytes) {
    final header = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    return header['kdf'] != 'VaultMasterKey';
  }

  Future<BackupPreview> previewArchive(Uint8List bytes, String? password) async {
    final header = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    final data = await _decryptAndVerifyArchive(bytes, password);
    final rawDocs = (data['documents'] as List).cast<Map<String, dynamic>>();
    final items = rawDocs.map(BackupDocumentManifestItem.fromJson).toList();
    final createdMs =
        (data['createdAt'] as int?) ??
        (header['createdAt'] as int?) ??
        DateTime.now().millisecondsSinceEpoch;
    return BackupPreview(
      documents: items.length,
      folders: (data['folders'] as List).length,
      passwords: (data['passwords'] as List).length,
      createdAt: DateTime.fromMillisecondsSinceEpoch(createdMs),
      archiveSizeBytes: bytes.length,
      integrityVerified: true,
      manifestItems: items,
    );
  }

  /// Restores either the complete backup (`selectedDocumentIds == null && replaceExisting == true`)
  /// OR merges selected (or all) files safely without overwriting existing duplicates!
  Future<BackupRestoreSummary> restoreArchive(
    Uint8List bytes,
    String? password, {
    Set<int>? selectedDocumentIds,
    bool replaceExisting = true,
    BackupProgressCallback? onProgress,
  }) async {
    onProgress?.call(0.10, 'Verifying archive integrity...');
    final data = await _decryptAndVerifyArchive(bytes, password);
    if (data['format'] != 'PrivateVault' ||
        (data['version'] != 1 && data['version'] != 2 && data['version'] != 3)) {
      throw const FormatException('Unsupported backup version');
    }

    if (selectedDocumentIds != null || !replaceExisting) {
      return _restoreSelectiveMerge(
        data,
        selectedDocumentIds: selectedDocumentIds,
        onProgress: onProgress,
      );
    }

    final restoredMasterKey =
        (data['version'] == 2 || data['version'] == 3) &&
            data['vaultKey'] != null
        ? base64Url.decode(data['vaultKey'] as String)
        : null;
    final previousMasterKey = security.masterKey;
    final dirs = await getApplicationDocumentsDirectory();
    final folders = (data['folders'] as List).cast<Map<String, dynamic>>();
    final documents = (data['documents'] as List).cast<Map<String, dynamic>>();
    final passwords = (data['passwords'] as List).cast<Map<String, dynamic>>();
    final files = (data['files'] as Map<String, dynamic>);
    final fileHashes =
        (data['fileHashes'] as Map<String, dynamic>?) ??
        const <String, dynamic>{};

    final scope = db.userStorageScope;
    final stagingRoot = Directory(
      p.join(
        dirs.path,
        '.pvault_restore_${scope}_${DateTime.now().microsecondsSinceEpoch}',
      ),
    );
    final stagedUserVault = Directory(
      p.join(stagingRoot.path, 'vault_files', scope),
    );
    final currentUserVault = Directory(
      p.join(dirs.path, 'vault_files', scope),
    );
    final oldUserVault = Directory(
      p.join(
        dirs.path,
        '.pvault_previous_${scope}_${DateTime.now().microsecondsSinceEpoch}',
      ),
    );
    var oldMoved = false;
    var stagedMoved = false;
    var databaseCommitted = false;
    var keyChanged = false;
    final remappedRelPaths = <int, String>{};
    try {
      await stagedUserVault.create(recursive: true);
      for (var i = 0; i < documents.length; i++) {
        final docRow = documents[i];
        onProgress?.call(
          0.20 +
              (0.50 *
                  ((i + 1) / (documents.isEmpty ? 1 : documents.length))),
          'Extracting files (${i + 1}/${documents.length})...',
        );
        final rawRel = docRow['relativePath'] as String;
        final origSegments = _validatedSegments(rawRel);
        final origPosix = p.posix.joinAll(origSegments);
        final encoded = files[origPosix] as String? ?? files[rawRel] as String?;
        if (encoded == null) {
          throw const FormatException(
            'Backup is missing a referenced document file',
          );
        }
        final content = base64Url.decode(encoded);
        final expectedHash = fileHashes[origPosix] as String?;
        if (expectedHash != null) {
          final actualDigest = await Sha256().hash(content);
          if (base64Url.encode(actualDigest.bytes) != expectedHash) {
            throw const FormatException(
              'File integrity verification failed during restore',
            );
          }
        }
        final category = (docRow['category'] as String?) ?? 'Other';
        final fileName = origSegments.last;
        final catDir = Directory(p.join(stagedUserVault.path, category));
        await catDir.create(recursive: true);
        var candidate = fileName;
        var suffix = 1;
        while (await File(p.join(catDir.path, candidate)).exists()) {
          candidate =
              '${p.basenameWithoutExtension(fileName)}_$suffix${p.extension(fileName)}';
          suffix++;
        }
        final destination = File(p.join(catDir.path, candidate));
        await destination.writeAsBytes(content, flush: true);
        remappedRelPaths[i] = p.posix.join(
          'vault_files',
          scope,
          category,
          candidate,
        );
      }

      if (restoredMasterKey != null) {
        await security.restoreMasterKey(restoredMasterKey);
        keyChanged = true;
      }
      await currentUserVault.parent.create(recursive: true);
      if (await currentUserVault.exists()) {
        await currentUserVault.rename(oldUserVault.path);
        oldMoved = true;
      }
      await stagedUserVault.rename(currentUserVault.path);
      stagedMoved = true;

      onProgress?.call(0.85, 'Restoring database records...');
      await db.deleteAllForRestore();
      await db.transaction(() async {
        final uid = db.activeUserId;
        final folderIdMap = <int, int>{};

        for (final row in folders) {
          final oldId = row['id'] as int?;
          final newId = await db.customInsert(
            'INSERT INTO folders(user_id, name, parent_id, is_favourite, created_at) VALUES (?, ?, NULL, ?, ?)',
            variables: [
              Variable.withInt(uid),
              Variable.withString((row['name'] as String?) ?? 'Folder'),
              Variable.withInt(row['isFavourite'] == true ? 1 : 0),
              Variable.withInt(
                (row['createdAt'] as int?) ??
                    DateTime.now().millisecondsSinceEpoch,
              ),
            ],
          );
          if (oldId != null) {
            folderIdMap[oldId] = newId;
          }
        }
        for (final row in folders.where((row) => row['parentId'] != null)) {
          final oldId = row['id'] as int?;
          final oldParent = row['parentId'] as int?;
          final newId = oldId == null ? null : folderIdMap[oldId];
          final newParent = oldParent == null ? null : folderIdMap[oldParent];
          if (newId != null && newParent != null) {
            await db.customStatement(
              'UPDATE folders SET parent_id = ? WHERE id = ? AND user_id = ?',
              [newParent, newId, uid],
            );
          }
        }
        for (var i = 0; i < documents.length; i++) {
          final row = documents[i];
          final oldFolderId = row['folderId'] as int?;
          final mappedFolderId =
              oldFolderId == null ? null : folderIdMap[oldFolderId];
          final normalizedRel = remappedRelPaths[i]!;
          await db.customStatement(
            'INSERT INTO documents(user_id, name, original_name, relative_path, mime_type, size_bytes, folder_id, is_favourite, is_scanned, category, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
            [
              uid,
              row['name'],
              row['originalName'] ?? row['name'],
              normalizedRel,
              row['mimeType'],
              row['sizeBytes'],
              mappedFolderId,
              row['isFavourite'] == true ? 1 : 0,
              row['isScanned'] == true ? 1 : 0,
              row['category'] ?? 'Other',
              row['createdAt'] ?? DateTime.now().millisecondsSinceEpoch,
              row['updatedAt'] ?? DateTime.now().millisecondsSinceEpoch,
            ],
          );
        }
        for (final row in passwords) {
          await db.customStatement(
            'INSERT INTO password_entries(user_id, title, username, email, encrypted_password, url, category, encrypted_notes, is_favourite, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
            [
              uid,
              row['title'],
              row['username'] ?? '',
              row['email'] ?? '',
              row['encryptedPassword'],
              row['url'] ?? '',
              row['category'] ?? 'General',
              row['encryptedNotes'] ?? '',
              row['isFavourite'] == true ? 1 : 0,
              row['createdAt'] ?? DateTime.now().millisecondsSinceEpoch,
              row['updatedAt'] ?? DateTime.now().millisecondsSinceEpoch,
            ],
          );
        }
        for (final row in (data['categories'] as List? ?? const [])) {
          await db.customStatement(
            'INSERT INTO categories(user_id, name, type) VALUES (?, ?, ?)',
            [uid, row['name'], row['type']],
          );
        }
      });
      for (final row in (data['settings'] as List? ?? const [])) {
        final k = row['key'] as String?;
        final v = row['value'] as String?;
        if (k != null && v != null) {
          await db.saveAppSetting(k, v);
        }
      }
      db.notifyTablesUpdated(const [
        'recent_files',
        'document_tags',
        'documents',
        'password_entries',
        'folders',
        'categories',
        'app_settings',
      ]);
      databaseCommitted = true;
      if (await oldUserVault.exists()) {
        await oldUserVault.delete(recursive: true);
      }
      onProgress?.call(1.0, 'Restore complete');
      return BackupRestoreSummary(
        restoredFiles: documents.length,
        renamedDuplicates: 0,
        skippedExactDuplicates: 0,
        completeRestore: true,
      );
    } catch (_) {
      if (!databaseCommitted) {
        if (keyChanged) {
          await security.restoreMasterKey(previousMasterKey);
        }
        if (stagedMoved && await currentUserVault.exists()) {
          await currentUserVault.delete(recursive: true);
        }
        if (oldMoved && await oldUserVault.exists()) {
          await oldUserVault.rename(currentUserVault.path);
        }
      }
      rethrow;
    } finally {
      if (await stagingRoot.exists()) await stagingRoot.delete(recursive: true);
    }
  }

  /// Selective / merge restore: restores selected files, preserving original names
  /// and metadata, skipping byte-identical duplicates, and safely renaming name collisions!
  Future<BackupRestoreSummary> _restoreSelectiveMerge(
    Map<String, dynamic> data, {
    Set<int>? selectedDocumentIds,
    BackupProgressCallback? onProgress,
  }) async {
    final dirs = await getApplicationDocumentsDirectory();
    final allDocs = (data['documents'] as List).cast<Map<String, dynamic>>();
    final targetDocs = selectedDocumentIds == null
        ? allDocs
        : allDocs
              .where((row) => selectedDocumentIds.contains(row['id'] as int?))
              .toList();
    final files = (data['files'] as Map<String, dynamic>);
    final fileHashes =
        (data['fileHashes'] as Map<String, dynamic>?) ??
        const <String, dynamic>{};

    final existingDocs = await db.watchDocuments().first;
    var restored = 0;
    var renamed = 0;
    var skippedExact = 0;

    for (var i = 0; i < targetDocs.length; i++) {
      final row = targetDocs[i];
      onProgress?.call(
        0.20 + (0.75 * ((i + 1) / (targetDocs.isEmpty ? 1 : targetDocs.length))),
        'Restoring ${row['name']} (${i + 1}/${targetDocs.length})...',
      );
      final rawRel = row['relativePath'] as String;
      final segments = _validatedSegments(rawRel);
      final posixRel = p.posix.joinAll(segments);
      final encoded = files[posixRel] as String? ?? files[rawRel] as String?;
      if (encoded == null) {
        throw FormatException('Missing file payload for ${row['name']}');
      }
      final content = base64Url.decode(encoded);
      final expectedHash = fileHashes[posixRel] as String?;
      if (expectedHash != null) {
        final actualDigest = await Sha256().hash(content);
        if (base64Url.encode(actualDigest.bytes) != expectedHash) {
          throw FormatException(
            'Integrity check failed for ${row['name']}',
          );
        }
      }

      final originalName =
          (row['originalName'] as String?) ?? (row['name'] as String);
      final displayName = (row['name'] as String?) ?? originalName;

      // Check if an identical file (same original name + byte content) already exists.
      var isExactDuplicate = false;
      for (final existing in existingDocs) {
        if (existing.sizeBytes == content.length &&
            existing.originalName.toLowerCase() == originalName.toLowerCase()) {
          final existingFile = _resolveVaultFile(dirs, existing.relativePath);
          if (await existingFile.exists()) {
            final existingBytes = await existingFile.readAsBytes();
            final d1 = await Sha256().hash(existingBytes);
            final d2 = await Sha256().hash(content);
            if (base64Url.encode(d1.bytes) == base64Url.encode(d2.bytes)) {
              isExactDuplicate = true;
              break;
            }
          }
        }
      }
      if (isExactDuplicate) {
        skippedExact++;
        continue;
      }

      final category = (row['category'] as String?) ?? 'Other';
      final scope = db.userStorageScope;
      final categoryDir = Directory(
        p.join(dirs.path, 'vault_files', scope, category),
      );
      await categoryDir.create(recursive: true);

      final desiredFileName = segments.last;
      final stem = p.basenameWithoutExtension(desiredFileName);
      final ext = p.extension(desiredFileName);
      var candidateFileName = desiredFileName;
      var suffix = 1;
      var wasRenamed = false;
      while (await File(p.join(categoryDir.path, candidateFileName)).exists()) {
        candidateFileName = '$stem ($suffix)$ext';
        suffix++;
        wasRenamed = true;
      }
      if (wasRenamed) renamed++;

      final outFile = File(p.join(categoryDir.path, candidateFileName));
      await outFile.writeAsBytes(content, flush: true);

      final restoredDisplayName = wasRenamed
          ? '${p.basenameWithoutExtension(displayName)} (${suffix - 1})${p.extension(displayName)}'
          : displayName;

      await db.importDocument(
        name: restoredDisplayName,
        originalName: originalName,
        relativePath: p.posix.join(
          'vault_files',
          scope,
          category,
          candidateFileName,
        ),
        mimeType:
            (row['mimeType'] as String?) ?? 'application/octet-stream',
        sizeBytes: content.length,
        category: category,
        isScanned: row['isScanned'] == true,
        createdAtMs: row['createdAt'] as int?,
      );
      restored++;
    }

    // Also restore non-destructive settings if missing
    final existingSettings = await db.getAllSettings();
    for (final s in (data['settings'] as List? ?? const [])) {
      final key = s['key'] as String?;
      final val = s['value'] as String?;
      if (key != null && val != null && !existingSettings.containsKey(key)) {
        await db.saveAppSetting(key, val);
      }
    }

    onProgress?.call(1.0, 'Restore complete');
    return BackupRestoreSummary(
      restoredFiles: restored,
      renamedDuplicates: renamed,
      skippedExactDuplicates: skippedExact,
      completeRestore: false,
    );
  }

  List<String> _validatedSegments(String relativePath) {
    if (relativePath.isEmpty ||
        relativePath.startsWith('/') ||
        relativePath.startsWith(r'\') ||
        relativePath.contains(':') ||
        p.isAbsolute(relativePath)) {
      throw const FormatException('Backup contains an invalid document path');
    }
    final segments = relativePath.split(RegExp(r'[\\/]+'));
    if (segments.length < 2 ||
        segments.first != 'vault_files' ||
        segments.any((s) => s.isEmpty || s == '.' || s == '..')) {
      throw const FormatException('Backup contains an invalid document path');
    }
    return segments;
  }

  Future<Map<String, dynamic>> _decryptAndVerifyArchive(
    Uint8List bytes,
    String? password,
  ) async {
    final header = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    final version = header['version'];
    final kdf = header['kdf'];
    if (header['magic'] != 'PVault' ||
        (version != 1 && version != 2 && version != 3) ||
        (kdf != 'Argon2id' && kdf != 'VaultMasterKey')) {
      throw const FormatException('Invalid or unsupported .pvault backup');
    }
    final salt = base64Url.decode(header['salt'] as String);
    final nonce = base64Url.decode(header['nonce'] as String);
    final cipherText = base64Url.decode(header['cipherText'] as String);
    final mac = base64Url.decode(header['mac'] as String);

    final List<int> key;
    if (kdf == 'VaultMasterKey') {
      final master = security.masterKey;
      if (master == null) {
        throw StateError('Vault must be unlocked to read local backup');
      }
      key = master;
    } else {
      if (password == null || password.isEmpty) {
        throw ArgumentError('Backup password is required for this archive');
      }
      key = await security.deriveBackupKey(password, salt);
    }

    late final List<int> clear;
    try {
      clear = await AesGcm.with256bits().decrypt(
        SecretBox(cipherText, nonce: nonce, mac: Mac(mac)),
        secretKey: SecretKey(key),
      );
    } on Exception {
      throw Exception(
        'Backup password is incorrect or the archive was modified',
      );
    }

    final expectedSha256 = header['payloadSha256'] as String?;
    if (expectedSha256 != null && expectedSha256.isNotEmpty) {
      final digest = await Sha256().hash(clear);
      if (base64Url.encode(digest.bytes) != expectedSha256) {
        throw const FormatException(
          'Backup payload checksum mismatch; archive is corrupted',
        );
      }
    }
    return jsonDecode(utf8.decode(clear)) as Map<String, dynamic>;
  }
}
