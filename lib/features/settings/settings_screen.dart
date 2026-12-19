import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:local_auth/local_auth.dart';

import '../../core/backup/backup_service.dart';
import '../../core/providers.dart';

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = ref.watch(themeModeProvider);
    final timeout = ref.watch(autoLockMinutesProvider);
    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text('Settings', style: Theme.of(context).textTheme.headlineSmall),
          const SizedBox(height: 16),
          _SettingsSection(title: 'Security', children: [
            ListTile(leading: const Icon(Icons.pin), title: const Text('Change PIN'), onTap: () => _changePin(context, ref)),
            ListTile(leading: const Icon(Icons.fingerprint), title: const Text('Biometric unlock'), subtitle: const Text('Fingerprint or face where supported'), onTap: () => _checkBiometric(context)),
            ListTile(
              leading: const Icon(Icons.timer_outlined),
              title: const Text('Auto-lock timeout'),
              trailing: DropdownButton<int>(
                value: timeout,
                items: const [1, 5, 15, 30].map((v) => DropdownMenuItem(value: v, child: Text(v == 1 ? '1 minute' : '$v minutes'))).toList(),
                onChanged: (value) => ref.read(autoLockMinutesProvider.notifier).state = value ?? 1,
              ),
            ),
          ]),
          _SettingsSection(title: 'Appearance', children: [
            ListTile(
              leading: const Icon(Icons.palette_outlined),
              title: const Text('Theme'),
              trailing: DropdownButton<ThemeModeSetting>(
                value: theme,
                items: const [
                  DropdownMenuItem(value: ThemeModeSetting.system, child: Text('System')),
                  DropdownMenuItem(value: ThemeModeSetting.light, child: Text('Light')),
                  DropdownMenuItem(value: ThemeModeSetting.dark, child: Text('Dark')),
                ],
                onChanged: (value) => ref.read(themeModeProvider.notifier).state = value ?? ThemeModeSetting.system,
              ),
            ),
          ]),
          _SettingsSection(title: 'Backup & restore', children: [
            ListTile(leading: const Icon(Icons.backup_outlined), title: const Text('Create encrypted backup'), subtitle: const Text('Save a complete .pvault archive'), onTap: () => _createBackup(context, ref)),
            ListTile(leading: const Icon(Icons.restore), title: const Text('Restore backup'), subtitle: const Text('Existing data is replaced only after confirmation'), onTap: () => _restoreBackup(context, ref)),
          ]),
          _SettingsSection(title: 'Privacy', children: const [
            ListTile(leading: Icon(Icons.privacy_tip_outlined), title: Text('About & privacy'), subtitle: Text('PrivateVault works offline. No analytics, ads, accounts, or cloud sync.')),
          ]),
        ],
      ),
    );
  }
}

class _SettingsSection extends StatelessWidget {
  const _SettingsSection({required this.title, required this.children});
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Card(
    margin: const EdgeInsets.only(bottom: 14),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(padding: const EdgeInsets.fromLTRB(16, 14, 16, 4), child: Text(title, style: Theme.of(context).textTheme.titleMedium)),
      ...children,
    ]),
  );
}

Future<void> _checkBiometric(BuildContext context) async {
  final auth = LocalAuthentication();
  final supported = await auth.canCheckBiometrics && await auth.isDeviceSupported();
  if (!context.mounted) return;
  await showDialog<void>(context: context, builder: (_) => AlertDialog(
    title: const Text('Biometric unlock'),
    content: Text(supported ? 'Fingerprint or face authentication is available on this device.' : 'No supported biometric is available on this device.'),
  ));
}

Future<void> _changePin(BuildContext context, WidgetRef ref) async {
  final oldPin = TextEditingController();
  final newPin = TextEditingController();
  final confirm = TextEditingController();
  final result = await showDialog<bool>(context: context, builder: (_) => AlertDialog(
    title: const Text('Change PIN'),
    content: Column(mainAxisSize: MainAxisSize.min, children: [
      TextField(controller: oldPin, obscureText: true, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Current PIN')),
      TextField(controller: newPin, obscureText: true, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'New PIN')),
      TextField(controller: confirm, obscureText: true, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Confirm new PIN')),
    ]),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
      FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Change')),
    ],
  ));
  if (result != true) return;
  if (newPin.text.length < 6 || newPin.text != confirm.text) {
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('New PIN must contain 6 digits and match confirmation')));
    return;
  }
  final ok = await ref.read(vaultSecurityProvider).changePin(oldPin.text, newPin.text);
  if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(ok ? 'PIN changed' : 'Current PIN was incorrect')));
}

Future<String?> _askPassword(BuildContext context, {required String title}) async {
  final password = TextEditingController();
  final confirm = TextEditingController();
  return showDialog<String>(context: context, builder: (_) => AlertDialog(
    title: Text(title),
    content: Column(mainAxisSize: MainAxisSize.min, children: [
      TextField(controller: password, obscureText: true, decoration: const InputDecoration(labelText: 'Backup password')),
      TextField(controller: confirm, obscureText: true, decoration: const InputDecoration(labelText: 'Confirm password')),
    ]),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      FilledButton(onPressed: () {
        if (password.text.length >= 12 && password.text == confirm.text) Navigator.pop(context, password.text);
      }, child: const Text('Continue')),
    ],
  ));
}

Future<void> _createBackup(BuildContext context, WidgetRef ref) async {
  final password = await _askPassword(context, title: 'Create encrypted backup');
  if (password == null) return;
  if (!context.mounted) return;
  showDialog<void>(context: context, barrierDismissible: false, builder: (_) => const AlertDialog(content: Row(children: [CircularProgressIndicator(), SizedBox(width: 16), Text('Encrypting backup...')])));
  try {
    final service = BackupService(ref.read(databaseProvider), ref.read(vaultSecurityProvider));
    final bytes = await service.createArchive(password);
    final saveUri = await FilePicker.saveFile(
      dialogTitle: 'Save PrivateVault backup',
      fileName: 'private_vault_${DateTime.now().millisecondsSinceEpoch}.pvault',
      bytes: bytes,
    );
    if (!context.mounted) return;
    if (context.mounted) Navigator.pop(context);
    if (saveUri != null && context.mounted) {
      await showDialog<void>(context: context, builder: (_) => AlertDialog(
        title: const Text('Backup complete'),
        content: Text('Encrypted archive size: ${(bytes.length / 1024).toStringAsFixed(1)} KB'),
      ));
    }
  } catch (error) {
    if (context.mounted) Navigator.pop(context);
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Backup failed: $error')));
  }
}

Future<void> _restoreBackup(BuildContext context, WidgetRef ref) async {
  final picked = await FilePicker.pickFile(type: FileType.custom, allowedExtensions: const ['pvault']);
  if (picked == null || picked.path == null) return;
  final password = await _askPassword(context, title: 'Restore encrypted backup');
  if (password == null) return;
  if (!context.mounted) return;
  final bytes = await File(picked.path!).readAsBytes();
  final service = BackupService(ref.read(databaseProvider), ref.read(vaultSecurityProvider));
  try {
    if (!context.mounted) return;
    showDialog<void>(context: context, barrierDismissible: false, builder: (_) => const AlertDialog(content: Row(children: [CircularProgressIndicator(), SizedBox(width: 16), Text('Verifying backup...')])));
    final preview = await service.previewArchive(bytes, password);
    if (context.mounted) Navigator.pop(context);
    final confirmed = await showDialog<bool>(context: context, builder: (_) => AlertDialog(
      title: const Text('Restore this backup?'),
      content: Text('${preview.documents} documents\n${preview.folders} folders\n${preview.passwords} password entries\n\nExisting app data will be replaced.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Restore')),
      ],
    ));
    if (confirmed != true) return;
    if (!context.mounted) return;
    showDialog<void>(context: context, barrierDismissible: false, builder: (_) => const AlertDialog(content: Row(children: [CircularProgressIndicator(), SizedBox(width: 16), Text('Restoring files...')])));
    await service.restoreArchive(bytes, password);
    if (context.mounted) Navigator.pop(context);
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Restore completed successfully')));
  } catch (error) {
    if (context.mounted) Navigator.of(context, rootNavigator: true).popUntil((route) => route.isFirst);
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Restore failed: $error')));
  }
}
