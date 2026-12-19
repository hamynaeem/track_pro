import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../database/app_database.dart';
import '../security/vault_security.dart';
import 'api_client.dart';

class MigrationResult {
  MigrationResult({
    required this.foldersMigrated,
    required this.documentsMigrated,
    required this.passwordsMigrated,
    required this.skippedDuplicates,
  });

  final int foldersMigrated;
  final int documentsMigrated;
  final int passwordsMigrated;
  final int skippedDuplicates;
}

class SyncMigrationService {
  SyncMigrationService({
    required this.db,
    required this.api,
    required this.security,
    FlutterSecureStorage? storage,
  }) : _storage = storage ?? const FlutterSecureStorage();

  final AppDatabase db;
  final TrackProApiClient api;
  final VaultSecurity security;
  final FlutterSecureStorage _storage;

  static const String _migratedKey = 'trackpro_sqlite_migrated_v1';

  Future<bool> isMigrated() async =>
      (await _storage.read(key: _migratedKey)) == 'true';

  /// Safely migrates existing local SQLite data to PostgreSQL without deleting
  /// local SQLite records, and skips duplicates already present on the server.
  Future<MigrationResult> migrateLocalToBackend() async {
    int foldersMigrated = 0;
    int documentsMigrated = 0;
    int passwordsMigrated = 0;
    int skippedDuplicates = 0;

    // 1. Migrate folders
    final localFolders = await db.watchFolders().first;
    final remoteFolders = await api.listFolders();
    final remoteFolderByName = <String, int>{
      for (final f in remoteFolders) f['name'] as String: f['id'] as int,
    };
    final folderIdMap = <int, int>{};

    for (final folder in localFolders) {
      if (remoteFolderByName.containsKey(folder.name)) {
        folderIdMap[folder.id] = remoteFolderByName[folder.name]!;
        skippedDuplicates++;
      } else {
        final created = await api.createFolder(folder.name);
        folderIdMap[folder.id] = created['id'] as int;
        remoteFolderByName[folder.name] = created['id'] as int;
        foldersMigrated++;
      }
    }

    // 2. Migrate documents + physical files
    final dirs = await getApplicationDocumentsDirectory();
    final localDocs = await db.watchDocuments().first;
    final remoteDocsResp = await api.listFiles();
    final remoteDocs = (remoteDocsResp['items'] as List<dynamic>? ?? []);
    final remoteDocKeys = remoteDocs
        .map((d) => '${d['original_name']}:${d['size_bytes']}')
        .toSet();

    for (final doc in localDocs) {
      final key = '${doc.originalName}:${doc.sizeBytes}';
      if (remoteDocKeys.contains(key)) {
        skippedDuplicates++;
        continue;
      }
      final file = File(p.join(dirs.path, doc.relativePath));
      if (!await file.exists()) continue;
      final bytes = await file.readAsBytes();
      final targetFolderId =
          doc.folderId != null ? folderIdMap[doc.folderId] : null;
      if (doc.isScanned) {
        await api.uploadScannedDocuments(
          [(filename: doc.originalName, bytes: bytes, contentType: doc.mimeType)],
          folderId: targetFolderId,
          category: doc.category,
        );
      } else {
        await api.uploadFiles(
          [(filename: doc.originalName, bytes: bytes, contentType: doc.mimeType)],
          folderId: targetFolderId,
          category: doc.category,
        );
      }
      remoteDocKeys.add(key);
      documentsMigrated++;
    }

    // 3. Migrate password vault entries (only when vault is unlocked)
    if (security.isUnlocked) {
      final localPasswords = await db.watchPasswords().first;
      final remotePasswords = await api.listVaultEntries();
      final remotePwKeys = remotePasswords
          .map((p) => '${p['title']}:${p['username']}:${p['url']}')
          .toSet();

      for (final entry in localPasswords) {
        final key = '${entry.title}:${entry.username}:${entry.url}';
        if (remotePwKeys.contains(key)) {
          skippedDuplicates++;
          continue;
        }
        final plainPassword = await security.decryptText(entry.encryptedPassword);
        final plainNotes = entry.encryptedNotes.isNotEmpty
            ? await security.decryptText(entry.encryptedNotes)
            : '';
        await api.createVaultEntry({
          'title': entry.title,
          'username': entry.username,
          'email': entry.email,
          'password': plainPassword,
          'url': entry.url,
          'category': entry.category,
          'notes': plainNotes,
          'is_favourite': entry.isFavourite,
        });
        remotePwKeys.add(key);
        passwordsMigrated++;
      }
    }

    await _storage.write(key: _migratedKey, value: 'true');
    return MigrationResult(
      foldersMigrated: foldersMigrated,
      documentsMigrated: documentsMigrated,
      passwordsMigrated: passwordsMigrated,
      skippedDuplicates: skippedDuplicates,
    );
  }
}
