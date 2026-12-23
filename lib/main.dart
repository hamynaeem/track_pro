import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/providers.dart';
import 'core/services/native_bridge_service.dart';
import 'features/authentication/auth_screen.dart';
import 'features/authentication/pin_screen.dart';
import 'features/dashboard/main_shell.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ProviderScope(child: PrivateVaultApp()));
}

class PrivateVaultApp extends ConsumerWidget {
  const PrivateVaultApp({super.key});

  static ThemeData _buildModernTheme(Brightness brightness) {
    final isDark = brightness == Brightness.dark;
    final scheme = ColorScheme.fromSeed(
      seedColor: const Color(0xFF2F6BFF),
      brightness: brightness,
    );
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: isDark
          ? const Color(0xFF060C1A)
          : const Color(0xFFF4F7FE),
      appBarTheme: AppBarTheme(
        centerTitle: false,
        elevation: 0,
        scrolledUnderElevation: 0,
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        titleTextStyle: TextStyle(
          color: scheme.onSurface,
          fontSize: 19,
          fontWeight: FontWeight.w800,
          letterSpacing: -0.3,
        ),
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        color: isDark
            ? const Color(0xFF0F1A30).withValues(alpha: 0.85)
            : Colors.white.withValues(alpha: 0.90),
      ),
      popupMenuTheme: PopupMenuThemeData(
        elevation: 10,
        color: isDark ? const Color(0xFF111E38) : Colors.white,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(
            color: scheme.outlineVariant.withValues(alpha: isDark ? 0.35 : 0.5),
          ),
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        elevation: 0,
        backgroundColor: isDark ? const Color(0xFF0D172C) : Colors.white,
        surfaceTintColor: Colors.transparent,
        modalBackgroundColor: isDark ? const Color(0xFF0D172C) : Colors.white,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        ),
      ),
      dialogTheme: DialogThemeData(
        elevation: 8,
        backgroundColor: isDark ? const Color(0xFF101C34) : Colors.white,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(26),
          side: BorderSide(
            color: scheme.outlineVariant.withValues(alpha: 0.35),
          ),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: isDark
            ? const Color(0xFF13223F).withValues(alpha: 0.65)
            : const Color(0xFFF0F4FC),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: scheme.outlineVariant),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(
            color: scheme.outlineVariant.withValues(alpha: 0.55),
          ),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: scheme.primary, width: 1.8),
        ),
      ),
      chipTheme: ChipThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        side: BorderSide(
          color: scheme.outlineVariant.withValues(alpha: isDark ? 0.35 : 0.5),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        height: 70,
        elevation: 0,
        backgroundColor: isDark
            ? const Color(0xFF0A1326).withValues(alpha: 0.96)
            : Colors.white.withValues(alpha: 0.96),
        surfaceTintColor: Colors.transparent,
        indicatorColor: scheme.primaryContainer,
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return TextStyle(
            fontSize: 12,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected ? scheme.primary : scheme.onSurfaceVariant,
          );
        }),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themeSetting = ref.watch(themeModeProvider);
    return MaterialApp(
      title: 'PrivateVault',
      debugShowCheckedModeBanner: false,
      themeMode: switch (themeSetting) {
        ThemeModeSetting.light => ThemeMode.light,
        ThemeModeSetting.dark => ThemeMode.dark,
        ThemeModeSetting.system => ThemeMode.system,
      },
      theme: _buildModernTheme(Brightness.light),
      darkTheme: _buildModernTheme(Brightness.dark),
      home: const VaultLifecycle(),
    );
  }
}

class VaultLifecycle extends ConsumerStatefulWidget {
  const VaultLifecycle({super.key});

  @override
  ConsumerState<VaultLifecycle> createState() => _VaultLifecycleState();
}

class _VaultLifecycleState extends ConsumerState<VaultLifecycle>
    with WidgetsBindingObserver {
  DateTime? _backgroundAt;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _bootstrap();
  }

  Future<void> _bootstrap() async {
    try {
      final db = ref.read(databaseProvider);
      await db.initialize();
      final settings = await db.getAllSettings();

      final themeVal = settings['theme'];
      if (themeVal != null) {
        ref.read(themeModeProvider.notifier).state = ThemeModeSetting.values
            .firstWhere(
              (s) => s.name == themeVal,
              orElse: () => ThemeModeSetting.system,
            );
      }

      final lockMins = int.tryParse(settings['autoLockMinutes'] ?? '');
      if (lockMins != null && lockMins > 0) {
        ref.read(autoLockMinutesProvider.notifier).state = lockMins;
      }

      ref.read(biometricUnlockProvider.notifier).state =
          settings['biometricUnlock'] == 'true';
      ref.read(autoBackupEnabledProvider.notifier).state =
          settings['autoBackupEnabled'] == 'true';

      if (settings['blockScreenshots'] == 'true') {
        try {
          await const MethodChannel(
            'com.privatevault/device_storage',
          ).invokeMethod<void>('setScreenshotProtection', {'enabled': true});
        } catch (_) {}
      }

      final rawAppLock = settings['applock_config_v1'];
      if (rawAppLock != null && rawAppLock.isNotEmpty) {
        try {
          final cfg = AppLockConfiguration.fromJson(
            jsonDecode(rawAppLock) as Map<String, dynamic>,
          );
          ref.read(appLockConfigProvider.notifier).state = cfg;
          await ref.read(nativeBridgeProvider).syncAppLockToNative(cfg);
        } catch (_) {}
      }

      final rememberedUser = await ref
          .read(authServiceProvider)
          .restoreRememberedSession();
      if (mounted) {
        ref.read(currentUserProvider.notifier).state = rememberedUser;
      }
    } finally {
      if (mounted) {
        ref.read(authInitializedProvider.notifier).state = true;
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      if (ref.read(externalActivityCountProvider) == 0) {
        _backgroundAt = DateTime.now();
      }
    }
    if (state == AppLifecycleState.resumed) {
      if (ref.read(externalActivityCountProvider) > 0) {
        _backgroundAt = null;
        return;
      }
      final elapsed = _backgroundAt == null
          ? 0
          : DateTime.now().difference(_backgroundAt!).inSeconds;
      final timeout = ref.read(autoLockMinutesProvider) * 60;
      _backgroundAt = null;
      final cfg = ref.read(appLockConfigProvider);
      if (elapsed >= timeout && cfg.lockSelfOnResume && cfg.hasSecret) {
        ref.read(vaultSecurityProvider).lock();
        ref.read(appLockedProvider.notifier).state = true;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final initialized = ref.watch(authInitializedProvider);
    if (!initialized) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final user = ref.watch(currentUserProvider);
    if (user == null) {
      return const AuthScreen();
    }
    final locked = ref.watch(appLockedProvider);
    if (locked) {
      return const PinScreen();
    }
    return const MainShell();
  }
}
