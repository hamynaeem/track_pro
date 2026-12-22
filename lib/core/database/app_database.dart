import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class FolderRow {
  FolderRow({
    required this.id,
    required this.name,
    this.parentId,
    required this.isFavourite,
    required this.createdAt,
  });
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
    required this.createdAt,
    required this.updatedAt,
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
  final DateTime createdAt;
  final DateTime updatedAt;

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
    'createdAt': createdAt.millisecondsSinceEpoch,
    'updatedAt': updatedAt.millisecondsSinceEpoch,
  };
}

class AppDatabase extends GeneratedDatabase {
  AppDatabase() : super(_openConnection());

  Future<void>? _ready;

  /// Opens the native SQLite connection and executes a harmless read before
  /// any repository operation. This is idempotent and never recreates data.
  Future<void> initialize() => _ready ??= _initialize();

  Future<void> _initialize() async {
    await customSelect('SELECT 1').getSingle();
  }

  @override
  Iterable<TableInfo<Table, dynamic>> get allTables => const [];

  @override
  int get schemaVersion => 2;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await customStatement('PRAGMA foreign_keys = ON');
      await customStatement(
        'CREATE TABLE folders (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, parent_id INTEGER, is_favourite INTEGER NOT NULL DEFAULT 0, created_at INTEGER NOT NULL, FOREIGN KEY(parent_id) REFERENCES folders(id) ON DELETE SET NULL)',
      );
      await customStatement(
        'CREATE TABLE documents (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, original_name TEXT NOT NULL, relative_path TEXT NOT NULL, mime_type TEXT NOT NULL, size_bytes INTEGER NOT NULL, folder_id INTEGER, is_favourite INTEGER NOT NULL DEFAULT 0, is_scanned INTEGER NOT NULL DEFAULT 0, category TEXT NOT NULL DEFAULT "Other", created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL, FOREIGN KEY(folder_id) REFERENCES folders(id) ON DELETE SET NULL)',
      );
      await customStatement(
        'CREATE TABLE password_entries (id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL, username TEXT NOT NULL DEFAULT "", email TEXT NOT NULL DEFAULT "", encrypted_password TEXT NOT NULL, url TEXT NOT NULL DEFAULT "", category TEXT NOT NULL DEFAULT "General", encrypted_notes TEXT NOT NULL DEFAULT "", is_favourite INTEGER NOT NULL DEFAULT 0, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL)',
      );
      await customStatement(
        'CREATE TABLE categories (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, type TEXT NOT NULL)',
      );
      await customStatement(
        'CREATE TABLE app_settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)',
      );
      await customStatement(
        'CREATE TABLE backup_history (id INTEGER PRIMARY KEY AUTOINCREMENT, file_name TEXT NOT NULL, size_bytes INTEGER NOT NULL, created_at INTEGER NOT NULL, successful INTEGER NOT NULL DEFAULT 0)',
      );
      await customStatement(
        'CREATE TABLE document_tags (id INTEGER PRIMARY KEY AUTOINCREMENT, document_id INTEGER NOT NULL, tag TEXT NOT NULL, FOREIGN KEY(document_id) REFERENCES documents(id) ON DELETE CASCADE)',
      );
      await customStatement(
        'CREATE INDEX documents_folder_idx ON documents(folder_id)',
      );
      await customStatement(
        'CREATE INDEX documents_name_idx ON documents(name)',
      );
      await customStatement(
        'CREATE INDEX password_category_idx ON password_entries(category)',
      );
    },
    onUpgrade: (m, from, to) async {
      if (from < 2) {
        await customStatement(
          'CREATE INDEX IF NOT EXISTS documents_folder_idx ON documents(folder_id)',
        );
        await customStatement(
          'CREATE INDEX IF NOT EXISTS documents_name_idx ON documents(name)',
        );
      }
    },
  );

  Future<void> ensureDefaults() async {
    // The vault starts empty. User data is created only through explicit
    // imports, scans, folder creation, or password entry forms.
  }

  Stream<List<FolderRow>> watchFolders() async* {
    yield await _readFolders();
    await for (final _ in tableUpdates(
      const TableUpdateQuery.onTableName('folders'),
    )) {
      yield await _readFolders();
    }
  }

  Future<List<FolderRow>> _readFolders() async {
    final rows = await customSelect(
      'SELECT id, name, parent_id, is_favourite, created_at FROM folders ORDER BY name',
    ).get();
    return rows
        .map(
          (r) => FolderRow(
            id: r.read<int>('id'),
            name: r.read<String>('name'),
            parentId: r.readNullable<int>('parent_id'),
            isFavourite: r.read<int>('is_favourite') == 1,
            createdAt: DateTime.fromMillisecondsSinceEpoch(
              r.read<int>('created_at'),
            ),
          ),
        )
        .toList();
  }

  Stream<List<DocumentRow>> watchDocuments() async* {
    yield await _readDocuments();
    await for (final _ in tableUpdates(
      const TableUpdateQuery.onTableName('documents'),
    )) {
      yield await _readDocuments();
    }
  }

  Future<List<DocumentRow>> _readDocuments() async {
    final rows = await customSelect(
      'SELECT id, name, original_name, relative_path, mime_type, size_bytes, folder_id, is_favourite, is_scanned, category, created_at FROM documents ORDER BY created_at DESC',
    ).get();
    return rows
        .map(
          (r) => DocumentRow(
            id: r.read<int>('id'),
            name: r.read<String>('name'),
            originalName: r.read<String>('original_name'),
            relativePath: r.read<String>('relative_path'),
            mimeType: r.read<String>('mime_type'),
            sizeBytes: r.read<int>('size_bytes'),
            folderId: r.readNullable<int>('folder_id'),
            isFavourite: r.read<int>('is_favourite') == 1,
            isScanned: r.read<int>('is_scanned') == 1,
            category: r.read<String>('category'),
            createdAt: DateTime.fromMillisecondsSinceEpoch(
              r.read<int>('created_at'),
            ),
          ),
        )
        .toList();
  }

  Stream<List<PasswordRow>> watchPasswords() async* {
    yield await _readPasswords();
    await for (final _ in tableUpdates(
      const TableUpdateQuery.onTableName('password_entries'),
    )) {
      yield await _readPasswords();
    }
  }

  Future<List<PasswordRow>> _readPasswords() async {
    final rows = await customSelect(
      'SELECT id, title, username, email, encrypted_password, url, category, encrypted_notes, is_favourite, created_at, updated_at FROM password_entries ORDER BY title',
    ).get();
    return rows
        .map(
          (r) => PasswordRow(
            id: r.read<int>('id'),
            title: r.read<String>('title'),
            username: r.read<String>('username'),
            email: r.read<String>('email'),
            encryptedPassword: r.read<String>('encrypted_password'),
            url: r.read<String>('url'),
            category: r.read<String>('category'),
            encryptedNotes: r.read<String>('encrypted_notes'),
            isFavourite: r.read<int>('is_favourite') == 1,
            createdAt: DateTime.fromMillisecondsSinceEpoch(
              r.read<int>('created_at'),
            ),
            updatedAt: DateTime.fromMillisecondsSinceEpoch(
              r.read<int>('updated_at'),
            ),
          ),
        )
        .toList();
  }

  void _notifyTables(Iterable<String> tableNames) {
    notifyUpdates({for (final tableName in tableNames) TableUpdate(tableName)});
  }

  /// Invalidates streams after a committed raw-SQL transaction performed by a
  /// service outside this database class.
  void notifyTablesUpdated(Iterable<String> tableNames) {
    _notifyTables(tableNames);
  }

  Future<void> saveAppSetting(String key, String value) => _writeAndNotify(
    'INSERT OR REPLACE INTO app_settings(key, value) VALUES (?, ?)',
    [key, value],
    const ['app_settings'],
  );

  Future<void> _writeAndNotify(
    String statement,
    List<dynamic> args,
    Iterable<String> tables,
  ) async {
    await customStatement(statement, args);
    _notifyTables(tables);
  }

  Future<void> createFolder(String name, {int? parentId}) => _writeAndNotify(
    'INSERT INTO folders(name, parent_id, created_at) VALUES (?, ?, ?)',
    [name.trim(), parentId, DateTime.now().millisecondsSinceEpoch],
    const ['folders'],
  );

  Future<void> renameFolder(int id, String name) => _writeAndNotify(
    'UPDATE folders SET name = ? WHERE id = ?',
    [name.trim(), id],
    const ['folders'],
  );

  Future<void> deleteFolder(int id) async {
    await transaction(() async {
      await customStatement(
        'UPDATE documents SET folder_id = NULL WHERE folder_id = ?',
        [id],
      );
      await customStatement(
        'UPDATE folders SET parent_id = NULL WHERE parent_id = ?',
        [id],
      );
      await customStatement('DELETE FROM folders WHERE id = ?', [id]);
    });
    _notifyTables(const ['folders', 'documents']);
  }

  Future<void> moveDocument(int documentId, int? folderId) => _writeAndNotify(
    'UPDATE documents SET folder_id = ?, updated_at = ? WHERE id = ?',
    [folderId, DateTime.now().millisecondsSinceEpoch, documentId],
    const ['documents'],
  );

  Future<void> renameDocument(int id, String name) => _writeAndNotify(
    'UPDATE documents SET name = ?, updated_at = ? WHERE id = ?',
    [name.trim(), DateTime.now().millisecondsSinceEpoch, id],
    const ['documents'],
  );

  Future<void> importDocument({
    required String name,
    required String relativePath,
    required String mimeType,
    required int sizeBytes,
    String category = 'Other',
    bool isScanned = false,
    int? folderId,
    String? originalName,
  }) => _writeAndNotify(
    'INSERT INTO documents(name, original_name, relative_path, mime_type, size_bytes, folder_id, is_scanned, category, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
    [
      name,
      originalName ?? name,
      relativePath,
      mimeType,
      sizeBytes,
      folderId,
      isScanned ? 1 : 0,
      category,
      DateTime.now().millisecondsSinceEpoch,
      DateTime.now().millisecondsSinceEpoch,
    ],
    const ['documents'],
  );

  Future<void> addPassword({
    required String title,
    required String username,
    required String email,
    required String encryptedPassword,
    required String url,
    required String category,
    required String encryptedNotes,
  }) => _writeAndNotify(
    'INSERT INTO password_entries(title, username, email, encrypted_password, url, category, encrypted_notes, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
    [
      title,
      username,
      email,
      encryptedPassword,
      url,
      category,
      encryptedNotes,
      DateTime.now().millisecondsSinceEpoch,
      DateTime.now().millisecondsSinceEpoch,
    ],
    const ['password_entries'],
  );

  Future<void> deleteDocument(int id) => _writeAndNotify(
    'DELETE FROM documents WHERE id = ?',
    [id],
    const ['documents'],
  );
  Future<void> deletePassword(int id) => _writeAndNotify(
    'DELETE FROM password_entries WHERE id = ?',
    [id],
    const ['password_entries'],
  );
  Future<void> updatePassword({
    required int id,
    required String title,
    required String username,
    required String email,
    required String encryptedPassword,
    required String url,
    required String category,
    required String encryptedNotes,
  }) => _writeAndNotify(
    'UPDATE password_entries SET title = ?, username = ?, email = ?, encrypted_password = ?, url = ?, category = ?, encrypted_notes = ?, updated_at = ? WHERE id = ?',
    [
      title,
      username,
      email,
      encryptedPassword,
      url,
      category,
      encryptedNotes,
      DateTime.now().millisecondsSinceEpoch,
      id,
    ],
    const ['password_entries'],
  );

  Future<void> updatePasswordProfileSecrets({
    required int id,
    required String username,
    required String email,
    required String url,
  }) => _writeAndNotify(
    'UPDATE password_entries SET username = ?, email = ?, url = ?, updated_at = ? WHERE id = ?',
    [username, email, url, DateTime.now().millisecondsSinceEpoch, id],
    const ['password_entries'],
  );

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
    _notifyTables(const [
      'document_tags',
      'documents',
      'password_entries',
      'folders',
      'categories',
      'app_settings',
      'backup_history',
    ]);
  }
}

QueryExecutor _openConnection() {
  return LazyDatabase(() async {
    final dir = await getApplicationDocumentsDirectory();
    final file = File(p.join(dir.path, 'private_vault.sqlite'));
    return NativeDatabase.createInBackground(file);
  });
}
