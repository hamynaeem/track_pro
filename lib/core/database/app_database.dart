import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class FolderRow {
  FolderRow({required this.id, required this.name, this.parentId, required this.isFavourite, required this.createdAt});
  final int id;
  final String name;
  final int? parentId;
  final bool isFavourite;
  final DateTime createdAt;
}

class DocumentRow {
  DocumentRow({
    required this.id,
    required this.name,
    required this.originalName,
    required this.relativePath,
    required this.mimeType,
    required this.sizeBytes,
    this.folderId,
    required this.isFavourite,
    required this.isScanned,
    required this.category,
    required this.createdAt,
  });
  final int id;
  final String name;
  final String originalName;
  final String relativePath;
  final String mimeType;
  final int sizeBytes;
  final int? folderId;
  final bool isFavourite;
  final bool isScanned;
  final String category;
  final DateTime createdAt;
}

class PasswordRow {
  PasswordRow({
    required this.id,
    required this.title,
    required this.username,
    required this.email,
    required this.encryptedPassword,
    required this.url,
    required this.category,
    required this.encryptedNotes,
    required this.isFavourite,
  });
  final int id;
  final String title;
  final String username;
  final String email;
  final String encryptedPassword;
  final String url;
  final String category;
  final String encryptedNotes;
  final bool isFavourite;

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'username': username,
    'email': email,
    'encryptedPassword': encryptedPassword,
    'url': url,
    'category': category,
    'encryptedNotes': encryptedNotes,
    'isFavourite': isFavourite,
  };
}

class AppDatabase extends GeneratedDatabase {
  AppDatabase() : super(_openConnection());

  @override
  Iterable<TableInfo<Table, dynamic>> get allTables => const [];

  @override
  int get schemaVersion => 1;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await customStatement('PRAGMA foreign_keys = ON');
      await customStatement('CREATE TABLE folders (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, parent_id INTEGER, is_favourite INTEGER NOT NULL DEFAULT 0, created_at INTEGER NOT NULL, FOREIGN KEY(parent_id) REFERENCES folders(id) ON DELETE SET NULL)');
      await customStatement('CREATE TABLE documents (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, original_name TEXT NOT NULL, relative_path TEXT NOT NULL, mime_type TEXT NOT NULL, size_bytes INTEGER NOT NULL, folder_id INTEGER, is_favourite INTEGER NOT NULL DEFAULT 0, is_scanned INTEGER NOT NULL DEFAULT 0, category TEXT NOT NULL DEFAULT "Other", created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL, FOREIGN KEY(folder_id) REFERENCES folders(id) ON DELETE SET NULL)');
      await customStatement('CREATE TABLE password_entries (id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL, username TEXT NOT NULL DEFAULT "", email TEXT NOT NULL DEFAULT "", encrypted_password TEXT NOT NULL, url TEXT NOT NULL DEFAULT "", category TEXT NOT NULL DEFAULT "General", encrypted_notes TEXT NOT NULL DEFAULT "", is_favourite INTEGER NOT NULL DEFAULT 0, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL)');
      await customStatement('CREATE TABLE categories (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, type TEXT NOT NULL)');
      await customStatement('CREATE TABLE app_settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)');
      await customStatement('CREATE TABLE backup_history (id INTEGER PRIMARY KEY AUTOINCREMENT, file_name TEXT NOT NULL, size_bytes INTEGER NOT NULL, created_at INTEGER NOT NULL, successful INTEGER NOT NULL DEFAULT 0)');
      await customStatement('CREATE TABLE document_tags (id INTEGER PRIMARY KEY AUTOINCREMENT, document_id INTEGER NOT NULL, tag TEXT NOT NULL, FOREIGN KEY(document_id) REFERENCES documents(id) ON DELETE CASCADE)');
      await customStatement('CREATE INDEX documents_folder_idx ON documents(folder_id)');
      await customStatement('CREATE INDEX documents_name_idx ON documents(name)');
      await customStatement('CREATE INDEX password_category_idx ON password_entries(category)');
    },
  );

  Future<void> ensureDefaults() async {
    final count = await customSelect('SELECT COUNT(*) AS c FROM folders').getSingle();
    if (count.read<int>('c') == 0) {
      await transaction(() async {
        for (final name in const ['Personal', 'Passport & Visa', 'Education', 'Financial', 'Certificates', 'Work Documents', 'Projects', 'Scanned Documents']) {
          await customStatement('INSERT INTO folders(name, created_at) VALUES (?, ?)', [name, DateTime.now().millisecondsSinceEpoch]);
        }
      });
    }
    final categoryCount = await customSelect('SELECT COUNT(*) AS c FROM categories').getSingle();
    if (categoryCount.read<int>('c') == 0) {
      for (final name in const ['General', 'Social', 'Financial', 'Work', 'Shopping']) {
        await customStatement('INSERT INTO categories(name, type) VALUES (?, "password")', [name]);
      }
    }
  }

  Stream<List<FolderRow>> watchFolders() => customSelect('SELECT id, name, parent_id, is_favourite, created_at FROM folders ORDER BY name').watch().map((rows) =>
    rows.map((r) => FolderRow(id: r.read<int>('id'), name: r.read<String>('name'), parentId: r.readNullable<int>('parent_id'), isFavourite: r.read<int>('is_favourite') == 1, createdAt: DateTime.fromMillisecondsSinceEpoch(r.read<int>('created_at')))).toList());

  Stream<List<DocumentRow>> watchDocuments() => customSelect('SELECT id, name, original_name, relative_path, mime_type, size_bytes, folder_id, is_favourite, is_scanned, category, created_at FROM documents ORDER BY created_at DESC').watch().map((rows) =>
    rows.map((r) => DocumentRow(id: r.read<int>('id'), name: r.read<String>('name'), originalName: r.read<String>('original_name'), relativePath: r.read<String>('relative_path'), mimeType: r.read<String>('mime_type'), sizeBytes: r.read<int>('size_bytes'), folderId: r.readNullable<int>('folder_id'), isFavourite: r.read<int>('is_favourite') == 1, isScanned: r.read<int>('is_scanned') == 1, category: r.read<String>('category'), createdAt: DateTime.fromMillisecondsSinceEpoch(r.read<int>('created_at')))).toList());

  Stream<List<PasswordRow>> watchPasswords() => customSelect('SELECT id, title, username, email, encrypted_password, url, category, encrypted_notes, is_favourite FROM password_entries ORDER BY title').watch().map((rows) =>
    rows.map((r) => PasswordRow(id: r.read<int>('id'), title: r.read<String>('title'), username: r.read<String>('username'), email: r.read<String>('email'), encryptedPassword: r.read<String>('encrypted_password'), url: r.read<String>('url'), category: r.read<String>('category'), encryptedNotes: r.read<String>('encrypted_notes'), isFavourite: r.read<int>('is_favourite') == 1)).toList());

  Future<void> createFolder(String name, {int? parentId}) => customStatement(
    'INSERT INTO folders(name, parent_id, created_at) VALUES (?, ?, ?)',
    [name, parentId, DateTime.now().millisecondsSinceEpoch],
  );

  Future<void> importDocument({
    required String name,
    required String relativePath,
    required String mimeType,
    required int sizeBytes,
    bool isScanned = false,
  }) => customStatement(
    'INSERT INTO documents(name, original_name, relative_path, mime_type, size_bytes, is_scanned, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
    [name, name, relativePath, mimeType, sizeBytes, isScanned ? 1 : 0, DateTime.now().millisecondsSinceEpoch, DateTime.now().millisecondsSinceEpoch],
  );

  Future<void> addPassword({
    required String title,
    required String username,
    required String email,
    required String encryptedPassword,
    required String url,
    required String category,
    required String encryptedNotes,
  }) => customStatement(
    'INSERT INTO password_entries(title, username, email, encrypted_password, url, category, encrypted_notes, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
    [title, username, email, encryptedPassword, url, category, encryptedNotes, DateTime.now().millisecondsSinceEpoch, DateTime.now().millisecondsSinceEpoch],
  );

  Future<void> deleteDocument(int id) => customStatement('DELETE FROM documents WHERE id = ?', [id]);
  Future<void> deletePassword(int id) => customStatement('DELETE FROM password_entries WHERE id = ?', [id]);
  Future<void> deleteAllForRestore() async {
    await transaction(() async {
      await customStatement('DELETE FROM document_tags');
      await customStatement('DELETE FROM documents');
      await customStatement('DELETE FROM password_entries');
      await customStatement('DELETE FROM folders');
      await customStatement('DELETE FROM categories');
      await customStatement('DELETE FROM app_settings');
      await customStatement('DELETE FROM backup_history');
    });
  }
}

QueryExecutor _openConnection() {
  return LazyDatabase(() async {
    final dir = await getApplicationDocumentsDirectory();
    final file = File(p.join(dir.path, 'private_vault.sqlite'));
    return NativeDatabase.createInBackground(file);
  });
}
