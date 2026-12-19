import 'dart:io';

import 'package:android_file_picker/android_file_picker.dart';
import 'package:file_picker/file_picker.dart';
import 'package:drift/drift.dart' show Variable;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdfx/pdfx.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/database/app_database.dart';
import '../../core/providers.dart';
import '../../core/security/vault_security.dart';
import '../scanner/scanner_screen.dart';
import '../settings/settings_screen.dart';

void _bumpVaultRevision(WidgetRef ref) {
  ref.read(vaultRevisionProvider.notifier).update((value) => value + 1);
}

class MainShell extends ConsumerStatefulWidget {
  const MainShell({super.key});

  @override
  ConsumerState<MainShell> createState() => _MainShellState();
}

class _MainShellState extends ConsumerState<MainShell> {
  int _index = 0;
  bool _initializing = true;
  String? _initializationError;

  @override
  void initState() {
    super.initState();
    _initializeVault();
  }

  Future<void> _initializeVault() async {
    try {
      final db = ref.read(databaseProvider);
      await db.ensureDefaults();
      final security = ref.read(vaultSecurityProvider);

      if (!await security.hasPin()) {
        await security.createPin('123456');
      } else if (!security.isUnlocked &&
          !await security.unlockWithDeviceKey()) {
        ref.read(appLockedProvider.notifier).state = true;
        return;
      }

      await _seedDemoPasswords(db, security);

      final entries = await db.watchPasswords().first;
      await db.transaction(() async {
        for (final entry in entries) {
          final username = entry.username.startsWith('enc:v1:')
              ? entry.username
              : await security.encryptSensitive(entry.username);
          final email = entry.email.startsWith('enc:v1:')
              ? entry.email
              : await security.encryptSensitive(entry.email);
          final url = entry.url.startsWith('enc:v1:')
              ? entry.url
              : await security.encryptSensitive(entry.url);
          if (username != entry.username ||
              email != entry.email ||
              url != entry.url) {
            await db.updatePasswordProfileSecrets(
              id: entry.id,
              username: username,
              email: email,
              url: url,
            );
          }
        }
      });
    } catch (error) {
      if (mounted) setState(() => _initializationError = '$error');
    } finally {
      if (mounted) setState(() => _initializing = false);
    }
  }

  void _retryInitialization() {
    setState(() {
      _initializing = true;
      _initializationError = null;
    });
    _initializeVault();
  }

  @override
  Widget build(BuildContext context) {
    if (_initializing) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (_initializationError != null) {
      return Scaffold(
        body: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'Could not initialize vault data: $_initializationError',
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: _retryInitialization,
                    child: const Text('Retry'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }
    final pages = [
      DashboardScreen(onNavigate: (index) => setState(() => _index = index)),
      const PasswordsScreen(),
      const SettingsScreen(),
    ];
    return Scaffold(
      body: IndexedStack(index: _index, children: pages),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: (index) => setState(() => _index = index),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.dashboard_outlined),
            selectedIcon: Icon(Icons.dashboard),
            label: 'Home',
          ),
          // NavigationDestination(
          //   icon: Icon(Icons.folder_outlined),
          //   selectedIcon: Icon(Icons.folder),
          //   label: 'Documents',
          // ),
          NavigationDestination(
            icon: Icon(Icons.lock_outline),
            selectedIcon: Icon(Icons.lock),
            label: 'Passwords',
          ),
          // NavigationDestination(
          //   icon: Icon(Icons.document_scanner_outlined),
          //   selectedIcon: Icon(Icons.document_scanner),
          //   label: 'Scanner',
          // ),
          NavigationDestination(
            icon: Icon(Icons.settings_outlined),
            selectedIcon: Icon(Icons.settings),
            label: 'Settings',
          ),
        ],
      ),
    );
  }
}

Future<void> _seedDemoPasswords(AppDatabase db, VaultSecurity security) async {
  final passwordCount = await db
      .customSelect('SELECT COUNT(*) AS c FROM password_entries')
      .getSingle();
  if (passwordCount.read<int>('c') != 0) return;

  final demoPasswords = [
    (
      'Google',
      'alex.morgan',
      'alex.morgan@example.com',
      'demo-google-password',
      'https://accounts.google.com',
      'Social',
      'Personal email and cloud storage',
    ),
    (
      'Gmail',
      'alex.morgan',
      'alex.morgan@gmail.com',
      'demo-gmail-password',
      'https://mail.google.com',
      'Social',
      'Primary email account',
    ),
    (
      'Microsoft 365',
      'alex.morgan',
      'alex.morgan@company.com',
      'demo-microsoft-password',
      'https://office.com',
      'Work',
      'Work account and document suite',
    ),
    (
      'Chase Bank',
      'alexmorgan',
      'alex.morgan@example.com',
      'demo-bank-password',
      'https://chase.com',
      'Financial',
      'Online banking account',
    ),
    (
      'Amazon',
      'alex.morgan',
      'alex.morgan@example.com',
      'demo-amazon-password',
      'https://amazon.com',
      'Shopping',
      'Shopping account',
    ),
  ];

  await db.transaction(() async {
    for (final item in demoPasswords) {
      await db.addPassword(
        title: item.$1,
        username: await security.encryptSensitive(item.$2),
        email: await security.encryptSensitive(item.$3),
        encryptedPassword: await security.encryptText(item.$4),
        url: await security.encryptSensitive(item.$5),
        category: item.$6,
        encryptedNotes: await security.encryptText(item.$7),
      );
    }
  });
}

class DashboardScreen extends ConsumerWidget {
  const DashboardScreen({super.key, required this.onNavigate});
  final ValueChanged<int> onNavigate;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(vaultRevisionProvider);
    final db = ref.watch(databaseProvider);
    return SafeArea(
      child: StreamBuilder(
        stream: db.watchDocuments(),
        builder: (context, docSnapshot) {
          final docs = docSnapshot.data ?? const [];
          return StreamBuilder(
            stream: db.watchFolders(),
            builder: (context, folderSnapshot) {
              final folders = folderSnapshot.data ?? const [];
              return StreamBuilder(
                stream: db.watchPasswords(),
                builder: (context, passwordSnapshot) {
                  final passwords = passwordSnapshot.data ?? const [];
                  return RefreshIndicator(
                    onRefresh: () async {
                      _bumpVaultRevision(ref);
                      await Future<void>.delayed(
                        const Duration(milliseconds: 100),
                      );
                    },
                    child: CustomScrollView(
                      slivers: [
                        SliverPadding(
                          padding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
                          sliver: SliverToBoxAdapter(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'PrivateVault',
                                  style: Theme.of(context)
                                      .textTheme
                                      .headlineMedium
                                      ?.copyWith(fontWeight: FontWeight.w700),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  'Your private offline vault',
                                  style: Theme.of(context).textTheme.bodyMedium,
                                ),
                              ],
                            ),
                          ),
                        ),
                        SliverPadding(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          sliver: SliverGrid(
                            delegate: SliverChildListDelegate([
                              _StatCard(
                                Icons.description_outlined,
                                'Documents',
                                '${docs.length}',
                                const Color(0xFF4C70A8),
                                onTap: () => Navigator.of(context).push(
                                  MaterialPageRoute<void>(
                                    builder: (_) => const DocumentsScreen(),
                                  ),
                                ),
                              ),
                              _StatCard(
                                Icons.folder_outlined,
                                'Folders',
                                '${folders.length}',
                                const Color(0xFF5B8A72),
                                onTap: () async {
                                  await Navigator.of(context).push(
                                    MaterialPageRoute<void>(
                                      builder: (_) => const _FoldersScreen(),
                                    ),
                                  );
                                },
                              ),
                              _StatCard(
                                Icons.lock_outline,
                                'Passwords',
                                '${passwords.length}',
                                const Color(0xFFA66B53),
                                onTap: () => onNavigate(1),
                              ),
                              _StatCard(
                                Icons.document_scanner_outlined,
                                'Scanned',
                                '${docs.where((d) => d.isScanned).length}',
                                const Color(0xFF765DA8),
                                onTap: () => Navigator.of(context).push(
                                  MaterialPageRoute<void>(
                                    builder: (_) => const ScannerScreen(),
                                  ),
                                ),
                              ),
                            ]),
                            gridDelegate:
                                const SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: 2,
                                  mainAxisSpacing: 10,
                                  crossAxisSpacing: 10,
                                  childAspectRatio: 1.55,
                                ),
                          ),
                        ),
                        SliverPadding(
                          padding: const EdgeInsets.fromLTRB(16, 18, 16, 8),
                          sliver: SliverToBoxAdapter(
                            child: Text(
                              'Quick actions',
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                          ),
                        ),
                        SliverPadding(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          sliver: SliverGrid(
                            delegate: SliverChildListDelegate([
                              _quickAction(
                                context,
                                Icons.upload_file,
                                'Import',
                                () => _importDocuments(context, ref),
                              ),
                              _quickAction(
                                context,
                                Icons.document_scanner,
                                'Scan',
                                () => Navigator.of(context).push(
                                  MaterialPageRoute<void>(
                                    builder: (_) => const ScannerScreen(),
                                  ),
                                ),
                              ),
                              _quickAction(
                                context,
                                Icons.create_new_folder_outlined,
                                'Folder',
                                () => _createFolder(context, ref),
                              ),
                              _quickAction(
                                context,
                                Icons.add_card,
                                'Password',
                                () => _addPassword(context, ref),
                              ),
                            ]),
                            gridDelegate:
                                const SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: 4,
                                  crossAxisSpacing: 8,
                                ),
                          ),
                        ),
                        SliverPadding(
                          padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
                          sliver: SliverToBoxAdapter(
                            child: Text(
                              'Recent documents',
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                          ),
                        ),
                        if (docs.isEmpty)
                          const SliverFillRemaining(
                            hasScrollBody: false,
                            child: Center(child: Text('No documents yet')),
                          )
                        else
                          SliverList.builder(
                            itemCount: docs.length > 8 ? 8 : docs.length,
                            itemBuilder: (_, i) =>
                                _DocumentTile(doc: docs[i], db: db, ref: ref),
                          ),
                      ],
                    ),
                  );
                },
              );
            },
          );
        },
      ),
    );
  }
}

class _StatCard extends StatelessWidget {
  const _StatCard(
    this.icon,
    this.label,
    this.value,
    this.color, {
    required this.onTap,
  });
  final IconData icon;
  final String label;
  final String value;
  final Color color;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Card(
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            CircleAvatar(
              backgroundColor: color.withValues(alpha: .12),
              foregroundColor: color,
              child: Icon(icon),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    value,
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(label, overflow: TextOverflow.ellipsis),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

Widget _quickAction(
  BuildContext context,
  IconData icon,
  String label,
  VoidCallback onTap,
) => InkWell(
  onTap: onTap,
  borderRadius: BorderRadius.circular(16),
  child: Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      CircleAvatar(radius: 24, child: Icon(icon)),
      const SizedBox(height: 6),
      Text(label, style: Theme.of(context).textTheme.labelSmall),
    ],
  ),
);

Future<void> _importDocuments(
  BuildContext context,
  WidgetRef ref, {
  int? folderId,
}) async {
  late final List<PlatformFile> result;
  try {
    result = await FilePicker.pickFiles(
      dialogTitle: 'Import documents',
      type: FileType.custom,
      androidOptions: const FilePickerAndroidOptions(
        safOptions: AndroidSAFOptions(grant: AndroidSAFGrant.lifetime),
      ),
      allowedExtensions: const [
        'pdf',
        'jpg',
        'jpeg',
        'png',
        'webp',
        'doc',
        'docx',
        'xls',
        'xlsx',
        'ppt',
        'pptx',
        'txt',
        'csv',
        'rtf',
        'md',
        'html',
        'htm',
        'odt',
        'ods',
        'odp',
        'odg',
        'epub',
        'json',
        'xml',
        'yaml',
        'yml',
        'eml',
        'tex',
        'log',
      ],
    );
    for (final file in result) {
      if (file is AndroidPlatformFile) {
        final safHandle = file.safHandle;
        if (safHandle != null) await safHandle.releaseGrant();
      }
    }
  } catch (error) {
    if (context.mounted) {
      final message = error.toString().contains('No Activity found')
          ? 'No file manager app is available on this device'
          : 'Could not open file picker: $error';
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
    return;
  }
  if (result.isEmpty) return;
  final files = result
      .where((file) => _isSupportedDocument(file.name))
      .toList();
  if (files.isEmpty) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No supported documents were selected')),
      );
    }
    return;
  }
  var completed = 0;
  final sizes = <PlatformFile, int>{};
  try {
    for (final file in files) {
      final size = await file.length();
      if (size == null) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Could not read the selected file: ${file.name}'),
            ),
          );
        }
        return;
      }
      sizes[file] = size;
    }
  } catch (error) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Could not read selected file information: $error'),
        ),
      );
    }
    return;
  }
  final totalBytes = sizes.values.fold<int>(0, (total, size) => total + size);
  var copiedBytes = 0;
  final progress = ValueNotifier<double>(0);
  if (context.mounted) {
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => AlertDialog(
        title: const Text('Importing documents'),
        content: ValueListenableBuilder<double>(
          valueListenable: progress,
          builder: (context, value, _) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              LinearProgressIndicator(value: value),
              const SizedBox(height: 12),
              Text('${(value * 100).round()}%'),
            ],
          ),
        ),
      ),
    );
  }
  final dir = await getApplicationDocumentsDirectory();
  final vaultDir = Directory(p.join(dir.path, 'vault_files'));
  try {
    await vaultDir.create(recursive: true);
    final db = ref.read(databaseProvider);
    for (final file in files) {
      final ext = p.extension(file.name).replaceFirst('.', '').toLowerCase();
      final destinationName = await _uniqueFileName(vaultDir, file.name);
      final destination = File(p.join(vaultDir.path, destinationName));
      try {
        final sink = destination.openWrite();
        try {
          await for (final chunk in file.readAsByteStream()) {
            sink.add(chunk);
            copiedBytes += chunk.length;
            progress.value = totalBytes == 0
                ? 1
                : (copiedBytes / totalBytes).clamp(0.0, 1.0).toDouble();
          }
          await sink.flush();
        } finally {
          await sink.close();
        }
        final fileSize = await destination.length();
        if (fileSize != sizes[file] || fileSize == 0) {
          throw FileSystemException(
            'The selected file was copied incompletely',
            destination.path,
          );
        }
        await db.importDocument(
          name: destinationName,
          originalName: file.name,
          relativePath: p.relative(destination.path, from: dir.path),
          mimeType: _mimeFor(ext),
          sizeBytes: fileSize,
          folderId: folderId,
        );
        // Sync imported file (PDF, image, Word, Excel, etc.) to FastAPI backend
        try {
          final api = ref.read(apiClientProvider);
          final token = await api.getToken();
          if (token != null && token.isNotEmpty) {
            final bytes = await destination.readAsBytes();
            await api.uploadFiles(
              [(filename: file.name, bytes: bytes, contentType: _mimeFor(ext))],
              folderId: folderId,
              isImport: true,
            );
          }
        } catch (_) {
          // Keep local import intact if backend is temporarily unreachable
        }
      } catch (_) {
        if (await destination.exists()) await destination.delete();
        rethrow;
      }
      completed++;
      progress.value = completed / files.length;
    }
    _bumpVaultRevision(ref);
    if (context.mounted) Navigator.of(context, rootNavigator: true).pop();
    if (context.mounted) {
      final unsupported = result.length - files.length;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '$completed document(s) imported${unsupported > 0 ? '; $unsupported unsupported file(s) skipped' : ''}',
          ),
        ),
      );
    }
  } catch (error) {
    if (context.mounted) Navigator.of(context, rootNavigator: true).pop();
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Import stopped after $completed file(s): $error'),
        ),
      );
    }
  } finally {
    progress.dispose();
  }
}

String _mimeFor(String ext) => switch (ext) {
  'pdf' => 'application/pdf',
  'jpg' || 'jpeg' => 'image/jpeg',
  'png' => 'image/png',
  'webp' => 'image/webp',
  'doc' => 'application/msword',
  'docx' =>
    'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  'xls' => 'application/vnd.ms-excel',
  'xlsx' => 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  'ppt' => 'application/vnd.ms-powerpoint',
  'pptx' =>
    'application/vnd.openxmlformats-officedocument.presentationml.presentation',
  'txt' => 'text/plain',
  'csv' => 'text/csv',
  'rtf' => 'application/rtf',
  'md' => 'text/markdown',
  'html' || 'htm' => 'text/html',
  'odt' => 'application/vnd.oasis.opendocument.text',
  'ods' => 'application/vnd.oasis.opendocument.spreadsheet',
  'odp' => 'application/vnd.oasis.opendocument.presentation',
  'odg' => 'application/vnd.oasis.opendocument.graphics',
  'epub' => 'application/epub+zip',
  'json' => 'application/json',
  'xml' => 'application/xml',
  'yaml' || 'yml' => 'application/yaml',
  'eml' => 'message/rfc822',
  'tex' => 'application/x-tex',
  _ => 'application/octet-stream',
};

bool _isSupportedDocument(String name) => const {
  'pdf',
  'jpg',
  'jpeg',
  'png',
  'webp',
  'doc',
  'docx',
  'xls',
  'xlsx',
  'ppt',
  'pptx',
  'txt',
  'csv',
  'rtf',
  'md',
  'html',
  'htm',
  'odt',
  'ods',
  'odp',
  'odg',
  'epub',
  'json',
  'xml',
  'yaml',
  'yml',
  'eml',
  'tex',
  'log',
}.contains(p.extension(name).replaceFirst('.', '').toLowerCase());

Future<String> _uniqueFileName(Directory directory, String originalName) async {
  final safeName = p
      .basename(originalName)
      .replaceAll(RegExp(r'[\x00-\x1f]'), '_');
  final stem = p.basenameWithoutExtension(safeName);
  final extension = p.extension(safeName);
  var candidate = safeName;
  var suffix = 1;
  while (await File(p.join(directory.path, candidate)).exists()) {
    candidate = '${stem}_$suffix$extension';
    suffix++;
  }
  return candidate;
}

class _CreateFolderResult {
  const _CreateFolderResult(this.name, this.parentId);

  final String name;
  final int? parentId;
}

class _CreateFolderDialog extends StatefulWidget {
  const _CreateFolderDialog({required this.folders});

  final List<FolderRow> folders;

  @override
  State<_CreateFolderDialog> createState() => _CreateFolderDialogState();
}

class _CreateFolderDialogState extends State<_CreateFolderDialog> {
  final _controller = TextEditingController();
  int? _parentId;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    Navigator.pop(
      context,
      _CreateFolderResult(_controller.text.trim(), _parentId),
    );
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Create folder'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          controller: _controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Folder name'),
          onSubmitted: (_) => _submit(),
        ),
        const SizedBox(height: 8),
        DropdownButtonFormField<int?>(
          initialValue: _parentId,
          decoration: const InputDecoration(labelText: 'Parent folder'),
          items: [
            const DropdownMenuItem<int?>(value: null, child: Text('Root')),
            ...widget.folders.map(
              (folder) => DropdownMenuItem<int?>(
                value: folder.id,
                child: Text(folder.name),
              ),
            ),
          ],
          onChanged: (value) => setState(() => _parentId = value),
        ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(onPressed: _submit, child: const Text('Create')),
    ],
  );
}

Future<void> _createFolder(BuildContext context, WidgetRef ref) async {
  final folders = await ref.read(databaseProvider).watchFolders().first;
  if (!context.mounted) return;

  final result = await showDialog<_CreateFolderResult>(
    context: context,
    builder: (_) => _CreateFolderDialog(folders: folders),
  );
  if (result == null) return;

  final name = result.name;
  final parentId = result.parentId;
  if (name.trim().isEmpty) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Folder name cannot be empty')),
      );
    }
    return;
  }
  final db = ref.read(databaseProvider);
  final duplicate = await db
      .customSelect(
        'SELECT COUNT(*) AS c FROM folders WHERE parent_id IS ? AND lower(name) = lower(?)',
        variables: [
          parentId == null
              ? const Variable<int>(null)
              : Variable.withInt(parentId),
          Variable.withString(name.trim()),
        ],
      )
      .getSingle();
  if (duplicate.read<int>('c') > 0) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('A folder with that name already exists here'),
        ),
      );
    }
    return;
  }
  await db.createFolder(name, parentId: parentId);
  _bumpVaultRevision(ref);
  if (context.mounted) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('Folder "$name" created')));
  }
}

Future<void> _addPassword(BuildContext context, WidgetRef ref) async {
  await showDialog<void>(
    context: context,
    builder: (dialogContext) => _PasswordEditorDialog(ref: ref),
  );
}

class _DocumentTile extends StatelessWidget {
  const _DocumentTile({required this.doc, required this.db, required this.ref});
  final DocumentRow doc;
  final AppDatabase db;
  final WidgetRef ref;

  Future<void> _open(BuildContext context) async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      final file = File(p.join(dir.path, doc.relativePath));
      if (!await file.exists()) {
        throw FileSystemException('The stored document is missing', file.path);
      }
      if (doc.mimeType == 'application/pdf') {
        if (context.mounted) {
          await Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) =>
                  _PdfViewerScreen(title: doc.name, path: file.path),
            ),
          );
        }
      } else {
        final result = await OpenFilex.open(file.path, type: doc.mimeType);
        if (result.type != ResultType.done && context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Could not open document: ${result.message}'),
            ),
          );
        }
      }
    } catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not open document: $error')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<String?>(
    future: doc.folderId == null
        ? Future<String?>.value(null)
        : db
              .customSelect(
                'SELECT name FROM folders WHERE id = ?',
                variables: [Variable.withInt(doc.folderId!)],
              )
              .getSingleOrNull()
              .then((row) => row?.read<String>('name')),
    builder: (context, folderSnapshot) => ListTile(
      onTap: () => _open(context),
      leading: CircleAvatar(
        child: Icon(
          doc.isScanned ? Icons.document_scanner : Icons.description_outlined,
        ),
      ),
      title: Text(doc.name, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        '${doc.mimeType.split('/').last.toUpperCase()} • ${(doc.sizeBytes / 1024).toStringAsFixed(1)} KB • ${_shortDate(doc.createdAt)}${folderSnapshot.data == null ? '' : ' • ${folderSnapshot.data}'}',
      ),
      trailing: PopupMenuButton<String>(
        onSelected: (value) async {
          if (value == 'open') {
            await _open(context);
          } else if (value == 'rename') {
            await _renameDocument(context, db, doc, ref);
          } else if (value == 'move') {
            await _moveDocument(context, db, doc, ref);
          } else if (value == 'delete') {
            final confirmed = await showDialog<bool>(
              context: context,
              builder: (_) => AlertDialog(
                title: const Text('Delete document?'),
                content: Text('Delete "${doc.name}" from this vault?'),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: const Text('Cancel'),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.pop(context, true),
                    child: const Text('Delete'),
                  ),
                ],
              ),
            );
            if (confirmed == true) {
              final dir = await getApplicationDocumentsDirectory();
              final file = File(p.join(dir.path, doc.relativePath));
              await db.deleteDocument(doc.id);
              _bumpVaultRevision(ref);
              try {
                if (await file.exists()) await file.delete();
              } catch (error) {
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        'Record deleted, but stored file could not be removed: $error',
                      ),
                    ),
                  );
                }
              }
            }
          } else if (value == 'share') {
            final dir = await getApplicationDocumentsDirectory();
            final file = File(p.join(dir.path, doc.relativePath));
            if (!await file.exists()) {
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Stored document is missing')),
                );
              }
              return;
            }
            await SharePlus.instance.share(
              ShareParams(files: [XFile(file.path)], text: doc.name),
            );
          }
        },
        itemBuilder: (_) => const [
          PopupMenuItem(value: 'open', child: Text('Open')),
          PopupMenuItem(value: 'rename', child: Text('Rename')),
          PopupMenuItem(value: 'move', child: Text('Move to folder')),
          PopupMenuItem(value: 'share', child: Text('Share/export')),
          PopupMenuItem(value: 'delete', child: Text('Delete')),
        ],
      ),
    ),
  );
}

String _shortDate(DateTime value) =>
    '${value.year}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';

class _PdfViewerScreen extends StatefulWidget {
  const _PdfViewerScreen({required this.title, required this.path});
  final String title;
  final String path;

  @override
  State<_PdfViewerScreen> createState() => _PdfViewerScreenState();
}

class _PdfViewerScreenState extends State<_PdfViewerScreen> {
  late final PdfControllerPinch _controller = PdfControllerPinch(
    document: PdfDocument.openFile(widget.path),
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(widget.title)),
    body: PdfViewPinch(controller: _controller),
  );
}

Future<void> _renameDocument(
  BuildContext context,
  AppDatabase db,
  DocumentRow document,
  WidgetRef ref,
) async {
  final controller = TextEditingController(text: document.name);
  final name = await showDialog<String>(
    context: context,
    builder: (_) => AlertDialog(
      title: const Text('Rename document'),
      content: TextField(
        controller: controller,
        decoration: const InputDecoration(labelText: 'Name'),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, controller.text.trim()),
          child: const Text('Save'),
        ),
      ],
    ),
  );
  if (name == null || name.isEmpty) return;
  await db.renameDocument(document.id, name);
  _bumpVaultRevision(ref);
}

Future<void> _moveDocument(
  BuildContext context,
  AppDatabase db,
  DocumentRow document,
  WidgetRef ref,
) async {
  final folders = await db.watchFolders().first;
  if (!context.mounted) return;
  final folderId = await showDialog<int?>(
    context: context,
    builder: (_) => SimpleDialog(
      title: const Text('Move document'),
      children: [
        SimpleDialogOption(
          onPressed: () => Navigator.pop(context, -1),
          child: const Text('No folder'),
        ),
        ...folders.map(
          (folder) => SimpleDialogOption(
            onPressed: () => Navigator.pop(context, folder.id),
            child: Text(folder.name),
          ),
        ),
      ],
    ),
  );
  if (folderId == null) return;
  await db.moveDocument(document.id, folderId == -1 ? null : folderId);
  _bumpVaultRevision(ref);
}

class DocumentsScreen extends ConsumerStatefulWidget {
  const DocumentsScreen({super.key});

  @override
  ConsumerState<DocumentsScreen> createState() => _DocumentsScreenState();
}

class _DocumentsScreenState extends ConsumerState<DocumentsScreen> {
  String _search = '';
  String _type = 'All';
  int? _folderId;

  @override
  Widget build(BuildContext context) {
    ref.watch(vaultRevisionProvider);
    final db = ref.watch(databaseProvider);
    return SafeArea(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 8, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Documents',
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                ),
                IconButton(
                  tooltip: 'Folders',
                  onPressed: () async {
                    final folderId = await Navigator.of(context).push<int>(
                      MaterialPageRoute<int>(
                        builder: (_) => const _FoldersScreen(),
                      ),
                    );
                    if (folderId != null && mounted) {
                      setState(() => _folderId = folderId);
                    }
                  },
                  icon: const Icon(Icons.folder_copy_outlined),
                ),
                IconButton(
                  tooltip: 'Create folder',
                  onPressed: () => _createFolder(context, ref),
                  icon: const Icon(Icons.create_new_folder_outlined),
                ),
                IconButton(
                  tooltip: 'Import documents',
                  onPressed: () =>
                      _importDocuments(context, ref, folderId: _folderId),
                  icon: const Icon(Icons.upload_file),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: TextField(
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                hintText: 'Search documents',
                border: OutlineInputBorder(),
              ),
              onChanged: (value) =>
                  setState(() => _search = value.toLowerCase()),
            ),
          ),
          SizedBox(
            height: 48,
            child: StreamBuilder<List<FolderRow>>(
              stream: db.watchFolders(),
              builder: (_, snapshot) {
                final folders = snapshot.data ?? const <FolderRow>[];
                return ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        label: const Text('All folders'),
                        selected: _folderId == null,
                        onSelected: (_) => setState(() => _folderId = null),
                      ),
                    ),
                    ...folders.map(
                      (folder) => Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ChoiceChip(
                          label: Text(folder.name),
                          selected: _folderId == folder.id,
                          onSelected: (_) =>
                              setState(() => _folderId = folder.id),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children:
                  [
                        'All',
                        'PDF',
                        'Image',
                        'Document',
                        'Spreadsheet',
                        'Presentation',
                        'Text',
                      ]
                      .map(
                        (type) => Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: ChoiceChip(
                            label: Text(type),
                            selected: _type == type,
                            onSelected: (_) => setState(() => _type = type),
                          ),
                        ),
                      )
                      .toList(),
            ),
          ),
          Expanded(
            child: StreamBuilder(
              stream: db.watchDocuments(),
              builder: (_, snapshot) {
                final all = snapshot.data ?? const [];
                final docs = all.where((d) {
                  if (_search.isNotEmpty &&
                      !d.name.toLowerCase().contains(_search)) {
                    return false;
                  }
                  if (_folderId != null && d.folderId != _folderId) {
                    return false;
                  }
                  if (_type == 'All') return true;
                  if (_type == 'PDF') return d.mimeType.contains('pdf');
                  if (_type == 'Image') return d.mimeType.startsWith('image/');
                  if (_type == 'Document') return d.mimeType.contains('word');
                  if (_type == 'Spreadsheet') {
                    return d.mimeType.contains('excel') ||
                        d.mimeType.contains('spreadsheet');
                  }
                  if (_type == 'Presentation') {
                    return d.mimeType.contains('presentation') ||
                        d.mimeType.contains('powerpoint');
                  }
                  if (_type == 'Text') return d.mimeType.startsWith('text/');
                  return true;
                }).toList();
                if (docs.isEmpty) {
                  return const Center(child: Text('No matching documents'));
                }
                return ListView.separated(
                  padding: const EdgeInsets.only(top: 8, bottom: 90),
                  itemCount: docs.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (_, i) =>
                      _DocumentTile(doc: docs[i], db: db, ref: ref),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _FoldersScreen extends ConsumerWidget {
  const _FoldersScreen();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(vaultRevisionProvider);
    final db = ref.watch(databaseProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Folders'),
        actions: [
          IconButton(
            tooltip: 'Create folder',
            onPressed: () => _createFolder(context, ref),
            icon: const Icon(Icons.create_new_folder_outlined),
          ),
        ],
      ),
      body: StreamBuilder<List<FolderRow>>(
        stream: db.watchFolders(),
        builder: (_, snapshot) {
          final folders = snapshot.data ?? const <FolderRow>[];
          if (folders.isEmpty) {
            return const Center(child: Text('No folders yet'));
          }
          return ListView.separated(
            itemCount: folders.length,
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (_, index) {
              final folder = folders[index];
              return FutureBuilder<List<dynamic>>(
                future: Future.wait([
                  db
                      .customSelect(
                        'SELECT COUNT(*) AS c FROM documents WHERE folder_id = ?',
                        variables: [Variable.withInt(folder.id)],
                      )
                      .getSingle(),
                  db
                      .customSelect(
                        'SELECT COUNT(*) AS c FROM folders WHERE parent_id = ?',
                        variables: [Variable.withInt(folder.id)],
                      )
                      .getSingle(),
                ]),
                builder: (_, countSnapshot) {
                  final documentCount = countSnapshot.data == null
                      ? 0
                      : countSnapshot.data![0].read<int>('c');
                  final childCount = countSnapshot.data == null
                      ? 0
                      : countSnapshot.data![1].read<int>('c');
                  return ListTile(
                    leading: const Icon(Icons.folder_outlined),
                    title: Text(folder.name),
                    subtitle: Text(
                      '$documentCount document(s) • $childCount subfolder(s)',
                    ),
                    onTap: () => Navigator.pop(context, folder.id),
                    trailing: PopupMenuButton<String>(
                      onSelected: (action) async {
                        if (action == 'rename') {
                          await _renameFolder(context, db, folder, ref);
                        } else if (action == 'delete') {
                          final confirmed = await showDialog<bool>(
                            context: context,
                            builder: (_) => AlertDialog(
                              title: const Text('Delete folder?'),
                              content: Text(
                                'Delete "${folder.name}"? Documents and subfolders will be moved to the root folder.',
                              ),
                              actions: [
                                TextButton(
                                  onPressed: () =>
                                      Navigator.pop(context, false),
                                  child: const Text('Cancel'),
                                ),
                                FilledButton(
                                  onPressed: () => Navigator.pop(context, true),
                                  child: const Text('Delete'),
                                ),
                              ],
                            ),
                          );
                          if (confirmed == true) {
                            await db.deleteFolder(folder.id);
                            _bumpVaultRevision(ref);
                          }
                        }
                      },
                      itemBuilder: (_) => const [
                        PopupMenuItem(value: 'rename', child: Text('Rename')),
                        PopupMenuItem(value: 'delete', child: Text('Delete')),
                      ],
                    ),
                  );
                },
              );
            },
          );
        },
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: () => _createFolder(context, ref),
        child: const Icon(Icons.create_new_folder),
      ),
    );
  }
}

Future<void> _renameFolder(
  BuildContext context,
  AppDatabase db,
  FolderRow folder,
  WidgetRef ref,
) async {
  final controller = TextEditingController(text: folder.name);
  final name = await showDialog<String>(
    context: context,
    builder: (_) => AlertDialog(
      title: const Text('Rename folder'),
      content: TextField(
        controller: controller,
        decoration: const InputDecoration(labelText: 'Folder name'),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, controller.text.trim()),
          child: const Text('Save'),
        ),
      ],
    ),
  );
  if (name == null || name.trim().isEmpty) return;
  final duplicate = await db
      .customSelect(
        'SELECT COUNT(*) AS c FROM folders WHERE parent_id IS ? AND lower(name) = lower(?) AND id != ?',
        variables: [
          folder.parentId == null
              ? const Variable<int>(null)
              : Variable.withInt(folder.parentId!),
          Variable.withString(name.trim()),
          Variable.withInt(folder.id),
        ],
      )
      .getSingle();
  if (duplicate.read<int>('c') > 0) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('A folder with that name already exists here'),
        ),
      );
    }
    return;
  }
  await db.renameFolder(folder.id, name);
  _bumpVaultRevision(ref);
}

class _PasswordDisplay {
  const _PasswordDisplay({
    required this.entry,
    required this.username,
    required this.email,
    required this.url,
  });

  final PasswordRow entry;
  final String username;
  final String email;
  final String url;
}

Future<List<_PasswordDisplay>> _loadPasswordDisplays(
  List<PasswordRow> entries,
  VaultSecurity security,
) async => Future.wait(
  entries.map(
    (entry) async => _PasswordDisplay(
      entry: entry,
      username: await security.decryptSensitive(entry.username),
      email: await security.decryptSensitive(entry.email),
      url: await security.decryptSensitive(entry.url),
    ),
  ),
);

class PasswordsScreen extends ConsumerStatefulWidget {
  const PasswordsScreen({super.key});

  @override
  ConsumerState<PasswordsScreen> createState() => _PasswordsScreenState();
}

class _PasswordsScreenState extends ConsumerState<PasswordsScreen> {
  String _search = '';

  @override
  Widget build(BuildContext context) {
    final db = ref.watch(databaseProvider);
    final security = ref.watch(vaultSecurityProvider);
    return SafeArea(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    decoration: const InputDecoration(
                      prefixIcon: Icon(Icons.search),
                      hintText: 'Search passwords',
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (value) =>
                        setState(() => _search = value.toLowerCase()),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.filled(
                  tooltip: 'Add password',
                  onPressed: () => _addPassword(context, ref),
                  icon: const Icon(Icons.add),
                ),
              ],
            ),
          ),
          Expanded(
            child: StreamBuilder(
              stream: db.watchPasswords(),
              builder: (_, snapshot) {
                final all = snapshot.data ?? const [];
                return FutureBuilder<List<_PasswordDisplay>>(
                  future: _loadPasswordDisplays(all, security),
                  builder: (context, displaysSnapshot) {
                    if (displaysSnapshot.hasError) {
                      return Center(
                        child: Text(
                          'Could not read password records: ${displaysSnapshot.error}',
                        ),
                      );
                    }
                    if (!displaysSnapshot.hasData) {
                      return const Center(child: CircularProgressIndicator());
                    }
                    final entries = displaysSnapshot.data!.where((display) {
                      final entry = display.entry;
                      return _search.isEmpty ||
                          entry.title.toLowerCase().contains(_search) ||
                          display.username.toLowerCase().contains(_search) ||
                          display.email.toLowerCase().contains(_search) ||
                          display.url.toLowerCase().contains(_search) ||
                          entry.category.toLowerCase().contains(_search);
                    }).toList();
                    if (entries.isEmpty) {
                      return const Center(child: Text('No saved passwords'));
                    }
                    return ListView.separated(
                      padding: const EdgeInsets.only(bottom: 90),
                      itemCount: entries.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (_, i) {
                        final display = entries[i];
                        final entry = display.entry;
                        return ListTile(
                          onTap: () =>
                              _showPasswordDetails(context, security, display),
                          leading: const CircleAvatar(child: Icon(Icons.key)),
                          title: Text(entry.title),
                          subtitle: Text(
                            display.username.isEmpty
                                ? display.email
                                : display.username,
                          ),
                          trailing: PopupMenuButton<String>(
                            onSelected: (value) async {
                              if (value == 'edit') {
                                await showDialog<void>(
                                  context: context,
                                  builder: (_) => _PasswordEditorDialog(
                                    ref: ref,
                                    entry: entry,
                                  ),
                                );
                              } else if (value == 'reveal') {
                                await _showPasswordDetails(
                                  context,
                                  security,
                                  display,
                                );
                              } else if (value == 'copy_username') {
                                await Clipboard.setData(
                                  ClipboardData(
                                    text: display.username.isEmpty
                                        ? display.email
                                        : display.username,
                                  ),
                                );
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(
                                      content: Text('Username copied'),
                                    ),
                                  );
                                }
                              } else if (value == 'copy_password') {
                                try {
                                  final password = await security.decryptText(
                                    entry.encryptedPassword,
                                  );
                                  await Clipboard.setData(
                                    ClipboardData(text: password),
                                  );
                                  if (context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      const SnackBar(
                                        content: Text('Password copied'),
                                      ),
                                    );
                                  }
                                } catch (error) {
                                  if (context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text(
                                          'Could not decrypt password: $error',
                                        ),
                                      ),
                                    );
                                  }
                                }
                              } else if (value == 'delete') {
                                final confirmed = await showDialog<bool>(
                                  context: context,
                                  builder: (_) => AlertDialog(
                                    title: const Text('Delete password?'),
                                    content: Text(
                                      'Delete "${entry.title}" from your vault?',
                                    ),
                                    actions: [
                                      TextButton(
                                        onPressed: () =>
                                            Navigator.pop(context, false),
                                        child: const Text('Cancel'),
                                      ),
                                      FilledButton(
                                        onPressed: () =>
                                            Navigator.pop(context, true),
                                        child: const Text('Delete'),
                                      ),
                                    ],
                                  ),
                                );
                                if (confirmed == true) {
                                  await db.deletePassword(entry.id);
                                  _bumpVaultRevision(ref);
                                }
                              }
                            },
                            itemBuilder: (_) => const [
                              PopupMenuItem(
                                value: 'reveal',
                                child: Text('View details'),
                              ),
                              PopupMenuItem(value: 'edit', child: Text('Edit')),
                              PopupMenuItem(
                                value: 'copy_username',
                                child: Text('Copy username'),
                              ),
                              PopupMenuItem(
                                value: 'copy_password',
                                child: Text('Copy password'),
                              ),
                              PopupMenuItem(
                                value: 'delete',
                                child: Text('Delete'),
                              ),
                            ],
                          ),
                        );
                      },
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

Future<void> _showPasswordDetails(
  BuildContext context,
  VaultSecurity security,
  _PasswordDisplay display,
) async {
  try {
    final entry = display.entry;
    final password = await security.decryptText(entry.encryptedPassword);
    final notes = await security.decryptText(entry.encryptedNotes);
    if (!context.mounted) return;
    var visible = false;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (_, setDialogState) {
          return AlertDialog(
            title: Text(entry.title),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Username: ${display.username.isEmpty ? display.email : display.username}',
                  ),
                  if (display.url.isNotEmpty) Text('Website: ${display.url}'),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: SelectableText(visible ? password : '••••••••'),
                      ),
                      IconButton(
                        onPressed: () =>
                            setDialogState(() => visible = !visible),
                        icon: Icon(
                          visible ? Icons.visibility_off : Icons.visibility,
                        ),
                      ),
                      IconButton(
                        onPressed: () async {
                          await Clipboard.setData(
                            ClipboardData(text: password),
                          );
                          if (dialogContext.mounted) {
                            ScaffoldMessenger.of(dialogContext).showSnackBar(
                              const SnackBar(content: Text('Password copied')),
                            );
                          }
                        },
                        icon: const Icon(Icons.copy),
                      ),
                    ],
                  ),
                  if (notes.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text('Notes: $notes'),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Close'),
              ),
            ],
          );
        },
      ),
    );
  } catch (error) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not decrypt password record: $error')),
      );
    }
  }
}

class _PasswordEditorDialog extends ConsumerStatefulWidget {
  const _PasswordEditorDialog({required this.ref, this.entry});
  final WidgetRef ref;
  final PasswordRow? entry;

  @override
  ConsumerState<_PasswordEditorDialog> createState() =>
      _PasswordEditorDialogState();
}

class _PasswordEditorDialogState extends ConsumerState<_PasswordEditorDialog> {
  final _title = TextEditingController();
  final _username = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _url = TextEditingController();
  final _notes = TextEditingController();
  String _category = 'General';
  bool _visible = false;
  bool _loading = false;
  bool _saving = false;
  bool _loadFailed = false;

  @override
  void initState() {
    super.initState();
    final entry = widget.entry;
    if (entry != null) _loadEntry(entry);
  }

  Future<void> _loadEntry(PasswordRow entry) async {
    setState(() => _loading = true);
    try {
      _title.text = entry.title;
      _username.text = await ref
          .read(vaultSecurityProvider)
          .decryptSensitive(entry.username);
      _email.text = await ref
          .read(vaultSecurityProvider)
          .decryptSensitive(entry.email);
      _password.text = await ref
          .read(vaultSecurityProvider)
          .decryptText(entry.encryptedPassword);
      _url.text = await ref
          .read(vaultSecurityProvider)
          .decryptSensitive(entry.url);
      _notes.text = await ref
          .read(vaultSecurityProvider)
          .decryptText(entry.encryptedNotes);
      _category = entry.category;
    } catch (error) {
      _loadFailed = true;
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not decrypt password record: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.entry == null ? 'Add password' : 'Edit password'),
    content: _loading
        ? const SizedBox(
            height: 100,
            child: Center(child: CircularProgressIndicator()),
          )
        : _editorContent(),
    actions: [
      TextButton(
        onPressed: _loading || _saving ? null : () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: _loading || _saving || _loadFailed ? null : _save,
        child: Text(
          _saving
              ? 'Saving...'
              : widget.entry == null
              ? 'Save'
              : 'Update',
        ),
      ),
    ],
  );

  Widget _editorContent() => SingleChildScrollView(
    child: SizedBox(
      width: 420,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _title,
            decoration: const InputDecoration(
              labelText: 'Website / application',
            ),
          ),
          TextField(
            controller: _username,
            decoration: const InputDecoration(labelText: 'Username'),
          ),
          TextField(
            controller: _email,
            decoration: const InputDecoration(labelText: 'Email'),
          ),
          TextField(
            controller: _password,
            obscureText: !_visible,
            decoration: InputDecoration(
              labelText: 'Password',
              suffixIcon: IconButton(
                onPressed: () => setState(() => _visible = !_visible),
                icon: Icon(_visible ? Icons.visibility_off : Icons.visibility),
              ),
            ),
          ),
          TextField(
            controller: _url,
            decoration: const InputDecoration(labelText: 'Website URL'),
          ),
          DropdownButtonFormField<String>(
            initialValue: _category,
            items: const [
              'General',
              'Social',
              'Financial',
              'Work',
              'Shopping',
            ].map((v) => DropdownMenuItem(value: v, child: Text(v))).toList(),
            onChanged: (value) =>
                setState(() => _category = value ?? 'General'),
            decoration: const InputDecoration(labelText: 'Category'),
          ),
          TextField(
            controller: _notes,
            maxLines: 3,
            decoration: const InputDecoration(labelText: 'Notes'),
          ),
        ],
      ),
    ),
  );

  Future<void> _save() async {
    if (_title.text.trim().isEmpty || _password.text.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Website/application and password are required'),
        ),
      );
      return;
    }
    setState(() => _saving = true);
    try {
      final security = widget.ref.read(vaultSecurityProvider);
      final encryptedPassword = await security.encryptText(_password.text);
      final encryptedNotes = await security.encryptText(_notes.text);
      final encryptedUsername = await security.encryptSensitive(
        _username.text.trim(),
      );
      final encryptedEmail = await security.encryptSensitive(
        _email.text.trim(),
      );
      final encryptedUrl = await security.encryptSensitive(_url.text.trim());
      final db = widget.ref.read(databaseProvider);
      final entry = widget.entry;
      if (entry == null) {
        await db.addPassword(
          title: _title.text.trim(),
          username: encryptedUsername,
          email: encryptedEmail,
          encryptedPassword: encryptedPassword,
          url: encryptedUrl,
          category: _category,
          encryptedNotes: encryptedNotes,
        );
      } else {
        await db.updatePassword(
          id: entry.id,
          title: _title.text.trim(),
          username: encryptedUsername,
          email: encryptedEmail,
          encryptedPassword: encryptedPassword,
          url: encryptedUrl,
          category: _category,
          encryptedNotes: encryptedNotes,
        );
      }
      _bumpVaultRevision(widget.ref);
      if (mounted) Navigator.pop(context);
    } catch (error) {
      if (mounted) {
        setState(() => _saving = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not save password record: $error')),
        );
      }
    }
  }

  @override
  void dispose() {
    _title.dispose();
    _username.dispose();
    _email.dispose();
    _password.dispose();
    _url.dispose();
    _notes.dispose();
    super.dispose();
  }
}
