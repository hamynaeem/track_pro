import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'dart:io';

import '../../core/providers.dart';
import '../../core/database/app_database.dart';
import '../scanner/scanner_screen.dart';
import '../settings/settings_screen.dart';

class MainShell extends ConsumerStatefulWidget {
  const MainShell({super.key});

  @override
  ConsumerState<MainShell> createState() => _MainShellState();
}

class _MainShellState extends ConsumerState<MainShell> {
  int _index = 0;

  @override
  void initState() {
    super.initState();
    ref.read(databaseProvider).ensureDefaults();
  }

  @override
  Widget build(BuildContext context) {
    final pages = [
      const DashboardScreen(),
      const DocumentsScreen(),
      const PasswordsScreen(),
      const ScannerScreen(),
      const SettingsScreen(),
    ];
    return Scaffold(
      body: IndexedStack(index: _index, children: pages),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: (index) => setState(() => _index = index),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.dashboard_outlined), selectedIcon: Icon(Icons.dashboard), label: 'Home'),
          NavigationDestination(icon: Icon(Icons.folder_outlined), selectedIcon: Icon(Icons.folder), label: 'Documents'),
          NavigationDestination(icon: Icon(Icons.lock_outline), selectedIcon: Icon(Icons.lock), label: 'Passwords'),
          NavigationDestination(icon: Icon(Icons.document_scanner_outlined), selectedIcon: Icon(Icons.document_scanner), label: 'Scanner'),
          NavigationDestination(icon: Icon(Icons.settings_outlined), selectedIcon: Icon(Icons.settings), label: 'Settings'),
        ],
      ),
    );
  }
}

class DashboardScreen extends ConsumerWidget {
  const DashboardScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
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
                  return CustomScrollView(
                    slivers: [
                      SliverPadding(
                        padding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
                        sliver: SliverToBoxAdapter(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text('PrivateVault', style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w700)),
                            const SizedBox(height: 4),
                            Text('Your private offline vault', style: Theme.of(context).textTheme.bodyMedium),
                          ]),
                        ),
                      ),
                      SliverPadding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        sliver: SliverGrid(
                          delegate: SliverChildListDelegate([
                            _StatCard(Icons.description_outlined, 'Documents', '${docs.length}', const Color(0xFF4C70A8)),
                            _StatCard(Icons.folder_outlined, 'Folders', '${folders.length}', const Color(0xFF5B8A72)),
                            _StatCard(Icons.lock_outline, 'Passwords', '${passwords.length}', const Color(0xFFA66B53)),
                            _StatCard(Icons.document_scanner_outlined, 'Scanned', '${docs.where((d) => d.isScanned).length}', const Color(0xFF765DA8)),
                          ]),
                          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 2, mainAxisSpacing: 10, crossAxisSpacing: 10, childAspectRatio: 1.55),
                        ),
                      ),
                      SliverPadding(
                        padding: const EdgeInsets.fromLTRB(16, 18, 16, 8),
                        sliver: SliverToBoxAdapter(child: Text('Quick actions', style: Theme.of(context).textTheme.titleMedium)),
                      ),
                      SliverPadding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        sliver: SliverGrid(
                          delegate: SliverChildListDelegate([
                            _quickAction(context, Icons.upload_file, 'Import', () => _importDocuments(context, ref)),
                            _quickAction(context, Icons.document_scanner, 'Scan', () {}),
                            _quickAction(context, Icons.create_new_folder_outlined, 'Folder', () => _createFolder(context, ref)),
                            _quickAction(context, Icons.add_card, 'Password', () => _addPassword(context, ref)),
                          ]),
                          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 4, crossAxisSpacing: 8),
                        ),
                      ),
                      SliverPadding(
                        padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
                        sliver: SliverToBoxAdapter(child: Text('Recent documents', style: Theme.of(context).textTheme.titleMedium)),
                      ),
                      if (docs.isEmpty)
                        const SliverFillRemaining(hasScrollBody: false, child: Center(child: Text('No documents yet')))
                      else
                        SliverList.builder(
                          itemCount: docs.length > 8 ? 8 : docs.length,
                          itemBuilder: (_, i) => _DocumentTile(doc: docs[i], db: db),
                        ),
                    ],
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
  const _StatCard(this.icon, this.label, this.value, this.color);
  final IconData icon;
  final String label;
  final String value;
  final Color color;
  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(14),
      child: Row(children: [
        CircleAvatar(backgroundColor: color.withValues(alpha: .12), foregroundColor: color, child: Icon(icon)),
        const SizedBox(width: 12),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
          Text(value, style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
          Text(label, overflow: TextOverflow.ellipsis),
        ])),
      ]),
    ),
  );
}

Widget _quickAction(BuildContext context, IconData icon, String label, VoidCallback onTap) => InkWell(
  onTap: onTap,
  borderRadius: BorderRadius.circular(16),
  child: Column(mainAxisSize: MainAxisSize.min, children: [
    CircleAvatar(radius: 24, child: Icon(icon)),
    const SizedBox(height: 6),
    Text(label, style: Theme.of(context).textTheme.labelSmall),
  ]),
);

Future<void> _importDocuments(BuildContext context, WidgetRef ref) async {
  final result = await FilePicker.pickFiles(
    type: FileType.custom,
    allowedExtensions: const ['pdf', 'jpg', 'jpeg', 'png', 'webp', 'doc', 'docx', 'xls', 'xlsx', 'ppt', 'pptx', 'txt'],
  );
  if (result.isEmpty) return;
  final dir = await getApplicationDocumentsDirectory();
  final vaultDir = Directory(p.join(dir.path, 'vault_files'));
  await vaultDir.create(recursive: true);
  final db = ref.read(databaseProvider);
  for (final file in result) {
    if (file.path == null) continue;
    final source = File(file.path!);
    final safeName = '${DateTime.now().microsecondsSinceEpoch}_${p.basename(file.path!)}';
    final destination = File(p.join(vaultDir.path, safeName));
    await source.copy(destination.path);
    await db.importDocument(
      name: p.basename(file.path!),
      relativePath: p.relative(destination.path, from: dir.path),
      mimeType: _mimeFor(p.extension(file.path!).replaceFirst('.', '').toLowerCase()),
      sizeBytes: await destination.length(),
    );
  }
  if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${result.length} document(s) imported')));
}

String _mimeFor(String ext) => switch (ext) {
  'pdf' => 'application/pdf',
  'jpg' || 'jpeg' => 'image/jpeg',
  'png' => 'image/png',
  'webp' => 'image/webp',
  'doc' => 'application/msword',
  'docx' => 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  'xls' => 'application/vnd.ms-excel',
  'xlsx' => 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  'ppt' => 'application/vnd.ms-powerpoint',
  'pptx' => 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
  'txt' => 'text/plain',
  _ => 'application/octet-stream',
};

Future<void> _createFolder(BuildContext context, WidgetRef ref) async {
  final controller = TextEditingController();
  final name = await showDialog<String>(context: context, builder: (_) => AlertDialog(
    title: const Text('Create folder'),
    content: TextField(controller: controller, decoration: const InputDecoration(hintText: 'Folder name')),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      FilledButton(onPressed: () => Navigator.pop(context, controller.text.trim()), child: const Text('Create')),
    ],
  ));
  if (name != null && name.isNotEmpty) {
    await ref.read(databaseProvider).createFolder(name);
  }
}

Future<void> _addPassword(BuildContext context, WidgetRef ref) async {
  await showDialog<void>(
    context: context,
    builder: (dialogContext) => _PasswordEditorDialog(ref: ref),
  );
}

class _DocumentTile extends StatelessWidget {
  const _DocumentTile({required this.doc, required this.db});
  final DocumentRow doc;
  final AppDatabase db;

  @override
  Widget build(BuildContext context) => ListTile(
    leading: CircleAvatar(child: Icon(doc.isScanned ? Icons.document_scanner : Icons.description_outlined)),
    title: Text(doc.name, maxLines: 1, overflow: TextOverflow.ellipsis),
    subtitle: Text('${(doc.sizeBytes / 1024).toStringAsFixed(1)} KB'),
    trailing: PopupMenuButton<String>(
      onSelected: (value) async {
        if (value == 'open') {
          final dir = await getApplicationDocumentsDirectory();
          await OpenFilex.open(p.join(dir.path, doc.relativePath));
        } else if (value == 'delete') {
          await db.deleteDocument(doc.id);
        } else if (value == 'share') {
          final dir = await getApplicationDocumentsDirectory();
          await SharePlus.instance.share(ShareParams(files: [XFile(p.join(dir.path, doc.relativePath))], text: doc.name));
        }
      },
      itemBuilder: (_) => const [
        PopupMenuItem(value: 'open', child: Text('Open')),
        PopupMenuItem(value: 'share', child: Text('Share/export')),
        PopupMenuItem(value: 'delete', child: Text('Delete')),
      ],
    ),
  );
}

class DocumentsScreen extends ConsumerStatefulWidget {
  const DocumentsScreen({super.key});

  @override
  ConsumerState<DocumentsScreen> createState() => _DocumentsScreenState();
}

class _DocumentsScreenState extends ConsumerState<DocumentsScreen> {
  String _search = '';
  String _type = 'All';

  @override
  Widget build(BuildContext context) {
    final db = ref.watch(databaseProvider);
    return SafeArea(
      child: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: TextField(
            decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Search documents', border: OutlineInputBorder()),
            onChanged: (value) => setState(() => _search = value.toLowerCase()),
          ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(children: ['All', 'PDF', 'Image', 'Document', 'Spreadsheet', 'Presentation', 'Text'].map((type) =>
            Padding(padding: const EdgeInsets.only(right: 8), child: ChoiceChip(label: Text(type), selected: _type == type, onSelected: (_) => setState(() => _type = type))),
          ).toList()),
        ),
        Expanded(
          child: StreamBuilder(
            stream: db.watchDocuments(),
            builder: (_, snapshot) {
              final all = snapshot.data ?? const [];
              final docs = all.where((d) {
                if (_search.isNotEmpty && !d.name.toLowerCase().contains(_search)) return false;
                if (_type == 'All') return true;
                if (_type == 'PDF') return d.mimeType.contains('pdf');
                if (_type == 'Image') return d.mimeType.startsWith('image/');
                if (_type == 'Document') return d.mimeType.contains('word');
                if (_type == 'Spreadsheet') return d.mimeType.contains('excel') || d.mimeType.contains('spreadsheet');
                if (_type == 'Presentation') return d.mimeType.contains('presentation') || d.mimeType.contains('powerpoint');
                if (_type == 'Text') return d.mimeType.startsWith('text/');
                return true;
              }).toList();
              if (docs.isEmpty) return const Center(child: Text('No matching documents'));
              return ListView.separated(
                padding: const EdgeInsets.only(top: 8, bottom: 90),
                itemCount: docs.length,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (_, i) => _DocumentTile(doc: docs[i], db: db),
              );
            },
          ),
        ),
      ]),
    );
  }
}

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
      child: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Row(children: [
            Expanded(child: TextField(
              decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Search passwords', border: OutlineInputBorder()),
              onChanged: (value) => setState(() => _search = value.toLowerCase()),
            )),
            const SizedBox(width: 8),
            IconButton.filled(onPressed: () => _addPassword(context, ref), icon: const Icon(Icons.add)),
          ]),
        ),
        Expanded(
          child: StreamBuilder(
            stream: db.watchPasswords(),
            builder: (_, snapshot) {
              final all = snapshot.data ?? const [];
              final entries = all.where((e) => _search.isEmpty ||
                e.title.toLowerCase().contains(_search) ||
                e.username.toLowerCase().contains(_search) ||
                e.category.toLowerCase().contains(_search)).toList();
              if (entries.isEmpty) return const Center(child: Text('No saved passwords'));
              return ListView.separated(
                padding: const EdgeInsets.only(bottom: 90),
                itemCount: entries.length,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (_, i) {
                  final entry = entries[i];
                  return ListTile(
                    leading: const CircleAvatar(child: Icon(Icons.key)),
                    title: Text(entry.title),
                    subtitle: Text(entry.username.isEmpty ? entry.email : entry.username),
                    trailing: PopupMenuButton<String>(
                      onSelected: (value) async {
                        if (value == 'password') {
                          final password = await security.decryptText(entry.encryptedPassword);
                          if (context.mounted) {
                            await showDialog<void>(context: context, builder: (_) => AlertDialog(
                              title: Text(entry.title),
                              content: SelectableText(password),
                              actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
                            ));
                          }
                        } else if (value == 'delete') {
                          await db.deletePassword(entry.id);
                        }
                      },
                      itemBuilder: (_) => const [
                        PopupMenuItem(value: 'password', child: Text('Reveal password')),
                        PopupMenuItem(value: 'delete', child: Text('Delete')),
                      ],
                    ),
                  );
                },
              );
            },
          ),
        ),
      ]),
    );
  }
}

class _PasswordEditorDialog extends ConsumerStatefulWidget {
  const _PasswordEditorDialog({required this.ref});
  final WidgetRef ref;

  @override
  ConsumerState<_PasswordEditorDialog> createState() => _PasswordEditorDialogState();
}

class _PasswordEditorDialogState extends ConsumerState<_PasswordEditorDialog> {
  final _title = TextEditingController();
  final _username = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _url = TextEditingController();
  final _notes = TextEditingController();
  String _category = 'General';

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Add password'),
    content: SingleChildScrollView(
      child: SizedBox(
        width: 420,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: _title, decoration: const InputDecoration(labelText: 'Website / application')),
          TextField(controller: _username, decoration: const InputDecoration(labelText: 'Username')),
          TextField(controller: _email, decoration: const InputDecoration(labelText: 'Email')),
          TextField(controller: _password, obscureText: true, decoration: const InputDecoration(labelText: 'Password')),
          TextField(controller: _url, decoration: const InputDecoration(labelText: 'Website URL')),
          DropdownButtonFormField<String>(
            initialValue: _category,
            items: const ['General', 'Social', 'Financial', 'Work', 'Shopping'].map((v) => DropdownMenuItem(value: v, child: Text(v))).toList(),
            onChanged: (value) => setState(() => _category = value ?? 'General'),
            decoration: const InputDecoration(labelText: 'Category'),
          ),
          TextField(controller: _notes, maxLines: 3, decoration: const InputDecoration(labelText: 'Notes')),
        ]),
      ),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      FilledButton(onPressed: _save, child: const Text('Save')),
    ],
  );

  Future<void> _save() async {
    if (_title.text.trim().isEmpty || _password.text.isEmpty) return;
    final security = widget.ref.read(vaultSecurityProvider);
    final encryptedPassword = await security.encryptText(_password.text);
    final encryptedNotes = await security.encryptText(_notes.text);
    await widget.ref.read(databaseProvider).addPassword(
      title: _title.text.trim(),
      username: _username.text.trim(),
      email: _email.text.trim(),
      encryptedPassword: encryptedPassword,
      url: _url.text.trim(),
      category: _category,
      encryptedNotes: encryptedNotes,
    );
    if (mounted) Navigator.pop(context);
  }
}
