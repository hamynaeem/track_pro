import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'api/api_client.dart';
import 'api/sync_migration_service.dart';
import 'auth/auth_service.dart';
import 'backup/backup_service.dart';
import 'database/app_database.dart';
import 'notifications/notification_service.dart';
import 'security/vault_security.dart';
import 'services/native_bridge_service.dart';
import 'services/thumbnail_service.dart';
import 'share/share_receiver_service.dart';
import 'upload/upload_manager_service.dart';

final apiClientProvider = Provider<TrackProApiClient>(
  (ref) => TrackProApiClient(),
);
final vaultSecurityProvider = Provider<VaultSecurity>((ref) => VaultSecurity());
final databaseProvider = Provider<AppDatabase>((ref) {
  final db = AppDatabase();
  ref.onDispose(db.close);
  return db;
});
final sessionStorageProvider = Provider<SessionStorage>(
  (ref) => const SecureSessionStorage(),
);
final authServiceProvider = Provider<AuthService>(
  (ref) => AuthService(
    db: ref.watch(databaseProvider),
    sessionStorage: ref.watch(sessionStorageProvider),
    apiClient: ref.watch(apiClientProvider),
  ),
);
final nativeBridgeProvider = Provider<NativeBridgeService>(
  (ref) => NativeBridgeService(),
);
final notificationServiceProvider = Provider<NotificationService>((ref) {
  final service = NotificationService();
  ref.onDispose(service.dispose);
  return service;
});
final shareReceiverServiceProvider = Provider<ShareReceiverService>((ref) {
  final service = ShareReceiverService();
  ref.onDispose(service.dispose);
  return service;
});
final uploadManagerProvider = Provider<UploadManagerService>(
  (ref) => UploadManagerService(
    db: ref.watch(databaseProvider),
    notifications: ref.watch(notificationServiceProvider),
    apiClient: ref.watch(apiClientProvider),
  ),
);
final thumbnailServiceProvider = Provider<ThumbnailService>(
  (ref) => ThumbnailService(),
);
final backupServiceProvider = Provider<BackupService>(
  (ref) => BackupService(
    ref.watch(databaseProvider),
    ref.watch(vaultSecurityProvider),
  ),
);
final syncMigrationProvider = Provider<SyncMigrationService>(
  (ref) => SyncMigrationService(
    db: ref.read(databaseProvider),
    api: ref.read(apiClientProvider),
    security: ref.read(vaultSecurityProvider),
  ),
);

/// Current authenticated user (null when logged out).
final currentUserProvider = StateProvider<UserRow?>((ref) => null);

/// Whether the initial auth session check has completed.
final authInitializedProvider = StateProvider<bool>((ref) => false);

/// AppLock configuration persisted in `app_settings` and synced to native Android.
final appLockConfigProvider = StateProvider<AppLockConfiguration>(
  (ref) => AppLockConfiguration.empty,
);

/// Whether our own app is currently showing the in-app PIN/Pattern lock gate.
final appLockedProvider = StateProvider<bool>((ref) => false);

/// Whether cloud upload sync is enabled alongside local storage uploads.
final cloudUploadEnabledProvider = StateProvider<bool>((ref) => false);

final themeModeProvider = StateProvider<ThemeModeSetting>(
  (ref) => ThemeModeSetting.system,
);
final autoLockMinutesProvider = StateProvider<int>((ref) => 0);
final biometricUnlockProvider = StateProvider<bool>((ref) => false);
final autoBackupEnabledProvider = StateProvider<bool>((ref) => false);
final autoSyncEnabledProvider = StateProvider<bool>((ref) => false);
final autoSyncFoldersProvider = StateProvider<Set<String>>(
  (ref) => const {
    'Camera Photos',
    'Screenshots',
    'WhatsApp',
    'Downloads',
    'PDFs',
  },
);
final vaultRevisionProvider = StateProvider<int>((ref) => 0);
final storageRefreshRevisionProvider = StateProvider<int>((ref) => 0);
final externalActivityCountProvider = StateProvider<int>((ref) => 0);

enum ThemeModeSetting { system, light, dark }

Future<void> persistAppLockConfig(
  WidgetRef ref,
  AppLockConfiguration config,
) async {
  ref.read(appLockConfigProvider.notifier).state = config;
  await ref
      .read(databaseProvider)
      .saveAppSetting('applock_config_v1', jsonEncode(config.toJson()));
  await ref.read(nativeBridgeProvider).syncAppLockToNative(config);
}

/// Switches the active database & storage user workspace and loads (or resets)
/// all per-user preferences so every user account has strictly isolated data.
Future<void> activateUserWorkspace(
  WidgetRef ref,
  UserRow? user, {
  bool isNewSignup = false,
}) async {
  final db = ref.read(databaseProvider);
  if (user == null) {
    db.setActiveUser(null);
    ref.read(appLockedProvider.notifier).state = false;
    ref.read(autoBackupEnabledProvider.notifier).state = false;
    ref.read(autoSyncEnabledProvider.notifier).state = false;
    ref.read(autoSyncFoldersProvider.notifier).state = const {
      'Camera Photos',
      'Screenshots',
      'WhatsApp',
      'Downloads',
      'PDFs',
    };
    ref.read(cloudUploadEnabledProvider.notifier).state = false;
    ref.read(biometricUnlockProvider.notifier).state = false;
    ref.read(appLockConfigProvider.notifier).state = AppLockConfiguration.empty;
    ref.read(currentUserProvider.notifier).state = null;
    ref.read(vaultRevisionProvider.notifier).update((v) => v + 1);
    ref.read(storageRefreshRevisionProvider.notifier).update((v) => v + 1);
    return;
  }

  db.setActiveUser(user.id);
  if (isNewSignup) {
    ref.read(themeModeProvider.notifier).state = ThemeModeSetting.system;
    ref.read(autoLockMinutesProvider.notifier).state = 0;
    ref.read(biometricUnlockProvider.notifier).state = false;
    ref.read(autoBackupEnabledProvider.notifier).state = false;
    ref.read(cloudUploadEnabledProvider.notifier).state = false;
    ref.read(appLockConfigProvider.notifier).state = AppLockConfiguration.empty;
    ref.read(appLockedProvider.notifier).state = false;
  } else {
    Map<String, String> settings = const {};
    try {
      settings = await db.getAllSettings();
    } catch (_) {
      settings = const {};
    }
    final themeVal = settings['theme'];
    ref.read(themeModeProvider.notifier).state = themeVal == null
        ? ThemeModeSetting.system
        : ThemeModeSetting.values.firstWhere(
            (s) => s.name == themeVal,
            orElse: () => ThemeModeSetting.system,
          );
    final lockMins = int.tryParse(settings['autoLockMinutes'] ?? '');
    ref.read(autoLockMinutesProvider.notifier).state =
        (lockMins != null && lockMins >= 0) ? lockMins : 0;
    ref.read(biometricUnlockProvider.notifier).state =
        settings['biometricUnlock'] == 'true';
    ref.read(autoBackupEnabledProvider.notifier).state =
        settings['autoBackupEnabled'] == 'true';
    ref.read(autoSyncEnabledProvider.notifier).state =
        settings['autoSyncEnabled'] == 'true';
    final rawSyncFolders = settings['autoSyncFolders'];
    if (rawSyncFolders != null && rawSyncFolders.isNotEmpty) {
      try {
        final decoded = (jsonDecode(rawSyncFolders) as List)
            .whereType<String>()
            .toSet();
        ref.read(autoSyncFoldersProvider.notifier).state = decoded;
      } catch (_) {}
    } else {
      ref.read(autoSyncFoldersProvider.notifier).state = const {
        'Camera Photos',
        'Screenshots',
        'WhatsApp',
        'Downloads',
        'PDFs',
      };
    }
    ref.read(cloudUploadEnabledProvider.notifier).state =
        settings['cloudUploadEnabled'] == 'true';

    final rawAppLock = settings['applock_config_v1'];
    if (rawAppLock != null && rawAppLock.isNotEmpty) {
      try {
        final cfg = AppLockConfiguration.fromJson(
          jsonDecode(rawAppLock) as Map<String, dynamic>,
        );
        ref.read(appLockConfigProvider.notifier).state = cfg;
        await ref.read(nativeBridgeProvider).syncAppLockToNative(cfg);
      } catch (_) {
        ref.read(appLockConfigProvider.notifier).state =
            AppLockConfiguration.empty;
      }
    } else {
      ref.read(appLockConfigProvider.notifier).state =
          AppLockConfiguration.empty;
    }
    ref.read(appLockedProvider.notifier).state = false;
  }

  ref.read(currentUserProvider.notifier).state = user;
  ref.read(vaultRevisionProvider.notifier).update((v) => v + 1);
  ref.read(storageRefreshRevisionProvider.notifier).update((v) => v + 1);
}
