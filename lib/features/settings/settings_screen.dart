import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/database/app_database.dart';
import '../../core/providers.dart';
import '../../core/services/native_bridge_service.dart';
import '../../core/utils/formatters.dart';
import '../../core/widgets/liquid_glass.dart';
import '../applock/applock_screen.dart';
import '../authentication/profile_screen.dart';
import '../backup/backup_screen.dart';
import '../passwords/passwords_vault_screen.dart';
import '../upload/upload_center_screen.dart';

final _storageBreakdownFutureProvider =
    FutureProvider.autoDispose<DeviceStorageBreakdown>((ref) async {
      ref.watch(currentUserProvider);
      ref.watch(vaultRevisionProvider);
      ref.watch(storageRefreshRevisionProvider);
      final db = ref.watch(databaseProvider);
      return ref.watch(nativeBridgeProvider).getStorageBreakdown(db);
    });

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  bool _blockScreenshots = false;
  bool _clearingCache = false;

  @override
  void initState() {
    super.initState();
    _loadPrivacyFlag();
  }

  Future<void> _loadPrivacyFlag() async {
    final val = await ref
        .read(databaseProvider)
        .getAppSetting('blockScreenshots');
    if (mounted) {
      setState(() => _blockScreenshots = val == 'true');
    }
  }

  Future<void> _toggleScreenshotBlock(bool enabled) async {
    setState(() => _blockScreenshots = enabled);
    await ref
        .read(databaseProvider)
        .saveAppSetting('blockScreenshots', '$enabled');
    try {
      await const MethodChannel(
        'com.privatevault/device_storage',
      ).invokeMethod<void>('setScreenshotProtection', {'enabled': enabled});
    } catch (_) {}
  }

  Future<void> _clearCache() async {
    setState(() => _clearingCache = true);
    try {
      await ref.read(thumbnailServiceProvider).clearCache();
      await ref.read(nativeBridgeProvider).clearNativeCache();
      ref.read(storageRefreshRevisionProvider.notifier).update((v) => v + 1);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Thumbnail and app cache cleared')),
        );
      }
    } finally {
      if (mounted) setState(() => _clearingCache = false);
    }
  }

  Future<void> _confirmClearRecent() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Clear Recent History?'),
        content: const Text(
          'This removes your recently opened history list only. None of your original documents or images will be deleted.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Clear Recent'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await ref.read(databaseProvider).clearRecentFiles();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Recent history cleared (documents preserved)'),
        ),
      );
    }
  }

  Future<void> _selectSyncFoldersDialog() async {
    const availableFolders = <String>[
      'Camera Photos',
      'Screenshots',
      'WhatsApp',
      'Downloads',
      'PDFs',
      'Telegram',
      'Instagram',
      'Documents',
    ];
    final selected = Set<String>.from(ref.read(autoSyncFoldersProvider));
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (_, setDialogState) => AlertDialog(
          scrollable: true,
          title: const Text('Select Phone Folders to Sync'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: availableFolders.map((folder) {
              return CheckboxListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(folder),
                value: selected.contains(folder),
                onChanged: (val) => setDialogState(() {
                  if (val == true) {
                    selected.add(folder);
                  } else {
                    selected.remove(folder);
                  }
                }),
              );
            }).toList(),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    if (saved == true) {
      ref.read(autoSyncFoldersProvider.notifier).state = selected;
      await ref
          .read(databaseProvider)
          .saveAppSetting('autoSyncFolders', jsonEncode(selected.toList()));
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(currentUserProvider);
    final theme = ref.watch(themeModeProvider);
    final timeout = ref.watch(autoLockMinutesProvider);
    final autoBackup = ref.watch(autoBackupEnabledProvider);
    final autoSync = ref.watch(autoSyncEnabledProvider);
    final syncFolders = ref.watch(autoSyncFoldersProvider);
    final appLockCfg = ref.watch(appLockConfigProvider);
    final storageAsync = ref.watch(_storageBreakdownFutureProvider);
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
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 110),
          children: [
            Text(
              'Settings',
              style: Theme.of(
                context,
              ).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 14),
            if (user != null) _buildAccountCard(context, user),
            _buildStorageCard(context, storageAsync),
            _SettingsGroup(
              title: 'Phone Photos & PDFs Sync',
              children: [
                SwitchListTile(
                  secondary: const Icon(Icons.sync_rounded),
                  title: const Text('Enable Phone Storage Sync'),
                  subtitle: const Text(
                    'Off by default. Turn on to sync photos & PDFs from selected phone folders.',
                  ),
                  value: autoSync,
                  onChanged: (enabled) async {
                    ref.read(autoSyncEnabledProvider.notifier).state = enabled;
                    await ref
                        .read(databaseProvider)
                        .saveAppSetting('autoSyncEnabled', '$enabled');
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.folder_copy_outlined),
                  title: const Text('Selected Phone Folders'),
                  subtitle: Text(
                    syncFolders.isEmpty
                        ? 'No folders selected'
                        : syncFolders.join(', '),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: _selectSyncFoldersDialog,
                ),
              ],
            ),
            _SettingsGroup(
              title: 'Backup Settings',
              children: [
                SwitchListTile(
                  secondary: const Icon(Icons.autorenew_rounded),
                  title: const Text('Automatic Backup'),
                  subtitle: const Text(
                    'Keep an up-to-date local backup automatically',
                  ),
                  value: autoBackup,
                  onChanged: (enabled) {
                    ref.read(autoBackupEnabledProvider.notifier).state =
                        enabled;
                    ref
                        .read(databaseProvider)
                        .saveAppSetting('autoBackupEnabled', '$enabled');
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.backup_outlined),
                  title: const Text('Backup & Restore Manager'),
                  subtitle: const Text(
                    'Manual backup, selective file backup & cloud export',
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const BackupScreen(),
                    ),
                  ),
                ),
                ListTile(
                  leading: const Icon(Icons.cloud_upload_outlined),
                  title: const Text('Upload Manager & History'),
                  subtitle: const Text(
                    'Local & cloud uploads, retry failed uploads, and server sync',
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const UploadCenterScreen(),
                    ),
                  ),
                ),
                ListTile(
                  leading: const Icon(Icons.key_rounded),
                  title: const Text('Password Vault & Google CSV'),
                  subtitle: const Text(
                    'Save phone app logins, import & export Google Passwords CSV',
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const PasswordsVaultScreen(),
                    ),
                  ),
                ),
              ],
            ),
            _SettingsGroup(
              title: 'AppLock Settings',
              children: [
                ListTile(
                  leading: const Icon(Icons.lock_person_outlined),
                  title: const Text('Configure AppLock & Protected Apps'),
                  subtitle: Text(
                    '${appLockCfg.lockedPackages.length} locked app(s) • Method: ${appLockCfg.lockMethod.toUpperCase()}',
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const AppLockScreen(showAppBar: true),
                    ),
                  ),
                ),
                ListTile(
                  leading: const Icon(Icons.timer_outlined),
                  title: const Text('Auto-lock Timeout'),
                  subtitle: Text(
                    timeout == 0
                        ? 'Locks immediately when leaving app or turning screen off'
                        : 'Locks after $timeout minute${timeout == 1 ? "" : "s"} in background',
                  ),
                  trailing: DropdownButton<int>(
                    value: const [0, 1, 5, 15, 30].contains(timeout)
                        ? timeout
                        : 0,
                    items: const [0, 1, 5, 15, 30]
                        .map(
                          (v) => DropdownMenuItem(
                            value: v,
                            child: Text(
                              v == 0
                                  ? 'Immediately'
                                  : (v == 1 ? '1 min' : '$v mins'),
                            ),
                          ),
                        )
                        .toList(),
                    onChanged: (val) async {
                      final m = val ?? 0;
                      ref.read(autoLockMinutesProvider.notifier).state = m;
                      await ref
                          .read(databaseProvider)
                          .saveAppSetting('autoLockMinutes', '$m');
                      if (m == 0 && !appLockCfg.relockImmediately) {
                        await persistAppLockConfig(
                          ref,
                          appLockCfg.copyWith(relockImmediately: true),
                        );
                      }
                    },
                  ),
                ),
              ],
            ),
            _SettingsGroup(
              title: 'Theme Settings',
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
                  child: SegmentedButton<ThemeModeSetting>(
                    segments: const [
                      ButtonSegment(
                        value: ThemeModeSetting.system,
                        icon: Icon(Icons.brightness_auto_rounded),
                        label: Text('System'),
                      ),
                      ButtonSegment(
                        value: ThemeModeSetting.light,
                        icon: Icon(Icons.light_mode_outlined),
                        label: Text('Light'),
                      ),
                      ButtonSegment(
                        value: ThemeModeSetting.dark,
                        icon: Icon(Icons.dark_mode_outlined),
                        label: Text('Dark'),
                      ),
                    ],
                    selected: {theme},
                    onSelectionChanged: (sel) {
                      final mode = sel.first;
                      ref.read(themeModeProvider.notifier).state = mode;
                      ref
                          .read(databaseProvider)
                          .saveAppSetting('theme', mode.name);
                    },
                  ),
                ),
              ],
            ),
            _SettingsGroup(
              title: 'Privacy Settings',
              children: [
                SwitchListTile(
                  secondary: const Icon(Icons.screenshot_monitor_rounded),
                  title: const Text('Block Screenshots in App'),
                  subtitle: const Text(
                    'Enable Android FLAG_SECURE window protection',
                  ),
                  value: _blockScreenshots,
                  onChanged: _toggleScreenshotBlock,
                ),
                ListTile(
                  leading: const Icon(Icons.folder_special_outlined),
                  title: const Text('Device Document Auto-Scan Access'),
                  subtitle: const Text(
                    'Grant All-Files access on Android 11+ to auto-discover PDFs & Office docs outside MediaStore',
                  ),
                  trailing: const Icon(Icons.open_in_new_rounded, size: 18),
                  onTap: () {
                    ref
                        .read(nativeBridgeProvider)
                        .openAllFilesAccessSettings();
                  },
                ),
              ],
            ),
            _SettingsGroup(
              title: 'About Application',
              children: [
                ListTile(
                  leading: const Icon(Icons.info_outline_rounded),
                  title: const Text('TrackPro Vault • Version 1.0.0'),
                  subtitle: const Text(
                    'Material 3 Document & Image Manager, AES-256-GCM Encrypted Backup & Android AppLock Suite.',
                  ),
                  onTap: () {
                    showAboutDialog(
                      context: context,
                      applicationName: 'TrackPro Vault',
                      applicationVersion: '1.0.0',
                      applicationIcon: ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: Image.asset(
                          'assets/icons/app_icon.png',
                          width: 48,
                          height: 48,
                          errorBuilder: (_, _, _) =>
                              const Icon(Icons.shield_rounded, size: 40),
                        ),
                      ),
                      children: const [
                        Text(
                          'All documents, thumbnails, credentials, and backups are stored securely on-device with PBKDF2 / Argon2id key derivation and AES-256-GCM authenticated encryption.',
                        ),
                      ],
                    );
                  },
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAccountCard(BuildContext context, UserRow user) {
    final initials = user.fullName.trim().isNotEmpty
        ? user.fullName
              .trim()
              .split(RegExp(r'\s+'))
              .take(2)
              .map((w) => w[0].toUpperCase())
              .join()
        : user.username[0].toUpperCase();
    return LiquidGlassCard(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(14),
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => const ProfileScreen()),
      ),
      child: Row(
        children: [
          CircleAvatar(
            radius: 26,
            backgroundColor: Color(user.avatarColor),
            child: Text(
              initials,
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  user.fullName,
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  '${user.email} • @${user.username}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
          const Icon(Icons.chevron_right_rounded),
        ],
      ),
    );
  }

  Widget _buildStorageCard(
    BuildContext context,
    AsyncValue<DeviceStorageBreakdown> storageAsync,
  ) {
    final scheme = Theme.of(context).colorScheme;
    return LiquidGlassCard(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.storage_rounded, color: scheme.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Storage Management',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Refresh storage usage',
                onPressed: () => ref
                    .read(storageRefreshRevisionProvider.notifier)
                    .update((v) => v + 1),
                icon: const Icon(Icons.refresh_rounded, size: 20),
              ),
            ],
          ),
          const SizedBox(height: 10),
          storageAsync.when(
            loading: () => const Padding(
              padding: EdgeInsets.symmetric(vertical: 20),
              child: Center(child: CircularProgressIndicator()),
            ),
            error: (e, _) => Text('Could not read storage metrics: $e'),
            data: (stats) {
              final deviceRatio = stats.deviceTotalBytes > 0
                  ? (stats.deviceUsedBytes / stats.deviceTotalBytes).clamp(
                      0.0,
                      1.0,
                    )
                  : 0.0;
              final appBase = stats.appTotalBytes > 0 ? stats.appTotalBytes : 1;

              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'Device Storage',
                        style: Theme.of(context).textTheme.labelLarge?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        stats.deviceTotalBytes > 0
                            ? '${formatBytes(stats.deviceUsedBytes)} / ${formatBytes(stats.deviceTotalBytes)}'
                            : 'App: ${formatBytes(stats.appTotalBytes)}',
                        style: Theme.of(context).textTheme.labelMedium,
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: LinearProgressIndicator(
                      value: deviceRatio,
                      minHeight: 10,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 16,
                    runSpacing: 4,
                    children: [
                      _metricLabel(
                        'Total',
                        formatBytes(stats.deviceTotalBytes),
                      ),
                      _metricLabel('Used', formatBytes(stats.deviceUsedBytes)),
                      _metricLabel(
                        'Available',
                        formatBytes(stats.deviceAvailableBytes),
                      ),
                    ],
                  ),
                  const Divider(height: 24),
                  Text(
                    'App Storage Breakdown (${formatBytes(stats.appTotalBytes)})',
                    style: Theme.of(context).textTheme.labelLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 10),
                  _storageBarRow(
                    label: 'Documents',
                    bytes: stats.documentsBytes,
                    ratio: (stats.documentsBytes / appBase).clamp(0.0, 1.0),
                    color: const Color(0xFF3D6CB9),
                  ),
                  _storageBarRow(
                    label: 'Images',
                    bytes: stats.imagesBytes,
                    ratio: (stats.imagesBytes / appBase).clamp(0.0, 1.0),
                    color: const Color(0xFF2B8A6E),
                  ),
                  _storageBarRow(
                    label: 'Backups',
                    bytes: stats.backupsBytes,
                    ratio: (stats.backupsBytes / appBase).clamp(0.0, 1.0),
                    color: const Color(0xFF7B5EA7),
                  ),
                  _storageBarRow(
                    label: 'Cache & Thumbnails',
                    bytes: stats.cacheBytes,
                    ratio: (stats.cacheBytes / appBase).clamp(0.0, 1.0),
                    color: const Color(0xFFD07A3A),
                  ),
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    children: [
                      FilledButton.tonalIcon(
                        onPressed: _clearingCache ? null : _clearCache,
                        icon: const Icon(
                          Icons.cleaning_services_outlined,
                          size: 18,
                        ),
                        label: Text(
                          _clearingCache ? 'Clearing...' : 'Clear Cache',
                        ),
                      ),
                      OutlinedButton.icon(
                        onPressed: _confirmClearRecent,
                        icon: const Icon(Icons.history_rounded, size: 18),
                        label: const Text('Clear Recent'),
                      ),
                    ],
                  ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _metricLabel(String title, String value) {
    return Text(
      '$title: $value',
      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
    );
  }

  Widget _storageBarRow({
    required String label,
    required int bytes,
    required double ratio,
    required Color color,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: color,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(label, style: const TextStyle(fontSize: 13)),
                ],
              ),
              Text(
                formatBytes(bytes),
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(
              value: bytes == 0 ? 0.0 : ratio.clamp(0.03, 1.0),
              minHeight: 6,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

class _SettingsGroup extends StatelessWidget {
  const _SettingsGroup({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return LiquidGlassCard(
      margin: const EdgeInsets.only(bottom: 14),
      padding: EdgeInsets.zero,
      borderRadius: 22,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
            child: Text(
              title,
              style: Theme.of(
                context,
              ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800),
            ),
          ),
          ...children,
        ],
      ),
    );
  }
}
