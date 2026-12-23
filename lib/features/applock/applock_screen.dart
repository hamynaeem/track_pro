import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:local_auth/local_auth.dart';

import '../../core/providers.dart';
import '../../core/services/native_bridge_service.dart';
import '../../core/widgets/liquid_glass.dart';
import '../../core/widgets/pattern_lock_widget.dart';

class AppLockScreen extends ConsumerStatefulWidget {
  const AppLockScreen({super.key, this.showAppBar = false});

  final bool showAppBar;

  @override
  ConsumerState<AppLockScreen> createState() => _AppLockScreenState();
}

class _AppLockScreenState extends ConsumerState<AppLockScreen>
    with WidgetsBindingObserver {
  AppLockPermissionsStatus _permissions = const AppLockPermissionsStatus(
    usageAccessGranted: false,
    overlayGranted: false,
    notificationsGranted: true,
    serviceRunning: false,
  );
  List<InstalledAppInfo> _apps = const [];
  bool _loadingApps = true;
  String _search = '';
  bool _showLockedOnly = false;
  bool _hideSystemApps = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refreshAll();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refreshPermissionsAndSync();
    }
  }

  Future<void> _refreshPermissionsAndSync() async {
    final bridge = ref.read(nativeBridgeProvider);
    final perms = await bridge.getAppLockPermissions();
    if (!mounted) return;
    setState(() => _permissions = perms);
    final cfg = ref.read(appLockConfigProvider);
    if (cfg.enabled && perms.canLockExternalApps && cfg.hasSecret) {
      await bridge.syncAppLockToNative(cfg);
      final updatedPerms = await bridge.getAppLockPermissions();
      if (mounted) setState(() => _permissions = updatedPerms);
    }
  }

  Future<void> _refreshAll() async {
    final bridge = ref.read(nativeBridgeProvider);
    final perms = await bridge.getAppLockPermissions();
    if (mounted) setState(() => _permissions = perms);
    final apps = await bridge.getInstalledApps();
    if (mounted) {
      setState(() {
        _apps = apps;
        _loadingApps = false;
      });
    }
  }

  String _generateSalt() {
    final rng = Random.secure();
    return List<int>.generate(
      16,
      (_) => rng.nextInt(256),
    ).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  Future<bool> _configurePinDialog() async {
    final pinCtrl = TextEditingController();
    final confirmCtrl = TextEditingController();
    String? err;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (_, setDialogState) => AlertDialog(
          scrollable: true,
          title: const Text('Set AppLock PIN'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('Choose a 4 to 8 digit PIN for AppLock protection.'),
              const SizedBox(height: 12),
              TextField(
                controller: pinCtrl,
                obscureText: true,
                keyboardType: TextInputType.number,
                maxLength: 8,
                decoration: const InputDecoration(
                  labelText: 'New PIN',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: confirmCtrl,
                obscureText: true,
                keyboardType: TextInputType.number,
                maxLength: 8,
                decoration: const InputDecoration(
                  labelText: 'Confirm PIN',
                  border: OutlineInputBorder(),
                ),
              ),
              if (err != null) ...[
                const SizedBox(height: 8),
                Text(
                  err!,
                  style: TextStyle(color: Theme.of(ctx).colorScheme.error),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                final pin = pinCtrl.text.trim();
                if (!RegExp(r'^\d{4,8}$').hasMatch(pin)) {
                  setDialogState(() => err = 'PIN must be 4 to 8 digits');
                  return;
                }
                if (pin != confirmCtrl.text.trim()) {
                  setDialogState(() => err = 'PIN entries do not match');
                  return;
                }
                Navigator.pop(ctx, true);
              },
              child: const Text('Save PIN'),
            ),
          ],
        ),
      ),
    );
    final chosenPin = pinCtrl.text.trim();
    pinCtrl.dispose();
    confirmCtrl.dispose();
    if (ok != true) return false;

    final salt = _generateSalt();
    final hash = await NativeBridgeService.hashAppLockSecret(chosenPin, salt);
    final updated = ref.read(appLockConfigProvider).copyWith(
          lockMethod: 'pin',
          secretSalt: salt,
          secretHash: hash,
        );
    await persistAppLockConfig(ref, updated);
    await _refreshPermissionsAndSync();
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('AppLock PIN configured')));
    }
    return true;
  }

  Future<bool> _configurePatternDialog() async {
    String? firstPattern;
    String? errorText;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (_, setDialogState) => AlertDialog(
          title: Text(
            firstPattern == null ? 'Draw New Pattern' : 'Confirm Pattern',
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                firstPattern == null
                    ? 'Connect at least 4 dots to create your unlock pattern.'
                    : 'Draw the same pattern again to confirm.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              PatternLockWidget(
                size: 230,
                hasError: errorText != null,
                onCompleted: (nodes) {
                  if (nodes.length < 4) {
                    setDialogState(
                      () => errorText = 'Connect at least 4 dots',
                    );
                    return;
                  }
                  final encoded = PatternLockWidget.encodePattern(nodes);
                  if (firstPattern == null) {
                    setDialogState(() {
                      firstPattern = encoded;
                      errorText = null;
                    });
                  } else if (firstPattern == encoded) {
                    Navigator.pop(ctx, true);
                  } else {
                    setDialogState(() {
                      firstPattern = null;
                      errorText = 'Patterns did not match. Draw a new pattern.';
                    });
                  }
                },
              ),
              if (errorText != null) ...[
                const SizedBox(height: 10),
                Text(
                  errorText!,
                  style: TextStyle(color: Theme.of(ctx).colorScheme.error),
                ),
              ],
            ],
          ),
          actions: [
            if (firstPattern != null)
              TextButton(
                onPressed: () => setDialogState(() {
                  firstPattern = null;
                  errorText = null;
                }),
                child: const Text('Redraw'),
              ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || firstPattern == null) return false;
    final salt = _generateSalt();
    final hash = await NativeBridgeService.hashAppLockSecret(
      firstPattern!,
      salt,
    );
    final updated = ref.read(appLockConfigProvider).copyWith(
          lockMethod: 'pattern',
          secretSalt: salt,
          secretHash: hash,
        );
    await persistAppLockConfig(ref, updated);
    await _refreshPermissionsAndSync();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('AppLock Pattern configured')),
      );
    }
    return true;
  }

  Future<void> _toggleMasterEnabled(bool enable) async {
    var cfg = ref.read(appLockConfigProvider);
    if (enable && !cfg.hasSecret) {
      final created = cfg.lockMethod == 'pattern'
          ? await _configurePatternDialog()
          : await _configurePinDialog();
      if (!created) return;
      cfg = ref.read(appLockConfigProvider);
    }
    if (enable && !_permissions.canLockExternalApps) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Grant Usage Access and Display Over Other Apps below so Android allows locking other apps.',
            ),
          ),
        );
      }
      return;
    }
    await persistAppLockConfig(ref, cfg.copyWith(enabled: enable));
    await _refreshPermissionsAndSync();
  }

  Future<void> _toggleBiometric(bool enable) async {
    if (enable) {
      final auth = LocalAuthentication();
      final supported =
          await auth.canCheckBiometrics && await auth.isDeviceSupported();
      if (!supported) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('No enrolled biometrics available on this device'),
            ),
          );
        }
        return;
      }
    }
    final cfg = ref.read(appLockConfigProvider);
    await persistAppLockConfig(ref, cfg.copyWith(biometricEnabled: enable));
    ref.read(biometricUnlockProvider.notifier).state = enable;
    await ref
        .read(databaseProvider)
        .saveAppSetting('biometricUnlock', '$enable');
  }

  Future<void> _togglePackageLock(String packageName, bool locked) async {
    var cfg = ref.read(appLockConfigProvider);
    if (locked && !cfg.hasSecret) {
      final created = cfg.lockMethod == 'pattern'
          ? await _configurePatternDialog()
          : await _configurePinDialog();
      if (!created) return;
      cfg = ref.read(appLockConfigProvider);
    }
    final nextSet = Set<String>.from(cfg.lockedPackages);
    if (locked) {
      nextSet.add(packageName);
    } else {
      nextSet.remove(packageName);
    }
    final autoEnable =
        locked && _permissions.canLockExternalApps ? true : cfg.enabled;
    await persistAppLockConfig(
      ref,
      cfg.copyWith(lockedPackages: nextSet, enabled: autoEnable),
    );
    await _refreshPermissionsAndSync();
    if (locked && !_permissions.canLockExternalApps && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'App added to lock list. Grant Usage Access & Overlay permissions above to activate enforcement.',
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final cfg = ref.watch(appLockConfigProvider);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final scheme = Theme.of(context).colorScheme;

    final filteredApps = _apps.where((app) {
      if (_showLockedOnly && !cfg.lockedPackages.contains(app.packageName)) {
        return false;
      }
      if (_hideSystemApps && app.isSystemApp) return false;
      if (_search.isNotEmpty &&
          !app.appName.toLowerCase().contains(_search) &&
          !app.packageName.toLowerCase().contains(_search)) {
        return false;
      }
      return true;
    }).toList();

    final body = DecoratedBox(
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
        child: CustomScrollView(
          slivers: [
            if (!widget.showAppBar)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 6),
                sliver: SliverToBoxAdapter(
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'AppLock',
                              style: Theme.of(context).textTheme.headlineSmall
                                  ?.copyWith(fontWeight: FontWeight.w800),
                            ),
                            Text(
                              '${cfg.lockedPackages.length} protected app(s) • ${_permissions.canLockExternalApps && cfg.enabled ? "Active" : "Setup / Disabled"}',
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: 'Refresh permissions & apps',
                        onPressed: _refreshAll,
                        icon: const Icon(Icons.refresh_rounded),
                      ),
                    ],
                  ),
                ),
              ),
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              sliver: SliverToBoxAdapter(
                child: _buildPermissionsCard(context, scheme),
              ),
            ),
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              sliver: SliverToBoxAdapter(
                child: _buildConfigurationCard(context, cfg, scheme),
              ),
            ),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
              sliver: SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    LiquidGlassSearchBar(
                      hintText: 'Search installed apps...',
                      onChanged: (v) =>
                          setState(() => _search = v.trim().toLowerCase()),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      children: [
                        FilterChip(
                          label: Text(
                            'Locked (${cfg.lockedPackages.length})',
                          ),
                          selected: _showLockedOnly,
                          onSelected: (v) =>
                              setState(() => _showLockedOnly = v),
                        ),
                        FilterChip(
                          label: const Text('Hide system apps'),
                          selected: _hideSystemApps,
                          onSelected: (v) =>
                              setState(() => _hideSystemApps = v),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            if (_loadingApps)
              const SliverFillRemaining(
                hasScrollBody: false,
                child: Center(child: CircularProgressIndicator()),
              )
            else if (filteredApps.isEmpty)
              const SliverFillRemaining(
                hasScrollBody: false,
                child: Center(
                  child: Padding(
                    padding: EdgeInsets.all(24),
                    child: Text('No matching installed applications found.'),
                  ),
                ),
              )
            else
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 100),
                sliver: SliverList.separated(
                  itemCount: filteredApps.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 6),
                  itemBuilder: (context, index) {
                    final app = filteredApps[index];
                    final isLocked = cfg.lockedPackages.contains(
                      app.packageName,
                    );
                    return Card(
                      elevation: 0,
                      margin: EdgeInsets.zero,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                        side: BorderSide(
                          color: isLocked
                              ? scheme.primary
                              : scheme.outlineVariant.withValues(alpha: 0.4),
                        ),
                      ),
                      child: SwitchListTile(
                        value: isLocked,
                        onChanged: (val) =>
                            _togglePackageLock(app.packageName, val),
                        secondary: app.iconBytes != null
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
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        subtitle: Text(
                          app.packageName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.labelSmall,
                        ),
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );

    if (widget.showAppBar) {
      return Scaffold(
        appBar: AppBar(title: const Text('AppLock Settings')),
        body: body,
      );
    }
    return body;
  }

  Widget _buildPermissionsCard(BuildContext context, ColorScheme scheme) {
    final ready = _permissions.canLockExternalApps;
    return LiquidGlassCard(
      padding: const EdgeInsets.all(16),
      borderRadius: 22,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                ready ? Icons.verified_user_rounded : Icons.security_rounded,
                color: ready ? Colors.green : scheme.primary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  ready
                      ? 'Android AppLock Permissions Granted'
                      : 'Android Permissions Required for AppLock',
                  style: Theme.of(context).textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            ready
                ? 'Foreground app monitoring via Usage Access and Overlay lock screen are ready.'
                : 'Android requires Usage Access (to detect when a protected app opens) and Display Over Other Apps (to show the lock screen immediately). AppLock cannot lock external apps until both are granted.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 10),
          _permissionRow(
            title: '1. Usage Access',
            granted: _permissions.usageAccessGranted,
            onGrant: () {
              ref.read(externalActivityCountProvider.notifier).update(
                (v) => v + 1,
              );
              ref
                  .read(nativeBridgeProvider)
                  .openUsageAccessSettings()
                  .whenComplete(() {
                    ref
                        .read(externalActivityCountProvider.notifier)
                        .update((v) => v > 0 ? v - 1 : 0);
                  });
            },
          ),
          _permissionRow(
            title: '2. Display Over Other Apps',
            granted: _permissions.overlayGranted,
            onGrant: () {
              ref.read(externalActivityCountProvider.notifier).update(
                (v) => v + 1,
              );
              ref
                  .read(nativeBridgeProvider)
                  .openOverlaySettings()
                  .whenComplete(() {
                    ref
                        .read(externalActivityCountProvider.notifier)
                        .update((v) => v > 0 ? v - 1 : 0);
                  });
            },
          ),
          if (!_permissions.notificationsGranted)
            _permissionRow(
              title: '3. Foreground Service Notification',
              granted: _permissions.notificationsGranted,
              onGrant: () async {
                await ref
                    .read(nativeBridgeProvider)
                    .requestNotificationPermission();
                await _refreshPermissionsAndSync();
              },
            ),
        ],
      ),
    );
  }

  Widget _permissionRow({
    required String title,
    required bool granted,
    required VoidCallback onGrant,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Icon(
            granted ? Icons.check_circle_rounded : Icons.radio_button_unchecked,
            size: 18,
            color: granted ? Colors.green : Colors.orange,
          ),
          const SizedBox(width: 8),
          Expanded(child: Text(title)),
          if (granted)
            const Chip(
              label: Text('Granted', style: TextStyle(fontSize: 11)),
              visualDensity: VisualDensity.compact,
            )
          else
            FilledButton.tonal(
              onPressed: onGrant,
              child: const Text('Grant'),
            ),
        ],
      ),
    );
  }

  Widget _buildConfigurationCard(
    BuildContext context,
    AppLockConfiguration cfg,
    ColorScheme scheme,
  ) {
    return LiquidGlassCard(
      padding: const EdgeInsets.symmetric(vertical: 8),
      borderRadius: 22,
      child: Column(
        children: [
          SwitchListTile(
            secondary: const Icon(Icons.shield_outlined),
            title: const Text(
              'Enable AppLock Protection',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
            subtitle: Text(
              cfg.enabled && _permissions.canLockExternalApps
                  ? 'Actively monitoring foreground apps'
                  : 'Turn on to protect selected apps immediately',
            ),
            value: cfg.enabled && _permissions.canLockExternalApps,
            onChanged: _toggleMasterEnabled,
          ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Row(
              children: [
                const Expanded(
                  child: Text(
                    'Lock Method',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(
                      value: 'pin',
                      icon: Icon(Icons.pin_outlined, size: 18),
                      label: Text('PIN'),
                    ),
                    ButtonSegment(
                      value: 'pattern',
                      icon: Icon(Icons.gesture_rounded, size: 18),
                      label: Text('Pattern'),
                    ),
                  ],
                  selected: {cfg.lockMethod},
                  onSelectionChanged: (sel) async {
                    final mode = sel.first;
                    if (mode == 'pattern') {
                      await _configurePatternDialog();
                    } else {
                      await _configurePinDialog();
                    }
                  },
                ),
              ],
            ),
          ),
          ListTile(
            leading: const Icon(Icons.key_rounded),
            title: Text(
              cfg.hasSecret
                  ? 'Change ${cfg.lockMethod == "pattern" ? "Pattern" : "PIN"}'
                  : 'Set ${cfg.lockMethod == "pattern" ? "Pattern" : "PIN"}',
            ),
            subtitle: Text(
              cfg.hasSecret
                  ? 'Secret configured and active'
                  : 'Required before locking apps',
            ),
            trailing: FilledButton.tonal(
              onPressed: () => cfg.lockMethod == 'pattern'
                  ? _configurePatternDialog()
                  : _configurePinDialog(),
              child: Text(cfg.hasSecret ? 'Change' : 'Set Now'),
            ),
          ),
          SwitchListTile(
            secondary: const Icon(Icons.fingerprint_rounded),
            title: const Text('Biometric Authentication'),
            subtitle: const Text('Allow fingerprint or face unlock'),
            value: cfg.biometricEnabled,
            onChanged: _toggleBiometric,
          ),
          SwitchListTile(
            secondary: const Icon(Icons.exit_to_app_rounded),
            title: const Text('Lock Immediately on App Switch'),
            subtitle: const Text(
              'Re-lock protected app as soon as you leave it',
            ),
            value: cfg.relockImmediately,
            onChanged: (v) =>
                persistAppLockConfig(ref, cfg.copyWith(relockImmediately: v)),
          ),
          SwitchListTile(
            secondary: const Icon(Icons.phonelink_lock_rounded),
            title: const Text('Lock TrackPro Vault on Background'),
            subtitle: const Text(
              'Require PIN/Pattern when returning after auto-lock timeout',
            ),
            value: cfg.lockSelfOnResume,
            onChanged: (v) async {
              if (v && !cfg.hasSecret) {
                final ok = cfg.lockMethod == 'pattern'
                    ? await _configurePatternDialog()
                    : await _configurePinDialog();
                if (!ok) return;
              }
              await persistAppLockConfig(
                ref,
                ref.read(appLockConfigProvider).copyWith(lockSelfOnResume: v),
              );
            },
          ),
        ],
      ),
    );
  }
}
