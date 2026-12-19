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
    final settingRows = await db.customSelect('SELECT key, value FROM app_settings').get();
    final categoryRows = await db.customSelect('SELECT id, name, type FROM categories').get();
    final tagRows = await db.customSelect('SELECT id, document_id, tag FROM document_tags').get();
    final backupHistoryRows = await db.customSelect('SELECT id, file_name, size_bytes, created_at, successful FROM backup_history').get();

    final files = <String, String>{};
    for (final document in documentRows) {
      final file = File(p.join(dirs.path, document.relativePath));
      if (await file.exists()) {
        files[document.relativePath] = base64Url.encode(await file.readAsBytes());
      }
    }

    final payload = jsonEncode({
      'format': 'PrivateVault',
      'version': 1,
      'folders': folderRows.map((r) => {'id': r.id, 'name': r.name, 'parentId': r.parentId, 'isFavourite': r.isFavourite}).toList(),
      'documents': documentRows.map((r) => {'id': r.id, 'name': r.name, 'originalName': r.originalName, 'relativePath': r.relativePath, 'mimeType': r.mimeType, 'sizeBytes': r.sizeBytes, 'folderId': r.folderId, 'isFavourite': r.isFavourite, 'isScanned': r.isScanned, 'category': r.category}).toList(),
      'passwords': passwordRows.map((r) => r.toJson()).toList(),
      'settings': settingRows.map((r) => {'key': r.read<String>('key'), 'value': r.read<String>('value')}).toList(),
      'categories': categoryRows.map((r) => {'name': r.read<String>('name'), 'type': r.read<String>('type')}).toList(),
      'tags': tagRows.map((r) => {'documentId': r.read<int>('document_id'), 'tag': r.read<String>('tag')}).toList(),
      'backupHistory': backupHistoryRows.map((r) => {'fileName': r.read<String>('file_name'), 'sizeBytes': r.read<int>('size_bytes'), 'successful': r.read<int>('successful') == 1}).toList(),
      'files': files,
    });

    final box = await AesGcm.with256bits().encrypt(
      utf8.encode(payload),
      secretKey: SecretKey(key),
      nonce: nonce,
    );
    final archive = jsonEncode({
      'magic': 'PVault',
      'version': 1,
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
    if (data['format'] != 'PrivateVault' || data['version'] != 1) {
      throw const FormatException('Unsupported backup version');
    }
    final dirs = await getApplicationDocumentsDirectory();
    await db.deleteAllForRestore();
    await db.transaction(() async {
      for (final row in data['folders'] as List) {
        await db.customStatement(
          'INSERT INTO folders(name, parent_id, is_favourite, created_at) VALUES (?, ?, ?, ?)',
          [row['name'], row['parentId'], row['isFavourite'] == true ? 1 : 0, DateTime.now().millisecondsSinceEpoch],
        );
      }
      for (final row in data['documents'] as List) {
        await db.customStatement(
          'INSERT INTO documents(name, original_name, relative_path, mime_type, size_bytes, folder_id, is_favourite, is_scanned, category, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
          [row['name'], row['originalName'], row['relativePath'], row['mimeType'], row['sizeBytes'], row['folderId'], row['isFavourite'] == true ? 1 : 0, row['isScanned'] == true ? 1 : 0, row['category'], DateTime.now().millisecondsSinceEpoch, DateTime.now().millisecondsSinceEpoch],
        );
      }
      for (final row in data['passwords'] as List) {
        await db.customStatement(
          'INSERT INTO password_entries(title, username, email, encrypted_password, url, category, encrypted_notes, is_favourite, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
          [row['title'], row['username'], row['email'], row['encryptedPassword'], row['url'], row['category'], row['encryptedNotes'], row['isFavourite'] == true ? 1 : 0, DateTime.now().millisecondsSinceEpoch, DateTime.now().millisecondsSinceEpoch],
        );
      }
      for (final row in data['settings'] as List) {
        await db.customStatement('INSERT INTO app_settings(key, value) VALUES (?, ?)', [row['key'], row['value']]);
      }
      for (final row in data['categories'] as List) {
        await db.customStatement('INSERT INTO categories(name, type) VALUES (?, ?)', [row['name'], row['type']]);
      }
    });

    final files = data['files'] as Map<String, dynamic>;
    for (final entry in files.entries) {
      final file = File(p.join(dirs.path, entry.key));
      await file.parent.create(recursive: true);
      await file.writeAsBytes(base64Url.decode(entry.value as String), flush: true);
    }
  }

  Future<Map<String, dynamic>> _decryptArchive(Uint8List bytes, String password) async {
    final header = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    if (header['magic'] != 'PVault' || header['version'] != 1) {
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
      throw Exception('Backup password is incorrect or the archive was modified');
    }
  }
}
