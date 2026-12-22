import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:local_auth/local_auth.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../core/backup/backup_service.dart';
import '../../core/providers.dart';
import '../../core/services/native_file_import_service.dart';
import '../../core/widgets/liquid_glass.dart';

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = ref.watch(themeModeProvider);
    final timeout = ref.watch(autoLockMinutesProvider);
    final biometricEnabled = ref.watch(biometricUnlockProvider);
    final dark = Theme.of(context).brightness == Brightness.dark;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: dark
              ? const [Color(0xFF071326), Color(0xFF0D1830), Color(0xFF070D1D)]
              : const [Color(0xFFF7FAFF), Color(0xFFEAF1FF), Color(0xFFF8F9FD)],
        ),
      ),
      child: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 110),
          children: [
            Text(
              'Settings',
              style: Theme.of(
                context,
              ).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 16),
            _SettingsSection(
              title: 'Security',
              children: [
                ListTile(
                  leading: const Icon(Icons.pin),
                  title: const Text('Change PIN'),
                  onTap: () => _changePin(context, ref),
                ),
                ListTile(
                  leading: const Icon(Icons.fingerprint),
                  title: const Text('Biometric unlock'),
                  subtitle: Text(
                    biometricEnabled
                        ? 'Enabled on this device'
                        : 'Fingerprint or face where supported',
                  ),
                  trailing: Switch(
                    value: biometricEnabled,
                    onChanged: (enabled) =>
                        _toggleBiometric(context, ref, enabled),
                  ),
                ),
                ListTile(
                  leading: const Icon(Icons.timer_outlined),
                  title: const Text('Auto-lock timeout'),
                  trailing: DropdownButton<int>(
                    value: timeout,
                    items: const [1, 5, 15, 30]
                        .map(
                          (v) => DropdownMenuItem(
                            value: v,
                            child: Text(v == 1 ? '1 minute' : '$v minutes'),
                          ),
                        )
                        .toList(),
                    onChanged: (value) {
                      final minutes = value ?? 1;
                      ref.read(autoLockMinutesProvider.notifier).state =
                          minutes;
                      _saveSetting(ref, 'autoLockMinutes', '$minutes');
                    },
                  ),
                ),
              ],
            ),
            _SettingsSection(
              title: 'Appearance',
              children: [
                ListTile(
                  leading: const Icon(Icons.palette_outlined),
                  title: const Text('Theme'),
                  trailing: DropdownButton<ThemeModeSetting>(
                    value: theme,
                    items: const [
                      DropdownMenuItem(
                        value: ThemeModeSetting.system,
                        child: Text('System'),
                      ),
                      DropdownMenuItem(
                        value: ThemeModeSetting.light,
                        child: Text('Light'),
                      ),
                      DropdownMenuItem(
                        value: ThemeModeSetting.dark,
                        child: Text('Dark'),
                      ),
                    ],
                    onChanged: (value) {
                      final mode = value ?? ThemeModeSetting.system;
                      ref.read(themeModeProvider.notifier).state = mode;
                      _saveSetting(ref, 'theme', mode.name);
                    },
                  ),
                ),
              ],
            ),
            _SettingsSection(
              title: 'Backup & restore',
              children: [
                ListTile(
                  leading: const Icon(Icons.backup_outlined),
                  title: const Text('Create encrypted backup'),
                  subtitle: const Text('Save a complete .pvault archive'),
                  onTap: () => _createBackup(context, ref),
                ),
                ListTile(
                  leading: const Icon(Icons.restore),
                  title: const Text('Restore backup'),
                  subtitle: const Text(
                    'Existing data is replaced only after confirmation',
                  ),
                  onTap: () => _restoreBackup(context, ref),
                ),
              ],
            ),
            _SettingsSection(
              title: 'Privacy',
              children: const [
                ListTile(
                  leading: Icon(Icons.privacy_tip_outlined),
                  title: Text('About & privacy'),
                  subtitle: Text(
                    'PrivateVault works offline. No analytics, ads, accounts, or cloud sync.',
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _SettingsSection extends StatelessWidget {
  const _SettingsSection({required this.title, required this.children});
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => LiquidGlassCard(
    margin: const EdgeInsets.only(bottom: 14),
    padding: EdgeInsets.zero,
    borderRadius: 24,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
          child: Text(title, style: Theme.of(context).textTheme.titleMedium),
        ),
        ...children,
      ],
    ),
  );
}

Future<void> _toggleBiometric(
  BuildContext context,
  WidgetRef ref,
  bool enabled,
) async {
  final auth = LocalAuthentication();
  final supported =
      await auth.canCheckBiometrics && await auth.isDeviceSupported();
  if (enabled && supported) {
    final authenticated = await auth.authenticate(
      localizedReason: 'Enable biometric unlock for PrivateVault',
      biometricOnly: true,
    );
    if (!authenticated) return;
  }
  if (enabled && !supported) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('No supported biometric is available on this device'),
        ),
      );
    }
    return;
  }
  ref.read(biometricUnlockProvider.notifier).state = enabled;
  await _saveSetting(ref, 'biometricUnlock', '$enabled');
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(
        enabled ? 'Biometric unlock enabled' : 'Biometric unlock disabled',
      ),
    ),
  );
}

Future<void> _saveSetting(WidgetRef ref, String key, String value) =>
    ref.read(databaseProvider).saveAppSetting(key, value);

Future<void> _changePin(BuildContext context, WidgetRef ref) async {
  final oldPin = TextEditingController();
  final newPin = TextEditingController();
  final confirm = TextEditingController();
  final result = await showDialog<bool>(
    context: context,
    builder: (_) => AlertDialog(
      title: const Text('Change PIN'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: oldPin,
            obscureText: true,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'Current PIN'),
          ),
          TextField(
            controller: newPin,
            obscureText: true,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'New PIN'),
          ),
          TextField(
            controller: confirm,
            obscureText: true,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'Confirm new PIN'),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Change'),
        ),
      ],
    ),
  );
  if (result != true) return;
  if (newPin.text.length < 6 ||
      !RegExp(r'^\d+$').hasMatch(newPin.text) ||
      newPin.text != confirm.text) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'New PIN must contain at least 6 digits and match confirmation',
          ),
        ),
      );
    }
    return;
  }
  final ok = await ref
      .read(vaultSecurityProvider)
      .changePin(oldPin.text, newPin.text);
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(ok ? 'PIN changed' : 'Current PIN was incorrect')),
    );
  }
}

Future<String?> _askPassword(
  BuildContext context, {
  required String title,
  bool confirmPassword = true,
}) => showDialog<String>(
  context: context,
  builder: (_) =>
      _BackupPasswordDialog(title: title, confirmPassword: confirmPassword),
);

class _BackupPasswordDialog extends StatefulWidget {
  const _BackupPasswordDialog({
    required this.title,
    required this.confirmPassword,
  });

  final String title;
  final bool confirmPassword;

  @override
  State<_BackupPasswordDialog> createState() => _BackupPasswordDialogState();
}

class _BackupPasswordDialogState extends State<_BackupPasswordDialog> {
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  bool _showError = false;

  @override
  void dispose() {
    _password.dispose();
    _confirm.dispose();
    super.dispose();
  }

  void _continue() {
    final valid =
        _password.text.length >= 12 &&
        (!widget.confirmPassword || _password.text == _confirm.text);
    if (!valid) {
      setState(() => _showError = true);
      return;
    }
    Navigator.pop(context, _password.text);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text(widget.title),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          controller: _password,
          obscureText: true,
          decoration: const InputDecoration(labelText: 'Backup password'),
        ),
        if (widget.confirmPassword)
          TextField(
            controller: _confirm,
            obscureText: true,
            decoration: const InputDecoration(labelText: 'Confirm password'),
          ),
        if (_showError)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text(
              'Use at least 12 characters and make sure the values match.',
            ),
          ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(onPressed: _continue, child: const Text('Continue')),
    ],
  );
}

Future<void> _createBackup(BuildContext context, WidgetRef ref) async {
  final password = await _askPassword(
    context,
    title: 'Create encrypted backup',
  );
  if (password == null) return;
  if (!context.mounted) return;
  var progressOpen = false;
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => const AlertDialog(
      content: Row(
        children: [
          CircularProgressIndicator(),
          SizedBox(width: 16),
          Text('Encrypting backup...'),
        ],
      ),
    ),
  );
  progressOpen = true;
  try {
    final service = BackupService(
      ref.read(databaseProvider),
      ref.read(vaultSecurityProvider),
    );
    final bytes = await service.createArchive(password);
    await service.previewArchive(bytes, password);
    final saveUri = await FilePicker.saveFile(
      dialogTitle: 'Save PrivateVault backup',
      fileName: 'private_vault_${DateTime.now().millisecondsSinceEpoch}.pvault',
      bytes: bytes,
    );
    if (!context.mounted) return;
    Navigator.of(context, rootNavigator: true).pop();
    progressOpen = false;
    if (saveUri != null && context.mounted) {
      await showDialog<void>(
        context: context,
        builder: (_) => AlertDialog(
          title: const Text('Backup complete'),
          content: Text(
            'Encrypted archive verified and exported.\nSize: ${(bytes.length / 1024).toStringAsFixed(1)} KB',
          ),
        ),
      );
    } else if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Backup export cancelled; no file was saved'),
        ),
      );
    }
  } catch (error) {
    if (progressOpen && context.mounted) {
      Navigator.of(context, rootNavigator: true).pop();
    }
    if (context.mounted) {
      final message = error.toString().contains('No Activity found')
          ? 'No file manager app is available on this device'
          : 'Backup failed: $error';
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }
}

Future<void> _restoreBackup(BuildContext context, WidgetRef ref) async {
  NativeImportedFile? picked;
  try {
    picked = await NativeFileImportService().pickBackupFile();
  } catch (error) {
    if (context.mounted) {
      final message = error.toString().contains('No Activity found')
          ? 'No file manager app is available on this device'
          : 'Could not open backup picker: $error';
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
    return;
  }
  if (picked == null) return;
  if (!picked.originalName.toLowerCase().endsWith('.pvault')) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please select a .pvault backup file')),
      );
    }
    return;
  }
  if (!context.mounted) return;
  final password = await _askPassword(
    context,
    title: 'Restore encrypted backup',
    confirmPassword: false,
  );
  if (password == null) return;
  if (!context.mounted) return;
  late final Uint8List bytes;
  try {
    final directory = await getApplicationDocumentsDirectory();
    bytes = await File(
      p.join(directory.path, picked.relativePath),
    ).readAsBytes();
  } catch (error) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not read the selected backup: $error')),
      );
    }
    return;
  }
  if (!context.mounted) return;
  final service = BackupService(
    ref.read(databaseProvider),
    ref.read(vaultSecurityProvider),
  );
  var progressOpen = false;
  try {
    if (!context.mounted) return;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const AlertDialog(
        content: Row(
          children: [
            CircularProgressIndicator(),
            SizedBox(width: 16),
            Text('Verifying backup...'),
          ],
        ),
      ),
    );
    progressOpen = true;
    final preview = await service.previewArchive(bytes, password);
    if (context.mounted) {
      Navigator.of(context, rootNavigator: true).pop();
      progressOpen = false;
    }
    if (!context.mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Restore this backup?'),
        content: Text(
          '${preview.documents} documents\n${preview.folders} folders\n${preview.passwords} password entries\n\nExisting app data will be replaced.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Restore'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    if (!context.mounted) return;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const AlertDialog(
        content: Row(
          children: [
            CircularProgressIndicator(),
            SizedBox(width: 16),
            Text('Restoring files...'),
          ],
        ),
      ),
    );
    progressOpen = true;
    await service.restoreArchive(bytes, password);
    ref.read(vaultRevisionProvider.notifier).update((value) => value + 1);
    if (context.mounted) {
      Navigator.of(context, rootNavigator: true).pop();
      progressOpen = false;
      await _reloadSettings(ref);
    }
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Restore completed successfully')),
      );
    }
  } catch (error) {
    if (progressOpen && context.mounted) {
      Navigator.of(context, rootNavigator: true).pop();
    }
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Restore failed: $error')));
    }
  }
}

Future<void> _reloadSettings(WidgetRef ref) async {
  ref.read(themeModeProvider.notifier).state = ThemeModeSetting.system;
  ref.read(autoLockMinutesProvider.notifier).state = 1;
  ref.read(biometricUnlockProvider.notifier).state = false;
  final rows = await ref
      .read(databaseProvider)
      .customSelect('SELECT key, value FROM app_settings')
      .get();
  for (final row in rows) {
    final key = row.read<String>('key');
    final value = row.read<String>('value');
    if (key == 'theme') {
      ref.read(themeModeProvider.notifier).state = ThemeModeSetting.values
          .firstWhere(
            (setting) => setting.name == value,
            orElse: () => ThemeModeSetting.system,
          );
    } else if (key == 'autoLockMinutes') {
      final minutes = int.tryParse(value);
      if (minutes != null && minutes > 0) {
        ref.read(autoLockMinutesProvider.notifier).state = minutes;
      }
    } else if (key == 'biometricUnlock') {
      ref.read(biometricUnlockProvider.notifier).state = value == 'true';
    }
  }
}
