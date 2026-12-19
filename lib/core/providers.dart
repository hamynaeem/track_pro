import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'api/api_client.dart';
import 'api/sync_migration_service.dart';
import 'database/app_database.dart';
import '../core/security/vault_security.dart';

final apiClientProvider = Provider<TrackProApiClient>((ref) => TrackProApiClient());
final vaultSecurityProvider = Provider<VaultSecurity>((ref) => VaultSecurity());
final databaseProvider = Provider<AppDatabase>((ref) {
  final db = AppDatabase();
  ref.onDispose(db.close);
  return db;
});
final syncMigrationProvider = Provider<SyncMigrationService>(
  (ref) => SyncMigrationService(
    db: ref.read(databaseProvider),
    api: ref.read(apiClientProvider),
    security: ref.read(vaultSecurityProvider),
  ),
);

final appLockedProvider = StateProvider<bool>((ref) => false);
final themeModeProvider = StateProvider<ThemeModeSetting>(
  (ref) => ThemeModeSetting.system,
);
final autoLockMinutesProvider = StateProvider<int>((ref) => 1);
final biometricUnlockProvider = StateProvider<bool>((ref) => false);
final vaultRevisionProvider = StateProvider<int>((ref) => 0);

enum ThemeModeSetting { system, light, dark }
