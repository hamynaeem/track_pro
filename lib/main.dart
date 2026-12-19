
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/providers.dart';
import 'features/authentication/pin_screen.dart';
import 'features/dashboard/main_shell.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ProviderScope(child: PrivateVaultApp()));
}

class PrivateVaultApp extends ConsumerWidget {
  const PrivateVaultApp({super.key});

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
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF315C9F), brightness: Brightness.light),
      ),
      darkTheme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF315C9F), brightness: Brightness.dark),
      ),
      home: const VaultLifecycle(),
    );
  }
}

class VaultLifecycle extends ConsumerStatefulWidget {
  const VaultLifecycle({super.key});

  @override
  ConsumerState<VaultLifecycle> createState() => _VaultLifecycleState();
}

class _VaultLifecycleState extends ConsumerState<VaultLifecycle> with WidgetsBindingObserver {
  DateTime? _backgroundAt;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive) {
      _backgroundAt = DateTime.now();
    }
    if (state == AppLifecycleState.resumed) {
      final elapsed = _backgroundAt == null ? 0 : DateTime.now().difference(_backgroundAt!).inSeconds;
      final timeout = ref.read(autoLockMinutesProvider) * 60;
      if (elapsed > timeout || _backgroundAt != null) {
        ref.read(vaultSecurityProvider).lock();
        ref.read(appLockedProvider.notifier).state = true;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final locked = ref.watch(appLockedProvider);
    if (locked) return const PinScreen();
    return const MainShell();
  }
}
