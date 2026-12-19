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
    final count = await customSelect(
      'SELECT COUNT(*) AS c FROM folders',
    ).getSingle();
    if (count.read<int>('c') == 0) {
      await transaction(() async {
        for (final name in const [
          'Personal',
          'Passport & Visa',
          'Education',
          'Financial',
          'Certificates',
          'Work Documents',
          'Projects',
          'Scanned Documents',
        ]) {
          await customStatement(
            'INSERT INTO folders(name, created_at) VALUES (?, ?)',
            [name, DateTime.now().millisecondsSinceEpoch],
          );
        }
      });
    }

    final documentCount = await customSelect(
      'SELECT COUNT(*) AS c FROM documents',
    ).getSingle();
    if (documentCount.read<int>('c') == 0) {
      final now = DateTime.now();
      final demoDocuments = [
        (
          'Passport',
          'passport.pdf',
          'demo/passport.pdf',
          'application/pdf',
          248000,
          'Passport & Visa',
          'Identity',
          true,
        ),
        (
          'University Degree',
          'degree.pdf',
          'demo/degree.pdf',
          'application/pdf',
          184000,
          'Education',
          'Education',
          false,
        ),
        (
          'House Lease',
          'lease-agreement.pdf',
          'demo/lease-agreement.pdf',
          'application/pdf',
          320000,
          'Personal',
          'Legal',
          true,
        ),
        (
          'Tax Return 2025',
          'tax-return-2025.pdf',
          'demo/tax-return-2025.pdf',
          'application/pdf',
          412000,
          'Financial',
          'Financial',
          false,
        ),
        (
          'Employment Contract',
          'employment-contract.pdf',
          'demo/employment-contract.pdf',
          'application/pdf',
          268000,
          'Work Documents',
          'Work',
          false,
        ),
        (
          'Vaccination Certificate',
          'vaccination-certificate.jpg',
          'demo/vaccination-certificate.jpg',
          'image/jpeg',
          96000,
          'Certificates',
          'Health',
          true,
        ),
      ];

      await transaction(() async {
        for (var index = 0; index < demoDocuments.length; index++) {
          final item = demoDocuments[index];
          await customStatement(
            '''
            INSERT INTO documents(
              name, original_name, relative_path, mime_type, size_bytes,
              folder_id, is_favourite, is_scanned, category, created_at, updated_at
            )
            SELECT ?, ?, ?, ?, ?, id, ?, ?, ?, ?, ?
            FROM folders
            WHERE name = ?
            ''',
            [
              item.$1,
              item.$2,
              item.$3,
              item.$4,
              item.$5,
              item.$8 ? 1 : 0,
              index < 3 ? 1 : 0,
              item.$7,
              now.subtract(Duration(days: index * 4)).millisecondsSinceEpoch,
              now.subtract(Duration(days: index * 2)).millisecondsSinceEpoch,
              item.$6,
            ],
          );
        }
      });
    }

    await _ensureDemoDocumentFiles();
    await _syncDemoDocumentMetadata();

    final categoryCount = await customSelect(
      'SELECT COUNT(*) AS c FROM categories',
    ).getSingle();
    if (categoryCount.read<int>('c') == 0) {
      for (final name in const [
        'General',
        'Social',
        'Financial',
        'Work',
        'Shopping',
      ]) {
        await customStatement(
          'INSERT INTO categories(name, type) VALUES (?, \'password\')',
          [name],
        );
      }
    }
  }

  Future<void> _ensureDemoDocumentFiles() async {
    final dir = await getApplicationDocumentsDirectory();
    final demoFiles = <String, String>{
      'vault_files/demo/passport.pdf': 'Passport',
      'vault_files/demo/degree.pdf': 'University Degree',
      'vault_files/demo/lease-agreement.pdf': 'House Lease',
      'vault_files/demo/tax-return-2025.pdf': 'Tax Return 2025',
      'vault_files/demo/employment-contract.pdf': 'Employment Contract',
    };

    for (final entry in demoFiles.entries) {
      final file = File(p.join(dir.path, entry.key));
      if (await file.exists()) continue;
      await file.parent.create(recursive: true);
      final oldFile = File(
        p.join(dir.path, entry.key.replaceFirst('vault_files/', '')),
      );
      if (await oldFile.exists()) {
        await oldFile.copy(file.path);
        await oldFile.delete();
      } else {
        await file.writeAsBytes(_createMinimalPdf(entry.value));
      }
    }

    const imagePath = 'vault_files/demo/vaccination-certificate.jpg';
    final image = File(p.join(dir.path, imagePath));
    if (!await image.exists()) {
      await image.parent.create(recursive: true);
      final oldImage = File(
        p.join(dir.path, imagePath.replaceFirst('vault_files/', '')),
      );
      if (await oldImage.exists()) {
        await oldImage.copy(image.path);
        await oldImage.delete();
      } else {
        await image.writeAsString('Demo vaccination certificate', flush: true);
      }
    }
  }

  Future<void> _syncDemoDocumentMetadata() async {
    final dir = await getApplicationDocumentsDirectory();
    for (final fileName in const [
      'passport.pdf',
      'degree.pdf',
      'lease-agreement.pdf',
      'tax-return-2025.pdf',
      'employment-contract.pdf',
      'vaccination-certificate.jpg',
    ]) {
      final relativePath = 'vault_files/demo/$fileName';
      final file = File(p.join(dir.path, relativePath));
      final size = await file.length();
      await customStatement(
        'UPDATE documents SET relative_path = ?, size_bytes = ? WHERE relative_path = ?',
        [relativePath, size, 'demo/$fileName'],
      );
      await customStatement(
        'UPDATE documents SET size_bytes = ? WHERE relative_path = ?',
        [size, relativePath],
      );
    }
  }

  List<int> _createMinimalPdf(String title) {
    final stream = StringBuffer();
    stream.write('%PDF-1.4\n');

    final objects = <String>[
      '1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n',
      '2 0 obj\n<< /Type /Pages /Kids [3 0 R] /Count 1 >>\nendobj\n',
      '3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>\nendobj\n',
      '4 0 obj\n<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>\nendobj\n',
    ];

    final escapedTitle = title.replaceAll('\\', '\\\\').replaceAll(')', '\\)');
    final content =
        'BT\n/F1 24 Tf\n72 700 Td\n($escapedTitle) Tj\n0 -36 Td\n/F1 12 Tf\n(Demo document) Tj\nET\n';
    objects.add(
      '5 0 obj\n<< /Length ${content.length} >>\nstream\n$content\nendstream\nendobj\n',
    );

    final offsets = <int>[0];
    var offset = stream.length;
    for (final object in objects) {
      offsets.add(offset);
      stream.write(object);
      offset = stream.length;
    }

    final xrefOffset = stream.length;
    stream.write('xref\n0 ${offsets.length}\n');
    stream.write('0000000000 65535 f \n');
    for (var i = 1; i < offsets.length; i++) {
      stream.write('${offsets[i].toString().padLeft(10, '0')} 00000 n \n');
    }
    stream.write(
      'trailer\n<< /Size ${offsets.length} /Root 1 0 R >>\nstartxref\n$xrefOffset\n%%EOF',
    );

    return stream.toString().codeUnits;
  }

  Stream<List<FolderRow>> watchFolders() =>
      customSelect(
        'SELECT id, name, parent_id, is_favourite, created_at FROM folders ORDER BY name',
      ).watch().map(
        (rows) => rows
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
            .toList(),
      );

  Stream<List<DocumentRow>> watchDocuments() =>
      customSelect(
        'SELECT id, name, original_name, relative_path, mime_type, size_bytes, folder_id, is_favourite, is_scanned, category, created_at FROM documents ORDER BY created_at DESC',
      ).watch().map(
        (rows) => rows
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
            .toList(),
      );

  Stream<List<PasswordRow>> watchPasswords() =>
      customSelect(
        'SELECT id, title, username, email, encrypted_password, url, category, encrypted_notes, is_favourite, created_at, updated_at FROM password_entries ORDER BY title',
      ).watch().map(
        (rows) => rows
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
            .toList(),
      );

  Future<void> createFolder(String name, {int? parentId}) => customStatement(
    'INSERT INTO folders(name, parent_id, created_at) VALUES (?, ?, ?)',
    [name.trim(), parentId, DateTime.now().millisecondsSinceEpoch],
  );

  Future<void> renameFolder(int id, String name) => customStatement(
    'UPDATE folders SET name = ? WHERE id = ?',
    [name.trim(), id],
  );

  Future<void> deleteFolder(int id) => transaction(() async {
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

  Future<void> moveDocument(int documentId, int? folderId) => customStatement(
    'UPDATE documents SET folder_id = ?, updated_at = ? WHERE id = ?',
    [folderId, DateTime.now().millisecondsSinceEpoch, documentId],
  );

  Future<void> renameDocument(int id, String name) => customStatement(
    'UPDATE documents SET name = ?, updated_at = ? WHERE id = ?',
    [name.trim(), DateTime.now().millisecondsSinceEpoch, id],
  );

  Future<void> importDocument({
    required String name,
    required String relativePath,
    required String mimeType,
    required int sizeBytes,
    bool isScanned = false,
    int? folderId,
    String? originalName,
  }) => customStatement(
    'INSERT INTO documents(name, original_name, relative_path, mime_type, size_bytes, folder_id, is_scanned, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
    [
      name,
      originalName ?? name,
      relativePath,
      mimeType,
      sizeBytes,
      folderId,
      isScanned ? 1 : 0,
      DateTime.now().millisecondsSinceEpoch,
      DateTime.now().millisecondsSinceEpoch,
    ],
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
  );

  Future<void> deleteDocument(int id) =>
      customStatement('DELETE FROM documents WHERE id = ?', [id]);
  Future<void> deletePassword(int id) =>
      customStatement('DELETE FROM password_entries WHERE id = ?', [id]);
  Future<void> updatePassword({
    required int id,
    required String title,
    required String username,
    required String email,
    required String encryptedPassword,
    required String url,
    required String category,
    required String encryptedNotes,
  }) => customStatement(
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
  );

  Future<void> updatePasswordProfileSecrets({
    required int id,
    required String username,
    required String email,
    required String url,
  }) => customStatement(
    'UPDATE password_entries SET username = ?, email = ?, url = ?, updated_at = ? WHERE id = ?',
    [username, email, url, DateTime.now().millisecondsSinceEpoch, id],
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
  }
}

QueryExecutor _openConnection() {
  return LazyDatabase(() async {
    final dir = await getApplicationDocumentsDirectory();
    final file = File(p.join(dir.path, 'private_vault.sqlite'));
    return NativeDatabase.createInBackground(file);
  });
}
