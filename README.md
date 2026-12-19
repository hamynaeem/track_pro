# PrivateVault

PrivateVault is an offline Flutter vault for private documents and password records.

## Features

- Import common image, PDF, Office, text, and OpenDocument files through the system file picker.
- Keep imported documents in app-private storage with SQLite metadata and folder organization.
- View PDFs in-app; open other document formats with an installed compatible application.
- Capture multi-page scans, automatically crop clear page/background boundaries on-device, and save private PDFs.
- Create, rename, nest, and delete folders, and move documents between folders.
- Store password records encrypted at rest using an AES-GCM key held in Android Keystore-backed secure storage.
- Export and restore versioned `.pvault` archives encrypted with AES-256-GCM and an Argon2id-derived backup password.

Backup passwords are independent from the app PIN. Keep the backup password safe; there is no cloud recovery service.

## Development

```shell
flutter pub get
dart format .
flutter analyze
flutter test
flutter build apk --release
```

The Android release APK is written to `build/app/outputs/flutter-apk/app-release.apk`.

SAF import/export, camera capture, PDF rendering, biometrics, and backup restore should be tested on a physical Android device or emulator in addition to automated tests.
