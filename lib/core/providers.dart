import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'database/app_database.dart';
import '../core/security/vault_security.dart';

final vaultSecurityProvider = Provider<VaultSecurity>((ref) => VaultSecurity());
final databaseProvider = Provider<AppDatabase>((ref) {
  final db = AppDatabase();
  ref.onDispose(db.close);
  return db;
});

final appLockedProvider = StateProvider<bool>((ref) => true);
final themeModeProvider = StateProvider<ThemeModeSetting>((ref) => ThemeModeSetting.system);
final autoLockMinutesProvider = StateProvider<int>((ref) => 1);

enum ThemeModeSetting { system, light, dark }
