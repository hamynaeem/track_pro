import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class UserRow {
  const UserRow({
    required this.id,
    required this.fullName,
    required this.username,
    required this.email,
    required this.passwordHash,
    required this.passwordSalt,
    required this.avatarColor,
    required this.createdAt,
    required this.updatedAt,
  });

  final int id;
  final String fullName;
  final String username;
  final String email;
  final String passwordHash;
  final String passwordSalt;
  final int avatarColor;
  final DateTime createdAt;
  final DateTime updatedAt;
}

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
    DateTime? updatedAt,
    this.sourceUri,
    this.sha256Hash,
  }) : updatedAt = updatedAt ?? createdAt;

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
  final DateTime updatedAt;
  final String? sourceUri;
  final String? sha256Hash;

  bool get isImage {
    if (mimeType.startsWith('image/')) return true;
    final lower = relativePath.toLowerCase();
    return lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.png') ||
        lower.endsWith('.webp') ||
        lower.endsWith('.gif') ||
        lower.endsWith('.bmp') ||
        lower.endsWith('.heic') ||
        lower.endsWith('.heif');
  }

  bool get isPdf =>
      mimeType == 'application/pdf' ||
      mimeType.contains('pdf') ||
      relativePath.toLowerCase().endsWith('.pdf') ||
      name.toLowerCase().endsWith('.pdf');

  String get formatLabel {
    final extFromName = p.extension(name).replaceFirst('.', '').toUpperCase();
    if (extFromName.isNotEmpty && extFromName.length <= 6) {
      return extFromName;
    }
    final extFromPath = p
        .extension(relativePath)
        .replaceFirst('.', '')
        .toUpperCase();
    if (extFromPath.isNotEmpty && extFromPath.length <= 6) {
      return extFromPath;
    }
    if (isPdf) return 'PDF';
    if (mimeType.contains('wordprocessingml') || name.endsWith('.docx')) {
      return 'DOCX';
    }
    if (mimeType.contains('msword')) return 'DOC';
    if (mimeType.contains('spreadsheetml')) return 'XLSX';
    if (mimeType.contains('ms-excel')) return 'XLS';
    if (mimeType.contains('presentationml')) return 'PPTX';
    if (mimeType.contains('ms-powerpoint')) return 'PPT';
    if (mimeType.startsWith('text/plain')) return 'TXT';
    return mimeType.split('/').last.toUpperCase();
  }
}

class RecentFileRow {
  const RecentFileRow({
    required this.document,
    required this.lastOpenedAt,
    required this.openCount,
  });

  final DocumentRow document;
  final DateTime lastOpenedAt;
  final int openCount;
}

class UploadRecordRow {
  const UploadRecordRow({
    required this.id,
    required this.fileName,
    this.sourcePath,
    this.documentId,
    required this.mimeType,
    required this.category,
    required this.sizeBytes,
    required this.uploadedBytes,
    required this.target,
    required this.status,
    this.sha256Hash,
    this.errorMessage,
    required this.createdAt,
    required this.updatedAt,
  });

  final int id;
  final String fileName;
  final String? sourcePath;
  final int? documentId;
  final String mimeType;
  final String category;
  final int sizeBytes;
  final int uploadedBytes;
  final String target;
  final String status;
  final String? sha256Hash;
  final String? errorMessage;
  final DateTime createdAt;
  final DateTime updatedAt;

  double get progress =>
      sizeBytes <= 0 ? 0.0 : (uploadedBytes / sizeBytes).clamp(0.0, 1.0);
  bool get isActive => status == 'queued' || status == 'uploading';
  bool get canRetry => status == 'failed' || status == 'cancelled';
}

class BackupRecordRow {
  const BackupRecordRow({
    required this.id,
    required this.fileName,
    required this.filePath,
    required this.sizeBytes,
    required this.itemCount,
    required this.isAutomatic,
    required this.createdAt,
    required this.successful,
  });

  final int id;
  final String fileName;
  final String? filePath;
  final int sizeBytes;
  final int itemCount;
  final bool isAutomatic;
  final DateTime createdAt;
  final bool successful;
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

  AppDatabase.forTesting(super.executor);

  Future<void>? _ready;

  /// Scopes all user-owned queries, inserts, deletes, backups, and settings
  /// to the currently authenticated user account (`0` in standalone unit tests
  /// where no user account is signed in, `-1` when explicitly logged out).
  int _activeUserId = 0;

  int get activeUserId => _activeUserId;
  String get userStorageScope => 'u_${_activeUserId < 0 ? 0 : _activeUserId}';

  void setActiveUser(int? userId) {
    final nextId = userId ?? -1;
    if (_activeUserId == nextId) return;
    _activeUserId = nextId;
    notifyTablesUpdated(const [
      'folders',
      'documents',
      'recent_files',
      'password_entries',
      'backup_history',
      'upload_history',
      'app_settings',
    ]);
  }

  Future<void> initialize() => _ready ??= _initialize();

  Future<void> _initialize() async {
    await customStatement('PRAGMA foreign_keys = ON');
    await customSelect('SELECT 1').getSingle();
  }

  @override
  Iterable<TableInfo<Table, dynamic>> get allTables => const [];

  @override
  int get schemaVersion => 5;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await customStatement('PRAGMA foreign_keys = ON');
      await _createCoreTables();
      await _createV3Tables();
      await _createV4Tables();
      await _createV5Indexes();
    },
    onUpgrade: (m, from, to) async {
      await customStatement('PRAGMA foreign_keys = ON');
      if (from < 2) {
        await customStatement(
          'CREATE INDEX IF NOT EXISTS documents_folder_idx ON documents(folder_id)',
        );
        await customStatement(
          'CREATE INDEX IF NOT EXISTS documents_name_idx ON documents(name)',
        );
      }
      if (from < 3) {
        await _createV3Tables();
        await _addColumnIfMissing('documents', 'source_uri', 'TEXT');
        await _addColumnIfMissing('backup_history', 'file_path', 'TEXT');
        await _addColumnIfMissing(
          'backup_history',
          'item_count',
          'INTEGER NOT NULL DEFAULT 0',
        );
        await _addColumnIfMissing(
          'backup_history',
          'is_automatic',
          'INTEGER NOT NULL DEFAULT 0',
        );
      }
      if (from < 4) {
        await _addColumnIfMissing('documents', 'sha256_hash', 'TEXT');
        await _createV4Tables();
      }
      if (from < 5) {
        await _addColumnIfMissing(
          'folders',
          'user_id',
          'INTEGER NOT NULL DEFAULT 0',
        );
        await _addColumnIfMissing(
          'documents',
          'user_id',
          'INTEGER NOT NULL DEFAULT 0',
        );
        await _addColumnIfMissing(
          'password_entries',
          'user_id',
          'INTEGER NOT NULL DEFAULT 0',
        );
        await _addColumnIfMissing(
          'backup_history',
          'user_id',
          'INTEGER NOT NULL DEFAULT 0',
        );
        await _addColumnIfMissing(
          'upload_history',
          'user_id',
          'INTEGER NOT NULL DEFAULT 0',
        );
        await _addColumnIfMissing(
          'categories',
          'user_id',
          'INTEGER NOT NULL DEFAULT 0',
        );
        await _createV5Indexes();

        // Assign pre-existing legacy rows (`user_id = 0`) to the original
        // first user account so existing user keeps all their data on Sign In,
        // while any newly created user account starts 100% empty and clean!
        final firstUser = await customSelect(
          'SELECT id FROM users ORDER BY id ASC LIMIT 1',
        ).getSingleOrNull();
        final ownerId = firstUser?.read<int>('id');
        if (ownerId != null && ownerId > 0) {
          for (final table in const [
            'folders',
            'documents',
            'password_entries',
            'backup_history',
            'upload_history',
            'categories',
          ]) {
            await customStatement(
              'UPDATE $table SET user_id = ? WHERE user_id = 0',
              [ownerId],
            );
          }
        }
      }
    },
  );

  Future<void> _createCoreTables() async {
    await customStatement(
      'CREATE TABLE folders (id INTEGER PRIMARY KEY AUTOINCREMENT, user_id INTEGER NOT NULL DEFAULT 0, name TEXT NOT NULL, parent_id INTEGER, is_favourite INTEGER NOT NULL DEFAULT 0, created_at INTEGER NOT NULL, FOREIGN KEY(parent_id) REFERENCES folders(id) ON DELETE SET NULL)',
    );
    await customStatement(
      "CREATE TABLE documents (id INTEGER PRIMARY KEY AUTOINCREMENT, user_id INTEGER NOT NULL DEFAULT 0, name TEXT NOT NULL, original_name TEXT NOT NULL, relative_path TEXT NOT NULL, mime_type TEXT NOT NULL, size_bytes INTEGER NOT NULL, folder_id INTEGER, is_favourite INTEGER NOT NULL DEFAULT 0, is_scanned INTEGER NOT NULL DEFAULT 0, category TEXT NOT NULL DEFAULT 'Other', source_uri TEXT, sha256_hash TEXT, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL, FOREIGN KEY(folder_id) REFERENCES folders(id) ON DELETE SET NULL)",
    );
    await customStatement(
      "CREATE TABLE password_entries (id INTEGER PRIMARY KEY AUTOINCREMENT, user_id INTEGER NOT NULL DEFAULT 0, title TEXT NOT NULL, username TEXT NOT NULL DEFAULT '', email TEXT NOT NULL DEFAULT '', encrypted_password TEXT NOT NULL, url TEXT NOT NULL DEFAULT '', category TEXT NOT NULL DEFAULT 'General', encrypted_notes TEXT NOT NULL DEFAULT '', is_favourite INTEGER NOT NULL DEFAULT 0, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL)",
    );
    await customStatement(
      'CREATE TABLE categories (id INTEGER PRIMARY KEY AUTOINCREMENT, user_id INTEGER NOT NULL DEFAULT 0, name TEXT NOT NULL, type TEXT NOT NULL)',
    );
    await customStatement(
      'CREATE TABLE app_settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)',
    );
    await customStatement(
      'CREATE TABLE backup_history (id INTEGER PRIMARY KEY AUTOINCREMENT, user_id INTEGER NOT NULL DEFAULT 0, file_name TEXT NOT NULL, file_path TEXT, size_bytes INTEGER NOT NULL, item_count INTEGER NOT NULL DEFAULT 0, is_automatic INTEGER NOT NULL DEFAULT 0, created_at INTEGER NOT NULL, successful INTEGER NOT NULL DEFAULT 0)',
    );
    await customStatement(
      'CREATE TABLE document_tags (id INTEGER PRIMARY KEY AUTOINCREMENT, document_id INTEGER NOT NULL, tag TEXT NOT NULL, FOREIGN KEY(document_id) REFERENCES documents(id) ON DELETE CASCADE)',
    );
    await customStatement(
      'CREATE INDEX documents_folder_idx ON documents(folder_id)',
    );
    await customStatement('CREATE INDEX documents_name_idx ON documents(name)');
    await customStatement(
      'CREATE INDEX password_category_idx ON password_entries(category)',
    );
  }

  Future<void> _createV3Tables() async {
    await customStatement(
      'CREATE TABLE IF NOT EXISTS users ('
      'id INTEGER PRIMARY KEY AUTOINCREMENT, '
      'full_name TEXT NOT NULL, '
      'username TEXT NOT NULL UNIQUE COLLATE NOCASE, '
      'email TEXT NOT NULL UNIQUE COLLATE NOCASE, '
      'password_hash TEXT NOT NULL, '
      'password_salt TEXT NOT NULL, '
      'avatar_color INTEGER NOT NULL DEFAULT 4281425055, '
      'created_at INTEGER NOT NULL, '
      'updated_at INTEGER NOT NULL'
      ')',
    );
    await customStatement(
      'CREATE TABLE IF NOT EXISTS recent_files ('
      'document_id INTEGER PRIMARY KEY, '
      'last_opened_at INTEGER NOT NULL, '
      'open_count INTEGER NOT NULL DEFAULT 1, '
      'FOREIGN KEY(document_id) REFERENCES documents(id) ON DELETE CASCADE'
      ')',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS recent_files_opened_idx ON recent_files(last_opened_at DESC)',
    );
  }

  Future<void> _createV4Tables() async {
    await customStatement(
      'CREATE TABLE IF NOT EXISTS upload_history ('
      'id INTEGER PRIMARY KEY AUTOINCREMENT, '
      'user_id INTEGER NOT NULL DEFAULT 0, '
      'file_name TEXT NOT NULL, '
      'source_path TEXT, '
      'document_id INTEGER, '
      'mime_type TEXT NOT NULL, '
      "category TEXT NOT NULL DEFAULT 'Other', "
      'size_bytes INTEGER NOT NULL, '
      'uploaded_bytes INTEGER NOT NULL DEFAULT 0, '
      "target TEXT NOT NULL DEFAULT 'local', "
      "status TEXT NOT NULL DEFAULT 'queued', "
      'sha256_hash TEXT, '
      'error_message TEXT, '
      'created_at INTEGER NOT NULL, '
      'updated_at INTEGER NOT NULL'
      ')',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS upload_history_created_idx ON upload_history(created_at DESC)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS documents_sha256_idx ON documents(sha256_hash)',
    );
  }

  Future<void> _createV5Indexes() async {
    await customStatement(
      'CREATE INDEX IF NOT EXISTS documents_user_idx ON documents(user_id, created_at DESC)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS folders_user_idx ON folders(user_id, name)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS passwords_user_idx ON password_entries(user_id)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS uploads_user_idx ON upload_history(user_id, created_at DESC)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS backups_user_idx ON backup_history(user_id, created_at DESC)',
    );
  }

  Future<void> _addColumnIfMissing(
    String table,
    String column,
    String definition,
  ) async {
    final info = await customSelect('PRAGMA table_info($table)').get();
    final exists = info.any((row) => row.read<String>('name') == column);
    if (!exists) {
      await customStatement(
        'ALTER TABLE $table ADD COLUMN $column $definition',
      );
    }
  }

  Future<void> ensureDefaults() async {}

  // --- Users ---
  Future<bool> hasAnyUsers() async {
    final row = await customSelect(
      'SELECT COUNT(*) AS c FROM users',
    ).getSingle();
    return row.read<int>('c') > 0;
  }

  UserRow _mapUser(QueryRow r) => UserRow(
    id: r.read<int>('id'),
    fullName: r.read<String>('full_name'),
    username: r.read<String>('username'),
    email: r.read<String>('email'),
    passwordHash: r.read<String>('password_hash'),
    passwordSalt: r.read<String>('password_salt'),
    avatarColor: r.read<int>('avatar_color'),
    createdAt: DateTime.fromMillisecondsSinceEpoch(r.read<int>('created_at')),
    updatedAt: DateTime.fromMillisecondsSinceEpoch(r.read<int>('updated_at')),
  );

  Future<UserRow?> findUserById(int id) async {
    final row = await customSelect(
      'SELECT * FROM users WHERE id = ? LIMIT 1',
      variables: [Variable.withInt(id)],
    ).getSingleOrNull();
    return row == null ? null : _mapUser(row);
  }

  Future<List<UserRow>> listUsers() async {
    final rows = await customSelect(
      'SELECT * FROM users ORDER BY updated_at DESC, id DESC',
    ).get();
    return rows.map(_mapUser).toList();
  }

  Future<UserRow?> findUserByUsernameOrEmail(String identifier) async {
    final matches = await findUsersForLogin(identifier);
    return matches.isEmpty ? null : matches.first;
  }

  Future<List<UserRow>> findUsersForLogin(String identifier) async {
    final cleaned = identifier
        .replaceAll(RegExp(r'[\u200B-\u200D\uFEFF]'), '')
        .trim();
    if (cleaned.isEmpty) return const [];
    final withoutAt = cleaned.replaceFirst(RegExp(r'^@+'), '').trim();
    final rows = await customSelect(
      'SELECT * FROM users '
      'WHERE lower(trim(email)) = lower(?) '
      'OR lower(trim(username)) = lower(?) '
      'OR lower(trim(username)) = lower(?) '
      'OR lower(trim(full_name)) = lower(?) '
      'ORDER BY CASE '
      '  WHEN lower(trim(email)) = lower(?) THEN 0 '
      '  WHEN lower(trim(username)) = lower(?) THEN 1 '
      '  ELSE 2 '
      'END, id ASC',
      variables: [
        Variable.withString(cleaned),
        Variable.withString(cleaned),
        Variable.withString(withoutAt),
        Variable.withString(cleaned),
        Variable.withString(cleaned),
        Variable.withString(withoutAt),
      ],
    ).get();
    return rows.map(_mapUser).toList();
  }

  Future<bool> isUsernameTaken(String username, {int? excludeUserId}) async {
    final row = await customSelect(
      excludeUserId == null
          ? 'SELECT COUNT(*) AS c FROM users WHERE lower(username) = lower(?)'
          : 'SELECT COUNT(*) AS c FROM users WHERE lower(username) = lower(?) AND id != ?',
      variables: [
        Variable.withString(username.trim()),
        if (excludeUserId != null) Variable.withInt(excludeUserId),
      ],
    ).getSingle();
    return row.read<int>('c') > 0;
  }

  Future<bool> isEmailTaken(String email, {int? excludeUserId}) async {
    final row = await customSelect(
      excludeUserId == null
          ? 'SELECT COUNT(*) AS c FROM users WHERE lower(email) = lower(?)'
          : 'SELECT COUNT(*) AS c FROM users WHERE lower(email) = lower(?) AND id != ?',
      variables: [
        Variable.withString(email.trim()),
        if (excludeUserId != null) Variable.withInt(excludeUserId),
      ],
    ).getSingle();
    return row.read<int>('c') > 0;
  }

  Future<UserRow> createUser({
    required String fullName,
    required String username,
    required String email,
    required String passwordHash,
    required String passwordSalt,
    int avatarColor = 0xFF315C9F,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final id = await customInsert(
      'INSERT INTO users(full_name, username, email, password_hash, password_salt, avatar_color, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
      variables: [
        Variable.withString(fullName.trim()),
        Variable.withString(username.trim()),
        Variable.withString(email.trim().toLowerCase()),
        Variable.withString(passwordHash),
        Variable.withString(passwordSalt),
        Variable.withInt(avatarColor),
        Variable.withInt(now),
        Variable.withInt(now),
      ],
    );
    _notifyTables(const ['users']);
    return (await findUserById(id))!;
  }

  Future<UserRow> updateUserProfile({
    required int userId,
    required String fullName,
    required String username,
    required String email,
    int? avatarColor,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await customStatement(
      avatarColor == null
          ? 'UPDATE users SET full_name = ?, username = ?, email = ?, updated_at = ? WHERE id = ?'
          : 'UPDATE users SET full_name = ?, username = ?, email = ?, avatar_color = ?, updated_at = ? WHERE id = ?',
      [
        fullName.trim(),
        username.trim(),
        email.trim().toLowerCase(),
        ?avatarColor,
        now,
        userId,
      ],
    );
    _notifyTables(const ['users']);
    return (await findUserById(userId))!;
  }

  Future<void> updateUserPassword({
    required int userId,
    required String passwordHash,
    required String passwordSalt,
  }) => _writeAndNotify(
    'UPDATE users SET password_hash = ?, password_salt = ?, updated_at = ? WHERE id = ?',
    [passwordHash, passwordSalt, DateTime.now().millisecondsSinceEpoch, userId],
    const ['users'],
  );

  // --- Folders (scoped to _activeUserId) ---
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
      'SELECT id, name, parent_id, is_favourite, created_at FROM folders WHERE user_id = ? ORDER BY name',
      variables: [Variable.withInt(_activeUserId)],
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

  Future<bool> folderExistsInParent(
    String name, {
    int? parentId,
    int? excludeId,
  }) async {
    final row = await customSelect(
      excludeId == null
          ? 'SELECT COUNT(*) AS c FROM folders WHERE user_id = ? AND parent_id IS ? AND lower(name) = lower(?)'
          : 'SELECT COUNT(*) AS c FROM folders WHERE user_id = ? AND parent_id IS ? AND lower(name) = lower(?) AND id != ?',
      variables: [
        Variable.withInt(_activeUserId),
        parentId == null
            ? const Variable<int>(null)
            : Variable.withInt(parentId),
        Variable.withString(name.trim()),
        if (excludeId != null) Variable.withInt(excludeId),
      ],
    ).getSingle();
    return row.read<int>('c') > 0;
  }

  /// Finds or creates a root-level folder (such as 'Camera Photos',
  /// 'Screenshots', 'WhatsApp', 'Downloads', or 'PDFs') for the active user
  /// and returns its folder ID.
  Future<int> ensureRootFolder(String name) async {
    final trimmed = name.trim();
    final existing = await customSelect(
      'SELECT id FROM folders WHERE user_id = ? AND parent_id IS NULL AND lower(name) = lower(?) LIMIT 1',
      variables: [
        Variable.withInt(_activeUserId),
        Variable.withString(trimmed),
      ],
    ).getSingleOrNull();
    if (existing != null) {
      return existing.read<int>('id');
    }
    final id = await customInsert(
      'INSERT INTO folders(user_id, name, parent_id, created_at) VALUES (?, ?, NULL, ?)',
      variables: [
        Variable.withInt(_activeUserId),
        Variable.withString(trimmed),
        Variable.withInt(DateTime.now().millisecondsSinceEpoch),
      ],
    );
    _notifyTables(const ['folders']);
    return id;
  }

  // --- Documents (scoped to _activeUserId) ---
  DocumentRow _mapDocument(QueryRow r) {
    final createdMs = r.read<int>('created_at');
    final updatedMs = r.readNullable<int>('updated_at') ?? createdMs;
    return DocumentRow(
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
      createdAt: DateTime.fromMillisecondsSinceEpoch(createdMs),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(updatedMs),
      sourceUri: r.readNullable<String>('source_uri'),
      sha256Hash: r.data.containsKey('sha256_hash')
          ? r.readNullable<String>('sha256_hash')
          : null,
    );
  }

  static const String _docSelectColumns =
      'id, name, original_name, relative_path, mime_type, size_bytes, folder_id, is_favourite, is_scanned, category, created_at, updated_at, source_uri, sha256_hash';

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
      'SELECT $_docSelectColumns FROM documents WHERE user_id = ? ORDER BY created_at DESC',
      variables: [Variable.withInt(_activeUserId)],
    ).get();
    return rows.map(_mapDocument).toList();
  }

  Future<DocumentRow?> findDocumentById(int id) async {
    final row = await customSelect(
      'SELECT $_docSelectColumns FROM documents WHERE id = ? AND user_id = ? LIMIT 1',
      variables: [Variable.withInt(id), Variable.withInt(_activeUserId)],
    ).getSingleOrNull();
    return row == null ? null : _mapDocument(row);
  }

  Future<DocumentRow?> findDocumentBySha256(String sha256Hash) async {
    if (sha256Hash.isEmpty) return null;
    final row = await customSelect(
      'SELECT $_docSelectColumns FROM documents WHERE sha256_hash = ? AND user_id = ? LIMIT 1',
      variables: [
        Variable.withString(sha256Hash),
        Variable.withInt(_activeUserId),
      ],
    ).getSingleOrNull();
    return row == null ? null : _mapDocument(row);
  }

  Future<DocumentRow?> findDocumentBySourceUri(String sourceUri) async {
    final row = await customSelect(
      'SELECT $_docSelectColumns FROM documents WHERE source_uri = ? AND user_id = ? LIMIT 1',
      variables: [
        Variable.withString(sourceUri),
        Variable.withInt(_activeUserId),
      ],
    ).getSingleOrNull();
    return row == null ? null : _mapDocument(row);
  }

  Future<DocumentRow?> findDocumentByNameAndSize(
    String originalName,
    int sizeBytes,
  ) async {
    final row = await customSelect(
      'SELECT $_docSelectColumns FROM documents WHERE user_id = ? AND lower(original_name) = lower(?) AND size_bytes = ? LIMIT 1',
      variables: [
        Variable.withInt(_activeUserId),
        Variable.withString(originalName),
        Variable.withInt(sizeBytes),
      ],
    ).getSingleOrNull();
    return row == null ? null : _mapDocument(row);
  }

  // --- Recent Files (scoped via document owner _activeUserId) ---
  Stream<List<RecentFileRow>> watchRecentFiles({int limit = 20}) async* {
    yield await _readRecentFiles(limit: limit);
    await for (final _ in tableUpdates()) {
      yield await _readRecentFiles(limit: limit);
    }
  }

  Future<List<RecentFileRow>> _readRecentFiles({int limit = 20}) async {
    final rows = await customSelect(
      'SELECT d.id, d.name, d.original_name, d.relative_path, d.mime_type, '
      'd.size_bytes, d.folder_id, d.is_favourite, d.is_scanned, d.category, '
      'd.created_at, d.updated_at, d.source_uri, d.sha256_hash, '
      'rf.last_opened_at, rf.open_count '
      'FROM recent_files rf '
      'INNER JOIN documents d ON d.id = rf.document_id '
      'WHERE d.user_id = ? '
      'ORDER BY rf.last_opened_at DESC '
      'LIMIT ?',
      variables: [Variable.withInt(_activeUserId), Variable.withInt(limit)],
    ).get();
    return rows
        .map(
          (r) => RecentFileRow(
            document: _mapDocument(r),
            lastOpenedAt: DateTime.fromMillisecondsSinceEpoch(
              r.read<int>('last_opened_at'),
            ),
            openCount: r.read<int>('open_count'),
          ),
        )
        .toList();
  }

  Future<void> recordDocumentOpened(int documentId) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await customStatement(
      'INSERT INTO recent_files(document_id, last_opened_at, open_count) '
      'VALUES (?, ?, 1) '
      'ON CONFLICT(document_id) DO UPDATE SET '
      'last_opened_at = excluded.last_opened_at, '
      'open_count = recent_files.open_count + 1',
      [documentId, now],
    );
    _notifyTables(const ['recent_files']);
  }

  Future<void> removeRecentFile(int documentId) => _writeAndNotify(
    'DELETE FROM recent_files WHERE document_id = ?',
    [documentId],
    const ['recent_files'],
  );

  /// Clears recent history ONLY for the currently signed-in user; never deletes
  /// underlying documents or another user's recent history.
  Future<void> clearRecentFiles() => _writeAndNotify(
    'DELETE FROM recent_files WHERE document_id IN (SELECT id FROM documents WHERE user_id = ?)',
    [_activeUserId],
    const ['recent_files'],
  );

  // --- Backup History (scoped to _activeUserId) ---
  Stream<List<BackupRecordRow>> watchBackupHistory() async* {
    yield await _readBackupHistory();
    await for (final _ in tableUpdates(
      const TableUpdateQuery.onTableName('backup_history'),
    )) {
      yield await _readBackupHistory();
    }
  }

  Future<List<BackupRecordRow>> _readBackupHistory() async {
    final rows = await customSelect(
      'SELECT id, file_name, file_path, size_bytes, item_count, is_automatic, created_at, successful FROM backup_history WHERE user_id = ? ORDER BY created_at DESC',
      variables: [Variable.withInt(_activeUserId)],
    ).get();
    return rows
        .map(
          (r) => BackupRecordRow(
            id: r.read<int>('id'),
            fileName: r.read<String>('file_name'),
            filePath: r.readNullable<String>('file_path'),
            sizeBytes: r.read<int>('size_bytes'),
            itemCount: r.readNullable<int>('item_count') ?? 0,
            isAutomatic: (r.readNullable<int>('is_automatic') ?? 0) == 1,
            createdAt: DateTime.fromMillisecondsSinceEpoch(
              r.read<int>('created_at'),
            ),
            successful: r.read<int>('successful') == 1,
          ),
        )
        .toList();
  }

  Future<int> recordBackup({
    required String fileName,
    String? filePath,
    required int sizeBytes,
    required int itemCount,
    bool isAutomatic = false,
    bool successful = true,
  }) async {
    final id = await customInsert(
      'INSERT INTO backup_history(user_id, file_name, file_path, size_bytes, item_count, is_automatic, created_at, successful) VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
      variables: [
        Variable.withInt(_activeUserId),
        Variable.withString(fileName),
        filePath == null
            ? const Variable<String>(null)
            : Variable.withString(filePath),
        Variable.withInt(sizeBytes),
        Variable.withInt(itemCount),
        Variable.withInt(isAutomatic ? 1 : 0),
        Variable.withInt(DateTime.now().millisecondsSinceEpoch),
        Variable.withInt(successful ? 1 : 0),
      ],
    );
    _notifyTables(const ['backup_history']);
    return id;
  }

  Future<void> deleteBackupRecord(int id) => _writeAndNotify(
    'DELETE FROM backup_history WHERE id = ? AND user_id = ?',
    [id, _activeUserId],
    const ['backup_history'],
  );

  // --- Upload History (scoped to _activeUserId) ---
  UploadRecordRow _mapUploadRecord(QueryRow r) => UploadRecordRow(
    id: r.read<int>('id'),
    fileName: r.read<String>('file_name'),
    sourcePath: r.readNullable<String>('source_path'),
    documentId: r.readNullable<int>('document_id'),
    mimeType: r.read<String>('mime_type'),
    category: r.read<String>('category'),
    sizeBytes: r.read<int>('size_bytes'),
    uploadedBytes: r.read<int>('uploaded_bytes'),
    target: r.read<String>('target'),
    status: r.read<String>('status'),
    sha256Hash: r.readNullable<String>('sha256_hash'),
    errorMessage: r.readNullable<String>('error_message'),
    createdAt: DateTime.fromMillisecondsSinceEpoch(r.read<int>('created_at')),
    updatedAt: DateTime.fromMillisecondsSinceEpoch(r.read<int>('updated_at')),
  );

  Stream<List<UploadRecordRow>> watchUploadHistory({int limit = 100}) async* {
    yield await _readUploadHistory(limit: limit);
    await for (final _ in tableUpdates(
      const TableUpdateQuery.onTableName('upload_history'),
    )) {
      yield await _readUploadHistory(limit: limit);
    }
  }

  Future<List<UploadRecordRow>> _readUploadHistory({int limit = 100}) async {
    final rows = await customSelect(
      'SELECT * FROM upload_history WHERE user_id = ? ORDER BY created_at DESC LIMIT ?',
      variables: [Variable.withInt(_activeUserId), Variable.withInt(limit)],
    ).get();
    return rows.map(_mapUploadRecord).toList();
  }

  Future<UploadRecordRow?> findUploadRecordById(int id) async {
    final row = await customSelect(
      'SELECT * FROM upload_history WHERE id = ? AND user_id = ? LIMIT 1',
      variables: [Variable.withInt(id), Variable.withInt(_activeUserId)],
    ).getSingleOrNull();
    return row == null ? null : _mapUploadRecord(row);
  }

  Future<UploadRecordRow?> findCompletedUploadBySha256(
    String sha256Hash,
    String target,
  ) async {
    if (sha256Hash.isEmpty) return null;
    final row = await customSelect(
      'SELECT * FROM upload_history WHERE user_id = ? AND sha256_hash = ? AND target = ? AND status = ? LIMIT 1',
      variables: [
        Variable.withInt(_activeUserId),
        Variable.withString(sha256Hash),
        Variable.withString(target),
        Variable.withString('completed'),
      ],
    ).getSingleOrNull();
    return row == null ? null : _mapUploadRecord(row);
  }

  Future<int> createUploadRecord({
    required String fileName,
    String? sourcePath,
    int? documentId,
    required String mimeType,
    required String category,
    required int sizeBytes,
    String target = 'local',
    String status = 'queued',
    String? sha256Hash,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final id = await customInsert(
      'INSERT INTO upload_history(user_id, file_name, source_path, document_id, mime_type, category, size_bytes, uploaded_bytes, target, status, sha256_hash, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, 0, ?, ?, ?, ?, ?)',
      variables: [
        Variable.withInt(_activeUserId),
        Variable.withString(fileName),
        sourcePath == null
            ? const Variable<String>(null)
            : Variable.withString(sourcePath),
        documentId == null
            ? const Variable<int>(null)
            : Variable.withInt(documentId),
        Variable.withString(mimeType),
        Variable.withString(category),
        Variable.withInt(sizeBytes),
        Variable.withString(target),
        Variable.withString(status),
        sha256Hash == null
            ? const Variable<String>(null)
            : Variable.withString(sha256Hash),
        Variable.withInt(now),
        Variable.withInt(now),
      ],
    );
    _notifyTables(const ['upload_history']);
    return id;
  }

  Future<void> updateUploadProgress({
    required int id,
    required int uploadedBytes,
    String status = 'uploading',
  }) => _writeAndNotify(
    'UPDATE upload_history SET uploaded_bytes = ?, status = ?, error_message = NULL, updated_at = ? WHERE id = ?',
    [uploadedBytes, status, DateTime.now().millisecondsSinceEpoch, id],
    const ['upload_history'],
  );

  Future<void> completeUploadRecord({
    required int id,
    required int sizeBytes,
    int? documentId,
    String? sha256Hash,
    String? preservedSourcePath,
  }) => _writeAndNotify(
    "UPDATE upload_history SET uploaded_bytes = ?, document_id = COALESCE(?, document_id), sha256_hash = COALESCE(?, sha256_hash), source_path = ?, status = 'completed', error_message = NULL, updated_at = ? WHERE id = ?",
    [
      sizeBytes,
      documentId,
      sha256Hash,
      preservedSourcePath,
      DateTime.now().millisecondsSinceEpoch,
      id,
    ],
    const ['upload_history'],
  );

  Future<void> failUploadRecord({
    required int id,
    required String errorMessage,
  }) => _writeAndNotify(
    "UPDATE upload_history SET status = 'failed', error_message = ?, updated_at = ? WHERE id = ?",
    [errorMessage, DateTime.now().millisecondsSinceEpoch, id],
    const ['upload_history'],
  );

  Future<void> cancelUploadRecord(int id) => _writeAndNotify(
    "UPDATE upload_history SET status = 'cancelled', error_message = 'Cancelled by user', updated_at = ? WHERE id = ?",
    [DateTime.now().millisecondsSinceEpoch, id],
    const ['upload_history'],
  );

  Future<void> deleteUploadRecord(int id) => _writeAndNotify(
    'DELETE FROM upload_history WHERE id = ? AND user_id = ?',
    [id, _activeUserId],
    const ['upload_history'],
  );

  Future<void> clearCompletedUploadHistory() => _writeAndNotify(
    "DELETE FROM upload_history WHERE user_id = ? AND status IN ('completed', 'cancelled')",
    [_activeUserId],
    const ['upload_history'],
  );

  // --- Passwords (scoped to _activeUserId) ---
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
      'SELECT id, title, username, email, encrypted_password, url, category, encrypted_notes, is_favourite, created_at, updated_at FROM password_entries WHERE user_id = ? ORDER BY title',
      variables: [Variable.withInt(_activeUserId)],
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

  void notifyTablesUpdated(Iterable<String> tableNames) {
    _notifyTables(tableNames);
  }

  // --- Per-User Settings ---
  String _scopedSettingKey(String key) =>
      _activeUserId > 0 ? 'u$_activeUserId:$key' : key;

  Future<String?> getAppSetting(String key) async {
    final scopedKey = _scopedSettingKey(key);
    final row = await customSelect(
      'SELECT value FROM app_settings WHERE key = ? LIMIT 1',
      variables: [Variable.withString(scopedKey)],
    ).getSingleOrNull();
    if (row != null) return row.read<String>('value');

    // Legacy fallback ONLY for the first original user (`id == 1`)
    if (_activeUserId == 1) {
      final legacy = await customSelect(
        'SELECT value FROM app_settings WHERE key = ? LIMIT 1',
        variables: [Variable.withString(key)],
      ).getSingleOrNull();
      return legacy?.read<String>('value');
    }
    return null;
  }

  Future<Map<String, String>> getAllSettings() async {
    if (_activeUserId > 0) {
      final prefix = 'u$_activeUserId:';
      final rows = await customSelect(
        'SELECT key, value FROM app_settings WHERE key LIKE ?',
        variables: [Variable.withString('$prefix%')],
      ).get();
      final result = <String, String>{};
      if (_activeUserId == 1) {
        final legacyRows = await customSelect(
          'SELECT key, value FROM app_settings WHERE key NOT LIKE ?',
          variables: [Variable.withString('u%:%')],
        ).get();
        for (final r in legacyRows) {
          result[r.read<String>('key')] = r.read<String>('value');
        }
      }
      for (final r in rows) {
        final fullKey = r.read<String>('key');
        result[fullKey.substring(prefix.length)] = r.read<String>('value');
      }
      return result;
    }

    final rows = await customSelect(
      'SELECT key, value FROM app_settings WHERE key NOT LIKE ?',
      variables: [Variable.withString('u%:%')],
    ).get();
    return {
      for (final row in rows)
        row.read<String>('key'): row.read<String>('value'),
    };
  }

  Future<void> saveAppSetting(String key, String value) => _writeAndNotify(
    'INSERT OR REPLACE INTO app_settings(key, value) VALUES (?, ?)',
    [_scopedSettingKey(key), value],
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
    'INSERT INTO folders(user_id, name, parent_id, created_at) VALUES (?, ?, ?, ?)',
    [
      _activeUserId,
      name.trim(),
      parentId,
      DateTime.now().millisecondsSinceEpoch,
    ],
    const ['folders'],
  );

  Future<void> renameFolder(int id, String name) => _writeAndNotify(
    'UPDATE folders SET name = ? WHERE id = ? AND user_id = ?',
    [name.trim(), id, _activeUserId],
    const ['folders'],
  );

  Future<void> deleteFolder(int id) async {
    await transaction(() async {
      await customStatement(
        'UPDATE documents SET folder_id = NULL WHERE folder_id = ? AND user_id = ?',
        [id, _activeUserId],
      );
      await customStatement(
        'UPDATE folders SET parent_id = NULL WHERE parent_id = ? AND user_id = ?',
        [id, _activeUserId],
      );
      await customStatement(
        'DELETE FROM folders WHERE id = ? AND user_id = ?',
        [id, _activeUserId],
      );
    });
    _notifyTables(const ['folders', 'documents']);
  }

  Future<void> moveDocument(int documentId, int? folderId) => _writeAndNotify(
    'UPDATE documents SET folder_id = ?, updated_at = ? WHERE id = ? AND user_id = ?',
    [
      folderId,
      DateTime.now().millisecondsSinceEpoch,
      documentId,
      _activeUserId,
    ],
    const ['documents'],
  );

  Future<void> moveDocumentsBulk(
    Iterable<int> documentIds,
    int? folderId,
  ) async {
    final ids = documentIds.toList();
    if (ids.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    await transaction(() async {
      for (final id in ids) {
        await customStatement(
          'UPDATE documents SET folder_id = ?, updated_at = ? WHERE id = ? AND user_id = ?',
          [folderId, now, id, _activeUserId],
        );
      }
    });
    _notifyTables(const ['documents']);
  }

  Future<void> renameDocument(int id, String name) => _writeAndNotify(
    'UPDATE documents SET name = ?, updated_at = ? WHERE id = ? AND user_id = ?',
    [name.trim(), DateTime.now().millisecondsSinceEpoch, id, _activeUserId],
    const ['documents'],
  );

  Future<void> toggleDocumentFavourite(int id, bool isFavourite) =>
      _writeAndNotify(
        'UPDATE documents SET is_favourite = ?, updated_at = ? WHERE id = ? AND user_id = ?',
        [
          isFavourite ? 1 : 0,
          DateTime.now().millisecondsSinceEpoch,
          id,
          _activeUserId,
        ],
        const ['documents'],
      );

  Future<int> importDocument({
    required String name,
    required String relativePath,
    required String mimeType,
    required int sizeBytes,
    String category = 'Other',
    bool isScanned = false,
    int? folderId,
    String? originalName,
    String? sourceUri,
    String? sha256Hash,
    int? createdAtMs,
  }) async {
    final now = createdAtMs ?? DateTime.now().millisecondsSinceEpoch;
    final id = await customInsert(
      'INSERT INTO documents(user_id, name, original_name, relative_path, mime_type, size_bytes, folder_id, is_scanned, category, source_uri, sha256_hash, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      variables: [
        Variable.withInt(_activeUserId),
        Variable.withString(name),
        Variable.withString(originalName ?? name),
        Variable.withString(relativePath),
        Variable.withString(mimeType),
        Variable.withInt(sizeBytes),
        folderId == null
            ? const Variable<int>(null)
            : Variable.withInt(folderId),
        Variable.withInt(isScanned ? 1 : 0),
        Variable.withString(category),
        sourceUri == null
            ? const Variable<String>(null)
            : Variable.withString(sourceUri),
        sha256Hash == null
            ? const Variable<String>(null)
            : Variable.withString(sha256Hash),
        Variable.withInt(now),
        Variable.withInt(DateTime.now().millisecondsSinceEpoch),
      ],
    );
    _notifyTables(const ['documents']);
    return id;
  }

  Future<void> addPassword({
    required String title,
    required String username,
    required String email,
    required String encryptedPassword,
    required String url,
    required String category,
    required String encryptedNotes,
  }) => _writeAndNotify(
    'INSERT INTO password_entries(user_id, title, username, email, encrypted_password, url, category, encrypted_notes, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
    [
      _activeUserId,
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

  Future<void> deleteDocument(int id) async {
    await transaction(() async {
      await customStatement('DELETE FROM recent_files WHERE document_id = ?', [
        id,
      ]);
      await customStatement(
        'DELETE FROM documents WHERE id = ? AND user_id = ?',
        [id, _activeUserId],
      );
    });
    _notifyTables(const ['documents', 'recent_files']);
  }

  Future<void> deleteDocumentsBulk(Iterable<int> ids) async {
    final list = ids.toList();
    if (list.isEmpty) return;
    await transaction(() async {
      for (final id in list) {
        await customStatement(
          'DELETE FROM recent_files WHERE document_id = ?',
          [id],
        );
        await customStatement(
          'DELETE FROM documents WHERE id = ? AND user_id = ?',
          [id, _activeUserId],
        );
      }
    });
    _notifyTables(const ['documents', 'recent_files']);
  }

  Future<void> deletePassword(int id) => _writeAndNotify(
    'DELETE FROM password_entries WHERE id = ? AND user_id = ?',
    [id, _activeUserId],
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
    'UPDATE password_entries SET title = ?, username = ?, email = ?, encrypted_password = ?, url = ?, category = ?, encrypted_notes = ?, updated_at = ? WHERE id = ? AND user_id = ?',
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
      _activeUserId,
    ],
    const ['password_entries'],
  );

  Future<void> updatePasswordProfileSecrets({
    required int id,
    required String username,
    required String email,
    required String url,
  }) => _writeAndNotify(
    'UPDATE password_entries SET username = ?, email = ?, url = ?, updated_at = ? WHERE id = ? AND user_id = ?',
    [
      username,
      email,
      url,
      DateTime.now().millisecondsSinceEpoch,
      id,
      _activeUserId,
    ],
    const ['password_entries'],
  );

  Future<void> deleteAllForRestore() async {
    await transaction(() async {
      await customStatement(
        'DELETE FROM recent_files WHERE document_id IN (SELECT id FROM documents WHERE user_id = ?)',
        [_activeUserId],
      );
      await customStatement(
        'DELETE FROM document_tags WHERE document_id IN (SELECT id FROM documents WHERE user_id = ?)',
        [_activeUserId],
      );
      await customStatement('DELETE FROM documents WHERE user_id = ?', [
        _activeUserId,
      ]);
      await customStatement('DELETE FROM password_entries WHERE user_id = ?', [
        _activeUserId,
      ]);
      await customStatement('DELETE FROM folders WHERE user_id = ?', [
        _activeUserId,
      ]);
      await customStatement('DELETE FROM categories WHERE user_id = ?', [
        _activeUserId,
      ]);
      if (_activeUserId > 0) {
        await customStatement('DELETE FROM app_settings WHERE key LIKE ?', [
          'u$_activeUserId:%',
        ]);
      } else {
        await customStatement(
          'DELETE FROM app_settings WHERE key NOT LIKE ?',
          ['u%:%'],
        );
      }
    });
    _notifyTables(const [
      'recent_files',
      'document_tags',
      'documents',
      'password_entries',
      'folders',
      'categories',
      'app_settings',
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
