import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../database/app_database.dart';

class StoragePermissionsStatus {
  const StoragePermissionsStatus({
    required this.sdkInt,
    required this.mediaImagesGranted,
    required this.legacyStorageGranted,
    required this.allFilesGranted,
  });

  factory StoragePermissionsStatus.fromMap(Map<Object?, Object?> map) {
    return StoragePermissionsStatus(
      sdkInt: (map['sdkInt'] as int?) ?? 33,
      mediaImagesGranted: map['mediaImagesGranted'] == true,
      legacyStorageGranted: map['legacyStorageGranted'] == true,
      allFilesGranted: map['allFilesGranted'] == true,
    );
  }

  final int sdkInt;
  final bool mediaImagesGranted;
  final bool legacyStorageGranted;
  final bool allFilesGranted;

  bool get canAutoScanMedia =>
      sdkInt >= 33 ? mediaImagesGranted : legacyStorageGranted;
}

class DeviceStorageBreakdown {
  const DeviceStorageBreakdown({
    required this.deviceTotalBytes,
    required this.deviceAvailableBytes,
    required this.deviceUsedBytes,
    required this.appTotalBytes,
    required this.documentsBytes,
    required this.imagesBytes,
    required this.backupsBytes,
    required this.cacheBytes,
  });

  final int deviceTotalBytes;
  final int deviceAvailableBytes;
  final int deviceUsedBytes;
  final int appTotalBytes;
  final int documentsBytes;
  final int imagesBytes;
  final int backupsBytes;
  final int cacheBytes;
}

class AppLockPermissionsStatus {
  const AppLockPermissionsStatus({
    required this.usageAccessGranted,
    required this.overlayGranted,
    required this.notificationsGranted,
    required this.serviceRunning,
  });

  factory AppLockPermissionsStatus.fromMap(Map<Object?, Object?> map) {
    return AppLockPermissionsStatus(
      usageAccessGranted: map['usageAccessGranted'] == true,
      overlayGranted: map['overlayGranted'] == true,
      notificationsGranted: map['notificationsGranted'] != false,
      serviceRunning: map['serviceRunning'] == true,
    );
  }

  final bool usageAccessGranted;
  final bool overlayGranted;
  final bool notificationsGranted;
  final bool serviceRunning;

  bool get canLockExternalApps => usageAccessGranted && overlayGranted;
}

class InstalledAppInfo {
  const InstalledAppInfo({
    required this.packageName,
    required this.appName,
    required this.isSystemApp,
    this.iconBytes,
  });

  factory InstalledAppInfo.fromMap(Map<Object?, Object?> map) {
    final rawIcon = map['iconBytes'];
    return InstalledAppInfo(
      packageName: (map['packageName'] as String?) ?? '',
      appName: (map['appName'] as String?) ?? '',
      isSystemApp: map['isSystemApp'] == true,
      iconBytes: rawIcon is Uint8List ? rawIcon : null,
    );
  }

  final String packageName;
  final String appName;
  final bool isSystemApp;
  final Uint8List? iconBytes;
}

class AppLockConfiguration {
  const AppLockConfiguration({
    required this.enabled,
    required this.lockMethod,
    required this.secretHash,
    required this.secretSalt,
    required this.biometricEnabled,
    required this.relockImmediately,
    required this.lockSelfOnResume,
    required this.lockedPackages,
  });

  final bool enabled;
  final String lockMethod; // 'pin' | 'pattern'
  final String secretHash;
  final String secretSalt;
  final bool biometricEnabled;
  final bool relockImmediately;
  final bool lockSelfOnResume;
  final Set<String> lockedPackages;

  bool get hasSecret => secretHash.isNotEmpty && secretSalt.isNotEmpty;

  AppLockConfiguration copyWith({
    bool? enabled,
    String? lockMethod,
    String? secretHash,
    String? secretSalt,
    bool? biometricEnabled,
    bool? relockImmediately,
    bool? lockSelfOnResume,
    Set<String>? lockedPackages,
  }) {
    return AppLockConfiguration(
      enabled: enabled ?? this.enabled,
      lockMethod: lockMethod ?? this.lockMethod,
      secretHash: secretHash ?? this.secretHash,
      secretSalt: secretSalt ?? this.secretSalt,
      biometricEnabled: biometricEnabled ?? this.biometricEnabled,
      relockImmediately: relockImmediately ?? this.relockImmediately,
      lockSelfOnResume: lockSelfOnResume ?? this.lockSelfOnResume,
      lockedPackages: lockedPackages ?? this.lockedPackages,
    );
  }

  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    'lockMethod': lockMethod,
    'secretHash': secretHash,
    'secretSalt': secretSalt,
    'biometricEnabled': biometricEnabled,
    'relockImmediately': relockImmediately,
    'lockSelfOnResume': lockSelfOnResume,
    'lockedPackages': lockedPackages.toList(),
  };

  factory AppLockConfiguration.fromJson(Map<String, dynamic> json) {
    final pkgs =
        (json['lockedPackages'] as List?)?.whereType<String>().toSet() ??
        <String>{};
    return AppLockConfiguration(
      enabled: json['enabled'] == true,
      lockMethod: (json['lockMethod'] as String?) ?? 'pin',
      secretHash: (json['secretHash'] as String?) ?? '',
      secretSalt: (json['secretSalt'] as String?) ?? '',
      biometricEnabled: json['biometricEnabled'] == true,
      relockImmediately: json['relockImmediately'] != false,
      lockSelfOnResume: json['lockSelfOnResume'] != false,
      lockedPackages: pkgs,
    );
  }

  static const empty = AppLockConfiguration(
    enabled: false,
    lockMethod: 'pin',
    secretHash: '',
    secretSalt: '',
    biometricEnabled: false,
    relockImmediately: true,
    lockSelfOnResume: true,
    lockedPackages: <String>{},
  );
}

class GalleryAlbumInfo {
  const GalleryAlbumInfo({
    required this.albumName,
    required this.count,
  });

  final String albumName;
  final int count;
}

class NativeBridgeService {
  static const MethodChannel _storageChannel = MethodChannel(
    'com.privatevault/device_storage',
  );
  static const MethodChannel _appLockChannel = MethodChannel(
    'com.privatevault/applock',
  );

  Future<StoragePermissionsStatus> getStoragePermissionsStatus() async {
    try {
      final res = await _storageChannel
          .invokeMethod<Map<Object?, Object?>>('getStoragePermissionsStatus');
      if (res != null) return StoragePermissionsStatus.fromMap(res);
    } catch (_) {}
    return const StoragePermissionsStatus(
      sdkInt: 33,
      mediaImagesGranted: false,
      legacyStorageGranted: false,
      allFilesGranted: false,
    );
  }

  Future<StoragePermissionsStatus> requestStoragePermissions() async {
    try {
      final res = await _storageChannel
          .invokeMethod<Map<Object?, Object?>>('requestStoragePermissions');
      if (res != null) return StoragePermissionsStatus.fromMap(res);
    } catch (_) {}
    return getStoragePermissionsStatus();
  }

  Future<void> openAllFilesAccessSettings() async {
    try {
      await _storageChannel.invokeMethod<void>('openAllFilesAccessSettings');
    } catch (_) {}
  }

  Future<List<GalleryAlbumInfo>> getGalleryAlbums() async {
    try {
      final raw = await _storageChannel.invokeMethod<List<Object?>>(
        'getGalleryAlbums',
      );
      if (raw == null) return const [];
      return raw
          .whereType<Map>()
          .map((m) {
            final name = (m['albumName'] as String?)?.trim() ?? '';
            final count = (m['count'] as int?) ?? 0;
            return GalleryAlbumInfo(albumName: name, count: count);
          })
          .where((a) => a.albumName.isNotEmpty && a.count > 0)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  /// Automatically scans device storage for supported documents & images,
  /// copies newly discovered files safely into app-private `vault_files`,
  /// and indexes them into SQLite without duplicating existing records.
  Future<int> scanAndSyncDeviceDocuments(
    AppDatabase db, {
    Set<String>? allowedFolders,
  }) async {
    try {
      final raw = await _storageChannel.invokeMethod<List<Object?>>(
        'scanDeviceDocuments',
        {'userScope': db.userStorageScope},
      );
      if (raw == null || raw.isEmpty) return 0;
      final normalizedAllowed = allowedFolders
          ?.map((f) => f.trim().toLowerCase())
          .where((f) => f.isNotEmpty)
          .toSet();
      var added = 0;
      final docsDir = await getApplicationDocumentsDirectory();
      final folderCache = <String, int>{};
      for (final f in await db.watchFolders().first) {
        if (f.parentId == null) {
          folderCache[f.name.trim().toLowerCase()] = f.id;
        }
      }

      Future<int?> resolveFolderId(String? folderName) async {
        final clean = folderName?.trim() ?? '';
        if (clean.isEmpty) return null;
        final key = clean.toLowerCase();
        final cached = folderCache[key];
        if (cached != null) return cached;
        final id = await db.ensureRootFolder(clean);
        folderCache[key] = id;
        return id;
      }

      for (final item in raw.whereType<Map>()) {
        final map = Map<Object?, Object?>.from(item);
        final sourceUri = map['sourceUri'] as String?;
        final originalName = map['originalName'] as String?;
        final storedName = map['storedName'] as String?;
        final relativePath = map['relativePath'] as String?;
        final mimeType = map['mimeType'] as String?;
        final category = map['category'] as String?;
        final sourceFolder = map['sourceFolder'] as String?;
        final sizeBytes = map['sizeBytes'];
        final modifiedMs = map['modifiedMs'] as int?;
        if (originalName == null ||
            storedName == null ||
            relativePath == null ||
            mimeType == null ||
            category == null ||
            sizeBytes is! int ||
            sizeBytes <= 0) {
          continue;
        }
        final segments = relativePath
            .split(RegExp(r'[\\/]+'))
            .where((s) => s.isNotEmpty)
            .toList();
        if (segments.length < 2 ||
            segments.first != 'vault_files' ||
            segments.contains('..')) {
          continue;
        }
        final file = File(p.joinAll([docsDir.path, ...segments]));
        if (!await file.exists()) continue;

        if (normalizedAllowed != null) {
          final folderKey = (sourceFolder ?? '').trim().toLowerCase();
          if (normalizedAllowed.isEmpty ||
              !normalizedAllowed.contains(folderKey)) {
            continue;
          }
        }

        final targetFolderId = await resolveFolderId(sourceFolder);

        if (sourceUri != null && sourceUri.isNotEmpty) {
          final existingByUri = await db.findDocumentBySourceUri(sourceUri);
          if (existingByUri != null) {
            if (existingByUri.folderId == null && targetFolderId != null) {
              await db.moveDocument(existingByUri.id, targetFolderId);
              added++;
            }
            continue;
          }
        }
        final existingByName = await db.findDocumentByNameAndSize(
          originalName,
          sizeBytes,
        );
        if (existingByName != null) {
          if (existingByName.folderId == null && targetFolderId != null) {
            await db.moveDocument(existingByName.id, targetFolderId);
            added++;
          }
          continue;
        }

        await db.importDocument(
          name: originalName,
          originalName: originalName,
          relativePath: p.posix.joinAll(segments),
          mimeType: mimeType,
          sizeBytes: sizeBytes,
          category: category,
          folderId: targetFolderId,
          sourceUri: sourceUri,
          createdAtMs: modifiedMs,
        );
        added++;
      }
      return added;
    } catch (_) {
      return 0;
    }
  }

  /// Saves a vault file directly into the user's Downloads folder on Android
  /// with real-time Android system download progress notifications.
  Future<String?> saveFileToDeviceDownloads({
    required String sourcePath,
    required String displayName,
    required String mimeType,
    int? docId,
  }) async {
    try {
      return await _storageChannel.invokeMethod<String>('saveToDownloads', {
        'sourcePath': sourcePath,
        'displayName': displayName,
        'mimeType': mimeType,
        'docId': docId,
      });
    } on MissingPluginException {
      return null;
    }
  }

  /// Extracts plain text preview from `.docx` or `.odt` XML ZIP archives.
  Future<String?> extractOfficeDocumentText(String filePath) async {
    try {
      return await _storageChannel.invokeMethod<String>('extractOfficeText', {
        'filePath': filePath,
      });
    } catch (_) {
      return null;
    }
  }

  Future<DeviceStorageBreakdown> getStorageBreakdown(AppDatabase db) async {
    var deviceTotal = 0;
    var deviceAvailable = 0;
    var nativeAppTotal = 0;
    var nativeCacheTotal = 0;

    try {
      final res = await _storageChannel
          .invokeMethod<Map<Object?, Object?>>('getDeviceStorageStats');
      if (res != null) {
        deviceTotal = (res['deviceTotalBytes'] as int?) ?? 0;
        deviceAvailable = (res['deviceAvailableBytes'] as int?) ?? 0;
        nativeAppTotal = (res['appTotalBytes'] as int?) ?? 0;
        nativeCacheTotal = (res['cacheBytes'] as int?) ?? 0;
      }
    } catch (_) {}

    final docs = await db.watchDocuments().first;
    var documentsBytes = 0;
    var imagesBytes = 0;
    for (final doc in docs) {
      if (doc.isImage) {
        imagesBytes += doc.sizeBytes;
      } else {
        documentsBytes += doc.sizeBytes;
      }
    }

    var backupsBytes = 0;
    try {
      final docsDir = await getApplicationDocumentsDirectory();
      final userBackupsDir = Directory(
        p.join(docsDir.path, 'backups', db.userStorageScope),
      );
      if (await userBackupsDir.exists()) {
        await for (final entity in userBackupsDir.list(recursive: true)) {
          if (entity is File) {
            backupsBytes += await entity.length();
          }
        }
      } else if (db.activeUserId <= 1) {
        final legacyDir = Directory(p.join(docsDir.path, 'backups'));
        if (await legacyDir.exists()) {
          await for (final entity in legacyDir.list()) {
            if (entity is File) {
              backupsBytes += await entity.length();
            }
          }
        }
      }
    } catch (_) {}

    if (nativeCacheTotal == 0) {
      try {
        final tempDir = await getTemporaryDirectory();
        if (await tempDir.exists()) {
          await for (final entity in tempDir.list(recursive: true)) {
            if (entity is File) {
              nativeCacheTotal += await entity.length();
            }
          }
        }
      } catch (_) {}
    }

    final computedAppTotal =
        documentsBytes + imagesBytes + backupsBytes + nativeCacheTotal;
    final appTotal = nativeAppTotal > computedAppTotal
        ? nativeAppTotal
        : computedAppTotal;
    final used = deviceTotal > deviceAvailable
        ? deviceTotal - deviceAvailable
        : appTotal;

    return DeviceStorageBreakdown(
      deviceTotalBytes: deviceTotal,
      deviceAvailableBytes: deviceAvailable,
      deviceUsedBytes: used,
      appTotalBytes: appTotal,
      documentsBytes: documentsBytes,
      imagesBytes: imagesBytes,
      backupsBytes: backupsBytes,
      cacheBytes: nativeCacheTotal,
    );
  }

  Future<void> clearNativeCache() async {
    try {
      await _storageChannel.invokeMethod<void>('clearAppCache');
    } catch (_) {}
    try {
      final tempDir = await getTemporaryDirectory();
      if (await tempDir.exists()) {
        await for (final entity in tempDir.list()) {
          try {
            await entity.delete(recursive: true);
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  // --- AppLock Native Bridge ---
  Future<AppLockPermissionsStatus> getAppLockPermissions() async {
    try {
      final res = await _appLockChannel
          .invokeMethod<Map<Object?, Object?>>('getPermissionsStatus');
      if (res != null) return AppLockPermissionsStatus.fromMap(res);
    } catch (_) {}
    return const AppLockPermissionsStatus(
      usageAccessGranted: false,
      overlayGranted: false,
      notificationsGranted: true,
      serviceRunning: false,
    );
  }

  Future<void> openUsageAccessSettings() async {
    try {
      await _appLockChannel.invokeMethod<void>('openUsageAccessSettings');
    } catch (_) {}
  }

  Future<void> openOverlaySettings() async {
    try {
      await _appLockChannel.invokeMethod<void>('openOverlaySettings');
    } catch (_) {}
  }

  Future<void> requestNotificationPermission() async {
    try {
      await _appLockChannel.invokeMethod<void>('requestNotificationPermission');
    } catch (_) {}
  }

  Future<List<InstalledAppInfo>> getInstalledApps() async {
    try {
      final raw = await _appLockChannel
          .invokeMethod<List<Object?>>('getInstalledApps');
      if (raw == null) return const [];
      return raw
          .whereType<Map>()
          .map((m) => InstalledAppInfo.fromMap(Map<Object?, Object?>.from(m)))
          .where((app) => app.packageName.isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<void> syncAppLockToNative(AppLockConfiguration config) async {
    try {
      await _appLockChannel.invokeMethod<void>('updateConfig', {
        'enabled': config.enabled,
        'lockMethod': config.lockMethod,
        'secretHash': config.secretHash,
        'secretSalt': config.secretSalt,
        'biometricEnabled': config.biometricEnabled,
        'relockImmediately': config.relockImmediately,
        'lockedPackages': config.lockedPackages.toList(),
      });
    } catch (_) {}
  }

  /// Computes SHA-256(`salt:secret`) in hex, matching the exact native Kotlin
  /// verification in `AppLockMonitorService` so PIN and Pattern work identically
  /// across Flutter and the native Android overlay lock screen.
  static Future<String> hashAppLockSecret(String secret, String salt) async {
    final digest = await Sha256().hash(utf8.encode('$salt:$secret'));
    return digest.bytes
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
  }
}
