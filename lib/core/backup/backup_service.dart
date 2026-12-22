import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../database/app_database.dart';
import '../security/vault_security.dart';

class BackupPreview {
  BackupPreview(this.documents, this.folders, this.passwords);
  final int documents;
  final int folders;
  final int passwords;
}

class BackupService {
  BackupService(this.db, this.security);
  final AppDatabase db;
  final VaultSecurity security;

  Future<Uint8List> createArchive(String password) async {
    final random = Random.secure();
    final salt = List<int>.generate(32, (_) => random.nextInt(256));
    final nonce = List<int>.generate(12, (_) => random.nextInt(256));
    final key = await security.deriveBackupKey(password, salt);

    final dirs = await getApplicationDocumentsDirectory();
    final folderRows = await db.watchFolders().first;
    final documentRows = await db.watchDocuments().first;
    final passwordRows = await db.watchPasswords().first;
    final settingRows = await db
        .customSelect('SELECT key, value FROM app_settings')
        .get();
    final categoryRows = await db
        .customSelect('SELECT id, name, type FROM categories')
        .get();
    final tagRows = await db
        .customSelect('SELECT id, document_id, tag FROM document_tags')
        .get();
    final vaultKey = security.masterKey;
    if (vaultKey == null) {
      throw StateError('Unlock PrivateVault before creating a backup');
    }
    final backupHistoryRows = await db
        .customSelect(
          'SELECT id, file_name, size_bytes, created_at, successful FROM backup_history',
        )
        .get();

    final files = <String, String>{};
    for (final document in documentRows) {
      final file = File(
        p.join(dirs.path, _validatedVaultPath(document.relativePath)),
      );
      if (!await file.exists()) {
        throw FileSystemException(
          'A vault document is missing; backup was not created',
          file.path,
        );
      }
      final contents = await file.readAsBytes();
      if (contents.length != document.sizeBytes) {
        throw FileSystemException(
          'A vault document has an unexpected size; backup was not created',
          file.path,
        );
      }
      files[document.relativePath] = base64Url.encode(contents);
    }

    final payload = jsonEncode({
      'format': 'PrivateVault',
      'version': 2,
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
              'relativePath': r.relativePath,
              'mimeType': r.mimeType,
              'sizeBytes': r.sizeBytes,
              'folderId': r.folderId,
              'isFavourite': r.isFavourite,
              'isScanned': r.isScanned,
              'category': r.category,
              'createdAt': r.createdAt.millisecondsSinceEpoch,
            },
          )
          .toList(),
      'passwords': passwordRows.map((r) => r.toJson()).toList(),
      'settings': settingRows
          .map(
            (r) => {
              'key': r.read<String>('key'),
              'value': r.read<String>('value'),
            },
          )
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
      'backupHistory': backupHistoryRows
          .map(
            (r) => {
              'id': r.read<int>('id'),
              'fileName': r.read<String>('file_name'),
              'sizeBytes': r.read<int>('size_bytes'),
              'createdAt': r.read<int>('created_at'),
              'successful': r.read<int>('successful') == 1,
            },
          )
          .toList(),
      'files': files,
    });
    final box = await AesGcm.with256bits().encrypt(
      utf8.encode(payload),
      secretKey: SecretKey(key),
      nonce: nonce,
    );
    final archive = jsonEncode({
      'magic': 'PVault',
      'version': 2,
      'kdf': 'Argon2id',
      'memory': 65536,
      'iterations': 3,
      'parallelism': 2,
      'salt': base64Url.encode(salt),
      'nonce': base64Url.encode(nonce),
      'cipherText': base64Url.encode(box.cipherText),
      'mac': base64Url.encode(box.mac.bytes),
    });
    return utf8.encode(archive);
  }

  Future<BackupPreview> previewArchive(Uint8List bytes, String password) async {
    final data = await _decryptArchive(bytes, password);
    return BackupPreview(
      (data['documents'] as List).length,
      (data['folders'] as List).length,
      (data['passwords'] as List).length,
    );
  }

  Future<void> restoreArchive(Uint8List bytes, String password) async {
    final data = await _decryptArchive(bytes, password);
    if (data['format'] != 'PrivateVault' ||
        (data['version'] != 1 && data['version'] != 2)) {
      throw const FormatException('Unsupported backup version');
    }
    final restoredMasterKey = data['version'] == 2
        ? base64Url.decode(data['vaultKey'] as String)
        : null;
    final previousMasterKey = security.masterKey;
    final dirs = await getApplicationDocumentsDirectory();
    final folders = (data['folders'] as List).cast<Map<String, dynamic>>();
    final documents = (data['documents'] as List).cast<Map<String, dynamic>>();
    final passwords = (data['passwords'] as List).cast<Map<String, dynamic>>();
    final files = (data['files'] as Map<String, dynamic>);
    final stagingRoot = Directory(
      p.join(
        dirs.path,
        '.pvault_restore_${DateTime.now().microsecondsSinceEpoch}',
      ),
    );
    final stagedVault = Directory(p.join(stagingRoot.path, 'vault_files'));
    final currentVault = Directory(p.join(dirs.path, 'vault_files'));
    final oldVault = Directory(
      p.join(
        dirs.path,
        '.pvault_previous_${DateTime.now().microsecondsSinceEpoch}',
      ),
    );
    var oldMoved = false;
    var stagedMoved = false;
    var databaseCommitted = false;
    var keyChanged = false;
    try {
      await stagedVault.create(recursive: true);
      for (final entry in files.entries) {
        final relativePath = _validatedVaultPath(entry.key);
        final content = base64Url.decode(entry.value as String);
        final destination = File(p.join(stagingRoot.path, relativePath));
        await destination.parent.create(recursive: true);
        await destination.writeAsBytes(content, flush: true);
      }
      for (final document in documents) {
        final relativePath = _validatedVaultPath(
          document['relativePath'] as String,
        );
        final stagedFile = File(p.join(stagingRoot.path, relativePath));
        if (!await stagedFile.exists() ||
            await stagedFile.length() != document['sizeBytes']) {
          throw const FormatException(
            'Backup is missing a document or its size does not match',
          );
        }
      }
      if (restoredMasterKey != null) {
        await security.restoreMasterKey(restoredMasterKey);
        keyChanged = true;
      }
      if (await currentVault.exists()) {
        await currentVault.rename(oldVault.path);
        oldMoved = true;
      }
      await stagedVault.rename(currentVault.path);
      stagedMoved = true;

      await db.transaction(() async {
        await db.customStatement('DELETE FROM document_tags');
        await db.customStatement('DELETE FROM documents');
        await db.customStatement('DELETE FROM password_entries');
        await db.customStatement('DELETE FROM folders');
        await db.customStatement('DELETE FROM categories');
        await db.customStatement('DELETE FROM app_settings');
        await db.customStatement('DELETE FROM backup_history');

        for (final row in folders.where((row) => row['parentId'] == null)) {
          await db.customStatement(
            'INSERT INTO folders(id, name, parent_id, is_favourite, created_at) VALUES (?, ?, NULL, ?, ?)',
            [
              row['id'],
              row['name'],
              row['isFavourite'] == true ? 1 : 0,
              row['createdAt'] ?? DateTime.now().millisecondsSinceEpoch,
            ],
          );
        }
        for (final row in folders.where((row) => row['parentId'] != null)) {
          await db.customStatement(
            'INSERT INTO folders(id, name, parent_id, is_favourite, created_at) VALUES (?, ?, NULL, ?, ?)',
            [
              row['id'],
              row['name'],
              row['isFavourite'] == true ? 1 : 0,
              row['createdAt'] ?? DateTime.now().millisecondsSinceEpoch,
            ],
          );
        }
        for (final row in folders.where((row) => row['parentId'] != null)) {
          await db.customStatement(
            'UPDATE folders SET parent_id = ? WHERE id = ?',
            [row['parentId'], row['id']],
          );
        }
        for (final row in documents) {
          await db.customStatement(
            'INSERT INTO documents(id, name, original_name, relative_path, mime_type, size_bytes, folder_id, is_favourite, is_scanned, category, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
            [
              row['id'],
              row['name'],
              row['originalName'],
              row['relativePath'],
              row['mimeType'],
              row['sizeBytes'],
              row['folderId'],
              row['isFavourite'] == true ? 1 : 0,
              row['isScanned'] == true ? 1 : 0,
              row['category'],
              row['createdAt'] ?? DateTime.now().millisecondsSinceEpoch,
              row['updatedAt'] ?? DateTime.now().millisecondsSinceEpoch,
            ],
          );
        }
        for (final row in passwords) {
          await db.customStatement(
            'INSERT INTO password_entries(id, title, username, email, encrypted_password, url, category, encrypted_notes, is_favourite, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
            [
              row['id'],
              row['title'],
              row['username'],
              row['email'],
              row['encryptedPassword'],
              row['url'],
              row['category'],
              row['encryptedNotes'],
              row['isFavourite'] == true ? 1 : 0,
              row['createdAt'] ?? DateTime.now().millisecondsSinceEpoch,
              row['updatedAt'] ?? DateTime.now().millisecondsSinceEpoch,
            ],
          );
        }
        for (final row in data['settings'] as List) {
          await db.customStatement(
            'INSERT INTO app_settings(key, value) VALUES (?, ?)',
            [row['key'], row['value']],
          );
        }
        for (final row in data['categories'] as List) {
          await db.customStatement(
            'INSERT INTO categories(name, type) VALUES (?, ?)',
            [row['name'], row['type']],
          );
        }
        for (final row in data['tags'] as List) {
          await db.customStatement(
            'INSERT INTO document_tags(id, document_id, tag) VALUES (?, ?, ?)',
            [row['id'], row['documentId'], row['tag']],
          );
        }
        for (final row in data['backupHistory'] as List) {
          await db.customStatement(
            'INSERT INTO backup_history(id, file_name, size_bytes, created_at, successful) VALUES (?, ?, ?, ?, ?)',
            [
              row['id'],
              row['fileName'],
              row['sizeBytes'],
              row['createdAt'] ?? DateTime.now().millisecondsSinceEpoch,
              row['successful'] == true ? 1 : 0,
            ],
          );
        }
      });
      db.notifyTablesUpdated(const [
        'document_tags',
        'documents',
        'password_entries',
        'folders',
        'categories',
        'app_settings',
        'backup_history',
      ]);
      databaseCommitted = true;

      final restoredCount = await db
          .customSelect('SELECT COUNT(*) AS c FROM documents')
          .getSingle();
      if (restoredCount.read<int>('c') != documents.length) {
        throw StateError('Restored database verification failed');
      }
      if (await oldVault.exists()) await oldVault.delete(recursive: true);
    } catch (_) {
      if (!databaseCommitted) {
        if (keyChanged) {
          await security.restoreMasterKey(previousMasterKey);
        }
        if (stagedMoved && await currentVault.exists()) {
          await currentVault.delete(recursive: true);
        }
        if (oldMoved && await oldVault.exists()) {
          await oldVault.rename(currentVault.path);
        }
      }
      rethrow;
    } finally {
      if (await stagingRoot.exists()) await stagingRoot.delete(recursive: true);
    }
  }

  String _validatedVaultPath(String relativePath) {
    final normalized = p.normalize(relativePath);
    final segments = p.split(normalized);
    if (p.isAbsolute(relativePath) ||
        segments.length < 2 ||
        segments.first != 'vault_files' ||
        segments.contains('..')) {
      throw const FormatException('Backup contains an invalid document path');
    }
    return normalized;
  }

  Future<Map<String, dynamic>> _decryptArchive(
    Uint8List bytes,
    String password,
  ) async {
    final header = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    if (header['magic'] != 'PVault' ||
        (header['version'] != 1 && header['version'] != 2) ||
        header['kdf'] != 'Argon2id') {
      throw const FormatException('Invalid or unsupported .pvault backup');
    }
    final salt = base64Url.decode(header['salt'] as String);
    final nonce = base64Url.decode(header['nonce'] as String);
    final cipherText = base64Url.decode(header['cipherText'] as String);
    final mac = base64Url.decode(header['mac'] as String);
    final key = await security.deriveBackupKey(password, salt);
    try {
      final clear = await AesGcm.with256bits().decrypt(
        SecretBox(cipherText, nonce: nonce, mac: Mac(mac)),
        secretKey: SecretKey(key),
      );
      return jsonDecode(utf8.decode(clear)) as Map<String, dynamic>;
    } on Exception {
      throw Exception(
        'Backup password is incorrect or the archive was modified',
      );
    }
  }
}
