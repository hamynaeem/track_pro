import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/database/app_database.dart';
import '../../core/passwords/google_passwords_csv_service.dart';
import '../../core/providers.dart';
import '../../core/security/vault_security.dart';
import '../../core/services/native_bridge_service.dart';
import '../../core/services/native_file_import_service.dart';
import '../../core/utils/formatters.dart';
import '../../core/widgets/liquid_glass.dart';
import '../documents/documents_browser_view.dart';

class PasswordsVaultScreen extends ConsumerStatefulWidget {
  const PasswordsVaultScreen({super.key});

  @override
  ConsumerState<PasswordsVaultScreen> createState() =>
      _PasswordsVaultScreenState();
}

class _PasswordsVaultScreenState extends ConsumerState<PasswordsVaultScreen> {
  String _search = '';
  bool _busy = false;
  List<InstalledAppInfo> _installedApps = const [];
  Map<String, InstalledAppInfo> _appsByPackage = const {};
  Map<String, InstalledAppInfo> _appsByLowerName = const {};

  @override
  void initState() {
    super.initState();
    _loadInstalledPhoneApps();
  }

  Future<void> _loadInstalledPhoneApps() async {
    final apps = await ref.read(nativeBridgeProvider).getInstalledApps();
    if (!mounted) return;
    setState(() {
      _installedApps = apps;
      _appsByPackage = {
        for (final a in apps) a.packageName.toLowerCase(): a,
      };
      _appsByLowerName = {
        for (final a in apps) a.appName.trim().toLowerCase(): a,
      };
    });
  }

  Future<void> _ensureUnlocked() async {
    final security = ref.read(vaultSecurityProvider);
    if (!security.isUnlocked) {
      if (!await security.hasPin()) {
        await security.createPin('123456');
      } else {
        await security.unlockWithDeviceKey();
      }
    }
  }

  InstalledAppInfo? _matchInstalledApp(String title, String decryptedUrl) {
    final pkg = GooglePasswordsCsvService.extractAndroidPackage(decryptedUrl);
    if (pkg != null) {
      final byPkg = _appsByPackage[pkg.toLowerCase()];
      if (byPkg != null) return byPkg;
    }
    final byTitlePkg = _appsByPackage[title.trim().toLowerCase()];
    if (byTitlePkg != null) return byTitlePkg;
    return _appsByLowerName[title.trim().toLowerCase()];
  }

  Future<void> _openAddOrEditDialog({PasswordRow? entry}) async {
    await _ensureUnlocked();
    final security = ref.read(vaultSecurityProvider);
    final initialTitle = entry?.title ?? '';
    final initialUser = entry == null
        ? ''
        : await security.decryptSensitive(entry.username);
    final initialPass = entry == null
        ? ''
        : await security.decryptText(entry.encryptedPassword);
    final initialUrl = entry == null
        ? ''
        : await security.decryptSensitive(entry.url);
    final initialNote = (entry == null || entry.encryptedNotes.isEmpty)
        ? ''
        : await security.decryptText(entry.encryptedNotes);

    if (!mounted) return;
    final result = await showDialog<_EditedPasswordData>(
      context: context,
      builder: (_) => _PasswordEditorDialog(
        isEditing: entry != null,
        initialTitle: initialTitle,
        initialUsername: initialUser,
        initialPassword: initialPass,
        initialUrl: initialUrl,
        initialNote: initialNote,
        installedApps: _installedApps,
      ),
    );
    if (result == null) return;

    final db = ref.read(databaseProvider);
    final encUser = await security.encryptSensitive(result.username.trim());
    final encPass = await security.encryptText(result.password);
    final encUrl = await security.encryptSensitive(result.url.trim());
    final encNotes = await security.encryptText(result.note.trim());
    final isPhoneApp =
        GooglePasswordsCsvService.extractAndroidPackage(result.url) != null;

    if (entry == null) {
      await db.addPassword(
        title: result.title.trim(),
        username: encUser,
        email: '',
        encryptedPassword: encPass,
        url: encUrl,
        category: isPhoneApp ? 'Phone App' : 'General',
        encryptedNotes: encNotes,
      );
    } else {
      await db.updatePassword(
        id: entry.id,
        title: result.title.trim(),
        username: encUser,
        email: '',
        encryptedPassword: encPass,
        url: encUrl,
        category: isPhoneApp ? 'Phone App' : entry.category,
        encryptedNotes: encNotes,
      );
    }
    await triggerAutoBackupIfEnabled(ref);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            entry == null
                ? 'Saved password for "${result.title.trim()}"'
                : 'Updated "${result.title.trim()}"',
          ),
        ),
      );
    }
  }

  Future<void> _importGoogleCsv() async {
    if (_busy) return;
    await _ensureUnlocked();
    setState(() => _busy = true);
    File? tempCsvFile;
    ref.read(externalActivityCountProvider.notifier).update((v) => v + 1);
    try {
      final picked = await NativeFileImportService().pickCsvFile(
        userScope: ref.read(databaseProvider).userStorageScope,
      );
      if (picked == null) return;

      final docsDir = await getApplicationDocumentsDirectory();
      final csvFile = resolveVaultFile(docsDir, picked.relativePath);
      tempCsvFile = csvFile;
      if (!await csvFile.exists()) {
        throw const FileSystemException('Selected CSV file could not be read');
      }
      final bytes = await csvFile.readAsBytes();
      final csvContent = utf8.decode(bytes, allowMalformed: true);

      if (_installedApps.isEmpty) {
        await _loadInstalledPhoneApps();
      }
      final summary = await const GooglePasswordsCsvService()
          .importCsvIntoVault(
            csvContent: csvContent,
            db: ref.read(databaseProvider),
            security: ref.read(vaultSecurityProvider),
            installedApps: _installedApps,
          );
      await triggerAutoBackupIfEnabled(ref);
      if (mounted) {
        final extra = summary.skippedDuplicates > 0
            ? ' (${summary.skippedDuplicates} duplicate(s) skipped)'
            : '';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Imported ${summary.importedCount} password(s) from Google CSV$extra',
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Google CSV import failed: $e')),
        );
      }
    } finally {
      ref
          .read(externalActivityCountProvider.notifier)
          .update((v) => v > 0 ? v - 1 : 0);
      if (tempCsvFile != null) {
        try {
          if (await tempCsvFile.exists()) await tempCsvFile.delete();
        } catch (_) {}
      }
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _exportGoogleCsv(List<PasswordRow> currentItems) async {
    if (_busy) return;
    if (currentItems.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No saved passwords to export yet')),
      );
      return;
    }

    final mode = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('Export Google Passwords CSV'),
        content: Text(
          'Export ${currentItems.length} credential(s) in standard Google Password Manager CSV format (name, url, username, password, note).\n\n'
          'Note: CSV files contain readable passwords so Google Password Manager & Chrome can import them. Keep the exported file safe.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          OutlinedButton.icon(
            onPressed: () => Navigator.pop(ctx, 'share'),
            icon: const Icon(Icons.ios_share_rounded, size: 18),
            label: const Text('Share CSV'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(ctx, 'downloads'),
            icon: const Icon(Icons.download_rounded, size: 18),
            label: const Text('Save to Downloads'),
          ),
        ],
      ),
    );
    if (mode == null) return;

    await _ensureUnlocked();
    setState(() => _busy = true);
    File? tempOut;
    try {
      final csvText = await const GooglePasswordsCsvService()
          .exportVaultToGoogleCsv(
            db: ref.read(databaseProvider),
            security: ref.read(vaultSecurityProvider),
          );
      final tempDir = await getTemporaryDirectory();
      final stamp = DateTime.now()
          .toIso8601String()
          .split('T')
          .first
          .replaceAll('-', '');
      final fileName = 'google_passwords_$stamp.csv';
      tempOut = File(p.join(tempDir.path, fileName));
      await tempOut.writeAsBytes(utf8.encode(csvText), flush: true);

      if (mode == 'downloads') {
        final savedPath = await ref
            .read(nativeBridgeProvider)
            .saveFileToDeviceDownloads(
              sourcePath: tempOut.path,
              displayName: fileName,
              mimeType: 'text/csv',
            );
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                savedPath != null
                    ? 'Exported Google CSV to $savedPath'
                    : 'Saved Google Passwords CSV ($fileName)',
              ),
            ),
          );
        }
      } else {
        ref.read(externalActivityCountProvider.notifier).update((v) => v + 1);
        try {
          await SharePlus.instance.share(
            ShareParams(
              files: [XFile(tempOut.path, mimeType: 'text/csv')],
              subject: 'Google Passwords CSV Export',
            ),
          );
        } finally {
          ref
              .read(externalActivityCountProvider.notifier)
              .update((v) => v > 0 ? v - 1 : 0);
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Google CSV export failed: $e')),
        );
      }
    } finally {
      if (mode == 'downloads' && tempOut != null) {
        try {
          if (await tempOut.exists()) await tempOut.delete();
        } catch (_) {}
      }
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final db = ref.watch(databaseProvider);
    final security = ref.watch(vaultSecurityProvider);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Password Vault'),
        actions: [
          IconButton(
            tooltip: 'Import Google Passwords CSV',
            onPressed: _busy ? null : _importGoogleCsv,
            icon: const Icon(Icons.upload_file_rounded),
          ),
          StreamBuilder<List<PasswordRow>>(
            stream: db.watchPasswords(),
            builder: (_, snap) {
              final all = snap.data ?? const <PasswordRow>[];
              return IconButton(
                tooltip: 'Export Google Passwords CSV',
                onPressed: _busy ? null : () => _exportGoogleCsv(all),
                icon: const Icon(Icons.download_rounded),
              );
            },
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _busy ? null : () => _openAddOrEditDialog(),
        icon: const Icon(Icons.add_rounded),
        label: const Text('Add App / Password'),
      ),
      body: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: dark
                ? const [
                    Color(0xFF071326),
                    Color(0xFF0D1830),
                    Color(0xFF070D1D),
                  ]
                : const [
                    Color(0xFFF7FAFF),
                    Color(0xFFEAF1FF),
                    Color(0xFFF8F9FD),
                  ],
          ),
        ),
        child: SafeArea(
          child: StreamBuilder<List<PasswordRow>>(
            stream: db.watchPasswords(),
            builder: (context, snap) {
              final allItems = snap.data ?? const <PasswordRow>[];
              final items = allItems
                  .where(
                    (e) =>
                        _search.isEmpty ||
                        e.title.toLowerCase().contains(_search) ||
                        e.category.toLowerCase().contains(_search),
                  )
                  .toList();

              return Column(
                children: [
                  if (_busy) const LinearProgressIndicator(minHeight: 2),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
                    child: LiquidGlassSearchBar(
                      hintText: 'Search apps, websites, or credentials...',
                      onChanged: (v) =>
                          setState(() => _search = v.trim().toLowerCase()),
                    ),
                  ),
                  // Google Passwords CSV Import / Export Quick Bar
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            key: const ValueKey('import_google_csv_btn'),
                            onPressed: _busy ? null : _importGoogleCsv,
                            icon: const Icon(
                              Icons.file_upload_outlined,
                              size: 18,
                            ),
                            label: const Text('Import Google CSV'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: OutlinedButton.icon(
                            key: const ValueKey('export_google_csv_btn'),
                            onPressed: _busy
                                ? null
                                : () => _exportGoogleCsv(allItems),
                            icon: const Icon(
                              Icons.file_download_outlined,
                              size: 18,
                            ),
                            label: const Text('Export Google CSV'),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: items.isEmpty
                        ? ListView(
                            padding: const EdgeInsets.all(28),
                            children: [
                              const SizedBox(height: 36),
                              Icon(
                                Icons.key_rounded,
                                size: 60,
                                color: scheme.outline,
                              ),
                              const SizedBox(height: 14),
                              Text(
                                allItems.isEmpty
                                    ? 'No saved passwords yet'
                                    : 'No matching passwords',
                                textAlign: TextAlign.center,
                                style: Theme.of(context).textTheme.titleMedium
                                    ?.copyWith(fontWeight: FontWeight.w800),
                              ),
                              const SizedBox(height: 8),
                              const Text(
                                'Select any installed app from your phone to save its login, or import your Google Passwords CSV file in one tap.',
                                textAlign: TextAlign.center,
                              ),
                              const SizedBox(height: 20),
                              Wrap(
                                alignment: WrapAlignment.center,
                                spacing: 12,
                                runSpacing: 10,
                                children: [
                                  FilledButton.icon(
                                    onPressed: _busy
                                        ? null
                                        : () => _openAddOrEditDialog(),
                                    icon: const Icon(
                                      Icons.apps_rounded,
                                      size: 18,
                                    ),
                                    label: const Text('Add Phone App Login'),
                                  ),
                                  FilledButton.tonalIcon(
                                    onPressed: _busy ? null : _importGoogleCsv,
                                    icon: const Icon(
                                      Icons.file_upload_outlined,
                                      size: 18,
                                    ),
                                    label: const Text('Import Google CSV'),
                                  ),
                                ],
                              ),
                            ],
                          )
                        : ListView.separated(
                            padding: const EdgeInsets.fromLTRB(16, 4, 16, 96),
                            itemCount: items.length,
                            separatorBuilder: (_, _) =>
                                const SizedBox(height: 8),
                            itemBuilder: (_, i) {
                              final item = items[i];
                              return _PasswordEntryCard(
                                entry: item,
                                security: security,
                                matchApp: _matchInstalledApp,
                                onTap: () => _openAddOrEditDialog(entry: item),
                                onDelete: () => db.deletePassword(item.id),
                              );
                            },
                          ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class _PasswordEntryCard extends StatelessWidget {
  const _PasswordEntryCard({
    required this.entry,
    required this.security,
    required this.matchApp,
    required this.onTap,
    required this.onDelete,
  });

  final PasswordRow entry;
  final VaultSecurity security;
  final InstalledAppInfo? Function(String title, String url) matchApp;
  final VoidCallback onTap;
  final VoidCallback onDelete;

  Future<({String username, String url})> _decryptMeta() async {
    final user = await security.decryptSensitive(entry.username);
    final url = await security.decryptSensitive(entry.url);
    return (username: user, url: url);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return FutureBuilder<({String username, String url})>(
      future: _decryptMeta(),
      builder: (context, snap) {
        final username = snap.data?.username ?? '';
        final url = snap.data?.url ?? '';
        final app = matchApp(entry.title, url);
        final isAndroidApp =
            app != null ||
            GooglePasswordsCsvService.extractAndroidPackage(url) != null;

        return Card(
          elevation: 0,
          margin: EdgeInsets.zero,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: BorderSide(
              color: scheme.outlineVariant.withValues(alpha: 0.45),
            ),
          ),
          child: ListTile(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
            ),
            onTap: onTap,
            leading: app?.iconBytes != null
                ? ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: Image.memory(
                      app!.iconBytes!,
                      width: 42,
                      height: 42,
                      fit: BoxFit.cover,
                    ),
                  )
                : CircleAvatar(
                    backgroundColor: scheme.primaryContainer,
                    foregroundColor: scheme.primary,
                    child: Icon(
                      isAndroidApp
                          ? Icons.phone_android_rounded
                          : Icons.language_rounded,
                    ),
                  ),
            title: Text(
              entry.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
            subtitle: Text(
              username.isNotEmpty
                  ? username
                  : (url.isNotEmpty ? url : entry.category),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (username.isNotEmpty)
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: 'Copy username',
                    icon: const Icon(Icons.person_outline_rounded, size: 20),
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: username));
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('Username copied')),
                        );
                      }
                    },
                  ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: 'Copy password',
                  icon: const Icon(Icons.copy_rounded, size: 20),
                  onPressed: () async {
                    final plain = await security.decryptText(
                      entry.encryptedPassword,
                    );
                    await Clipboard.setData(ClipboardData(text: plain));
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('Password copied')),
                      );
                    }
                  },
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: 'Delete password',
                  icon: const Icon(Icons.delete_outline_rounded, size: 20),
                  onPressed: onDelete,
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _EditedPasswordData {
  const _EditedPasswordData({
    required this.title,
    required this.username,
    required this.password,
    required this.url,
    required this.note,
  });

  final String title;
  final String username;
  final String password;
  final String url;
  final String note;
}

class _PasswordEditorDialog extends StatefulWidget {
  const _PasswordEditorDialog({
    required this.isEditing,
    required this.initialTitle,
    required this.initialUsername,
    required this.initialPassword,
    required this.initialUrl,
    required this.initialNote,
    required this.installedApps,
  });

  final bool isEditing;
  final String initialTitle;
  final String initialUsername;
  final String initialPassword;
  final String initialUrl;
  final String initialNote;
  final List<InstalledAppInfo> installedApps;

  @override
  State<_PasswordEditorDialog> createState() => _PasswordEditorDialogState();
}

class _PasswordEditorDialogState extends State<_PasswordEditorDialog> {
  late final TextEditingController _titleCtrl = TextEditingController(
    text: widget.initialTitle,
  );
  late final TextEditingController _userCtrl = TextEditingController(
    text: widget.initialUsername,
  );
  late final TextEditingController _passCtrl = TextEditingController(
    text: widget.initialPassword,
  );
  late final TextEditingController _urlCtrl = TextEditingController(
    text: widget.initialUrl,
  );
  late final TextEditingController _noteCtrl = TextEditingController(
    text: widget.initialNote,
  );

  InstalledAppInfo? _selectedApp;
  bool _obscurePassword = true;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    final pkg = GooglePasswordsCsvService.extractAndroidPackage(
      widget.initialUrl,
    );
    if (pkg != null) {
      _selectedApp = widget.installedApps
          .where((a) => a.packageName.toLowerCase() == pkg.toLowerCase())
          .firstOrNull;
    }
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _userCtrl.dispose();
    _passCtrl.dispose();
    _urlCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  String _generateStrongPassword() {
    const chars =
        'abcdefghijkmnopqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789!@#\$%&*';
    final rng = Random.secure();
    return List.generate(16, (_) => chars[rng.nextInt(chars.length)]).join();
  }

  Future<void> _pickInstalledPhoneApp() async {
    final chosen = await showModalBottomSheet<InstalledAppInfo>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _PhoneAppPickerSheet(apps: widget.installedApps),
    );
    if (chosen == null || !mounted) return;
    setState(() {
      _selectedApp = chosen;
      _titleCtrl.text = chosen.appName;
      _urlCtrl.text = 'android://${chosen.packageName}';
      _errorText = null;
    });
  }

  void _submit() {
    final title = _titleCtrl.text.trim();
    final password = _passCtrl.text;
    if (title.isEmpty) {
      setState(() => _errorText = 'Enter a service or select a phone app');
      return;
    }
    if (password.isEmpty) {
      setState(() => _errorText = 'Enter a password');
      return;
    }
    Navigator.pop(
      context,
      _EditedPasswordData(
        title: title,
        username: _userCtrl.text.trim(),
        password: password,
        url: _urlCtrl.text.trim(),
        note: _noteCtrl.text.trim(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      scrollable: true,
      title: Text(widget.isEditing ? 'Edit Password' : 'Add Password'),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Select App from Personal Phone card/button
            Material(
              color: scheme.primaryContainer.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(16),
              child: InkWell(
                key: const ValueKey('select_phone_app_btn'),
                borderRadius: BorderRadius.circular(16),
                onTap: _pickInstalledPhoneApp,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  child: Row(
                    children: [
                      if (_selectedApp?.iconBytes != null)
                        ClipRRect(
                          borderRadius: BorderRadius.circular(10),
                          child: Image.memory(
                            _selectedApp!.iconBytes!,
                            width: 34,
                            height: 34,
                          ),
                        )
                      else
                        CircleAvatar(
                          radius: 17,
                          backgroundColor: scheme.primary,
                          foregroundColor: scheme.onPrimary,
                          child: const Icon(Icons.apps_rounded, size: 18),
                        ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _selectedApp == null
                                  ? 'Select App from Phone'
                                  : _selectedApp!.appName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 13.5,
                              ),
                            ),
                            Text(
                              _selectedApp == null
                                  ? 'Tap to pick WhatsApp, Instagram, Gmail & more'
                                  : _selectedApp!.packageName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.labelSmall,
                            ),
                          ],
                        ),
                      ),
                      const Icon(Icons.chevron_right_rounded),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _titleCtrl,
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration(
                labelText: 'App / Service Title',
                prefixIcon: Icon(Icons.apps_outlined),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _userCtrl,
              keyboardType: TextInputType.emailAddress,
              autocorrect: false,
              enableSuggestions: false,
              textCapitalization: TextCapitalization.none,
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration(
                labelText: 'Username / Email',
                prefixIcon: Icon(Icons.person_outline_rounded),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _passCtrl,
              obscureText: _obscurePassword,
              keyboardType: TextInputType.visiblePassword,
              autocorrect: false,
              enableSuggestions: false,
              textCapitalization: TextCapitalization.none,
              textInputAction: TextInputAction.next,
              decoration: InputDecoration(
                labelText: 'Password',
                prefixIcon: const Icon(Icons.lock_outline_rounded),
                suffixIcon: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: 'Generate strong password',
                      onPressed: () => setState(() {
                        _passCtrl.text = _generateStrongPassword();
                        _obscurePassword = false;
                      }),
                      icon: const Icon(Icons.auto_fix_high_rounded, size: 19),
                    ),
                    IconButton(
                      tooltip: _obscurePassword
                          ? 'Show password'
                          : 'Hide password',
                      onPressed: () =>
                          setState(() => _obscurePassword = !_obscurePassword),
                      icon: Icon(
                        _obscurePassword
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                        size: 20,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _urlCtrl,
              keyboardType: TextInputType.url,
              autocorrect: false,
              enableSuggestions: false,
              textCapitalization: TextCapitalization.none,
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration(
                labelText: 'Website URL or Android App ID',
                hintText: 'https://example.com or android://com.app',
                prefixIcon: Icon(Icons.link_rounded),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _noteCtrl,
              maxLines: 2,
              decoration: const InputDecoration(
                labelText: 'Notes (optional)',
                prefixIcon: Icon(Icons.notes_rounded),
              ),
            ),
            if (_errorText != null) ...[
              const SizedBox(height: 8),
              Text(
                _errorText!,
                style: TextStyle(
                  color: scheme.error,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _submit,
          child: const Text('Save'),
        ),
      ],
    );
  }
}

class _PhoneAppPickerSheet extends ConsumerStatefulWidget {
  const _PhoneAppPickerSheet({required this.apps});

  final List<InstalledAppInfo> apps;

  @override
  ConsumerState<_PhoneAppPickerSheet> createState() =>
      _PhoneAppPickerSheetState();
}

class _PhoneAppPickerSheetState extends ConsumerState<_PhoneAppPickerSheet> {
  late List<InstalledAppInfo> _apps = widget.apps;
  bool _loading = false;
  bool _showSystemApps = false;
  String _query = '';

  @override
  void initState() {
    super.initState();
    if (_apps.isEmpty) {
      _reloadApps();
    }
  }

  Future<void> _reloadApps() async {
    setState(() => _loading = true);
    try {
      final fetched = await ref.read(nativeBridgeProvider).getInstalledApps();
      if (mounted) setState(() => _apps = fetched);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final visible = _apps.where((app) {
      if (!_showSystemApps && app.isSystemApp) return false;
      if (_query.isNotEmpty &&
          !app.appName.toLowerCase().contains(_query) &&
          !app.packageName.toLowerCase().contains(_query)) {
        return false;
      }
      return true;
    }).toList();

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.78,
      maxChildSize: 0.94,
      minChildSize: 0.5,
      builder: (_, scrollCtrl) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Select App from Phone',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                FilterChip(
                  label: const Text('System apps'),
                  selected: _showSystemApps,
                  onSelected: (v) => setState(() => _showSystemApps = v),
                ),
              ],
            ),
            const SizedBox(height: 10),
            LiquidGlassSearchBar(
              hintText: 'Search installed apps on your phone...',
              onChanged: (v) =>
                  setState(() => _query = v.trim().toLowerCase()),
            ),
            const SizedBox(height: 10),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : visible.isEmpty
                  ? Center(
                      child: Text(
                        _apps.isEmpty
                            ? 'No installed phone apps reported on this platform.'
                            : 'No matching apps found. Try toggling "System apps".',
                        textAlign: TextAlign.center,
                      ),
                    )
                  : ListView.separated(
                      controller: scrollCtrl,
                      itemCount: visible.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (ctx, i) {
                        final app = visible[i];
                        return ListTile(
                          leading: app.iconBytes != null
                              ? ClipRRect(
                                  borderRadius: BorderRadius.circular(10),
                                  child: Image.memory(
                                    app.iconBytes!,
                                    width: 40,
                                    height: 40,
                                  ),
                                )
                              : CircleAvatar(
                                  child: Text(
                                    app.appName.isNotEmpty
                                        ? app.appName[0].toUpperCase()
                                        : '?',
                                  ),
                                ),
                          title: Text(
                            app.appName,
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                          subtitle: Text(
                            app.packageName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(ctx).textTheme.labelSmall,
                          ),
                          trailing: const Icon(Icons.add_circle_outline_rounded),
                          onTap: () => Navigator.pop(ctx, app),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
