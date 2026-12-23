# TrackPro Vault

TrackPro Vault is a comprehensive Material 3 Flutter & Android application combining secure user authentication, automatic device document & image management, PDF/image thumbnail caching, an in-app multi-format document viewer, native Android AppLock enforcement, and AES-256-GCM encrypted backup & restore.

## Core Modules

1. **User Authentication**: Sign Up, Login, Remember Session (`FlutterSecureStorage` + PBKDF2-HMAC-SHA256 salted password hashing), input validation, Profile & Account Settings, Password Change, and Logout.
2. **Document & Image Manager**: Automatic device storage scanning (`MediaStore` + public `Downloads`/`Documents`), SAF multi-file import, camera document scanner with auto-crop, responsive List & Grid views, real-time Search, Sorting (Name, Size, Date), and Type/Folder filtering.
3. **Select & Select All**: Individual & multi-select checkboxes, Select All / Deselect All, live selected counter, Bulk Delete with confirmation, Bulk Download to `Downloads/TrackPro`, Bulk Update/Move, Bulk Share, Bulk Backup, and Selective Restore.
4. **In-App Document Viewer**: Smooth `PdfViewPinch` PDF viewer with page indicator, `PhotoView` pinch-to-zoom image viewer, in-app `.txt`/`.md`/`.csv`/`.json`/`.docx`/`.odt` text preview, one-tap Download & Share, and graceful error handling.
5. **PDF & Image Thumbnails**: Serialized native PDF first-page rendering (`pdfx`), background isolate image resizing (`image`), memory + disk caching, and color-coded format icons.
6. **AppLock (Android Native)**: Foreground app monitoring via Android `UsageStatsManager` (`PACKAGE_USAGE_STATS`) and instant full-screen `TYPE_APPLICATION_OVERLAY` lock screen supporting **PIN**, **3x3 Pattern Lock**, and **Biometric Authentication** (`BiometricPrompt`), with explicit permission verification and screen-off/app-switch re-arming.
7. **Backup & Restore**: Manual & Automatic backups, individual file or Select All backup, live progress indicator, SHA-256 + AES-256-GCM integrity verification, Complete Restore or Selective File Restore with safe duplicate handling, and local/cloud SAF export.
8. **Storage Management & Settings**: Real-time `StatFs` device Total/Used/Available storage and App/Documents/Images/Backups/Cache breakdown with visual progress bars, Clear Cache, Clear Recent (preserves original files), Theme, Privacy, AppLock, and Backup settings.

## Build & Verify

```shell
flutter pub get
flutter analyze
flutter test
flutter build apk --release
```

Release Android APK output: `build/app/outputs/flutter-apk/app-release.apk`
