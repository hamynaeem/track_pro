// ignore_for_file: depend_on_referenced_packages
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:track_pro/core/auth/auth_service.dart';
import 'package:track_pro/core/backup/backup_service.dart';
import 'package:track_pro/core/database/app_database.dart';
import 'package:track_pro/core/providers.dart';
import 'package:track_pro/core/security/vault_security.dart';
import 'package:track_pro/core/services/native_bridge_service.dart';
import 'package:track_pro/core/services/thumbnail_service.dart';
import 'package:track_pro/core/widgets/pattern_lock_widget.dart';
import 'package:track_pro/features/documents/documents_browser_view.dart';
import 'package:track_pro/main.dart';

class _TestPathProvider extends Fake
    with MockPlatformInterfaceMixin
    implements PathProviderPlatform {
  _TestPathProvider({required this.docsPath, required this.tempPath});
  final String docsPath;
  final String tempPath;

  @override
  Future<String?> getApplicationDocumentsPath() async => docsPath;

  @override
  Future<String?> getTemporaryPath() async => tempPath;
}

class _UnlockedVaultSecurity extends VaultSecurity {
  final List<int> _key = List<int>.generate(32, (i) => (i * 7 + 13) & 0xFF);

  @override
  bool get isUnlocked => true;

  @override
  List<int>? get masterKey => List<int>.unmodifiable(_key);

  @override
  Future<bool> hasPin() async => true;

  @override
  Future<bool> unlockWithDeviceKey() async => true;

  @override
  Future<void> restoreMasterKey(List<int>? key) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempRoot;
  late Directory docsDir;
  late Directory cacheDir;
  late PathProviderPlatform origPathProvider;

  setUp(() async {
    tempRoot = await Directory.systemTemp.createTemp('trackpro_suite_');
    docsDir = Directory(p.join(tempRoot.path, 'app_flutter'))
      ..createSync(recursive: true);
    cacheDir = Directory(p.join(tempRoot.path, 'cache'))
      ..createSync(recursive: true);
    origPathProvider = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPathProvider(
      docsPath: docsDir.path,
      tempPath: cacheDir.path,
    );
  });

  tearDown(() async {
    PathProviderPlatform.instance = origPathProvider;
    if (await tempRoot.exists()) {
      await tempRoot.delete(recursive: true);
    }
  });

  test(
    '1. User Auth: sign up, input validation, login, remember session persistence, and logout',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final session = InMemorySessionStorage();
      final auth = AuthService(db: db, sessionStorage: session);

      // Validation errors
      expect(AuthService.validateEmail('bad-email'), isNotNull);
      expect(AuthService.validatePassword('short'), isNotNull);
      expect(AuthService.validatePassword('onlyletters'), isNotNull);

      final created = await auth.signUp(
        fullName: 'Alice Khan',
        username: 'alice_k',
        email: 'alice@trackpro.dev',
        password: 'Password99',
        confirmPassword: 'Password99',
        rememberSession: true,
      );
      expect(created.username, 'alice_k');

      // Simulate application restart: remembered session restores user
      final restored = await auth.restoreRememberedSession();
      expect(restored?.id, created.id);

      // Logout clears remembered session
      await auth.logout();
      expect(await auth.restoreRememberedSession(), isNull);

      // Wrong password rejected
      await expectLater(
        auth.login(usernameOrEmail: 'alice_k', password: 'WrongPassword1'),
        throwsA(isA<AuthValidationException>()),
      );

      // Valid login with email
      final loggedIn = await auth.login(
        usernameOrEmail: 'alice@trackpro.dev',
        password: 'Password99',
        rememberSession: false,
      );
      expect(loggedIn.id, created.id);
      expect(await auth.restoreRememberedSession(), isNull);
    },
  );

  test(
    '2. Clear Recent removes recent history ONLY without deleting original documents',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      await db.initialize();

      final pdfDir = Directory(p.join(docsDir.path, 'vault_files', 'PDF'))
        ..createSync(recursive: true);
      final pdfFile = File(p.join(pdfDir.path, 'contract.pdf'));
      await pdfFile.writeAsBytes(List<int>.filled(256, 0x41));

      final docId = await db.importDocument(
        name: 'contract.pdf',
        relativePath: 'vault_files/PDF/contract.pdf',
        mimeType: 'application/pdf',
        sizeBytes: 256,
        category: 'PDF',
      );

      await db.recordDocumentOpened(docId);
      expect(await db.watchRecentFiles().first, hasLength(1));

      // Clear recent history
      await db.clearRecentFiles();
      expect(await db.watchRecentFiles().first, isEmpty);

      // Original document record AND physical file MUST still exist
      final remainingDocs = await db.watchDocuments().first;
      expect(remainingDocs, hasLength(1));
      expect(remainingDocs.first.name, 'contract.pdf');
      expect(await pdfFile.exists(), isTrue);
    },
  );

  test(
    '3. Image thumbnail generation caches on disk and avoids unnecessary regeneration',
    () async {
      final imgDir = Directory(p.join(docsDir.path, 'vault_files', 'Images'))
        ..createSync(recursive: true);
      final sourceImg = img.Image(width: 800, height: 600);
      img.fill(sourceImg, color: img.ColorRgb8(40, 120, 200));
      final jpgBytes = Uint8List.fromList(img.encodeJpg(sourceImg));
      final imgFile = File(p.join(imgDir.path, 'photo.jpg'));
      await imgFile.writeAsBytes(jpgBytes, flush: true);

      final doc = DocumentRow(
        id: 42,
        name: 'photo.jpg',
        originalName: 'photo.jpg',
        relativePath: 'vault_files/Images/photo.jpg',
        mimeType: 'image/jpeg',
        sizeBytes: jpgBytes.length,
        isFavourite: false,
        isScanned: false,
        category: 'Images',
        createdAt: DateTime(2026, 12, 23),
      );

      final thumbs = ThumbnailService();
      final generated = await thumbs.getThumbnail(doc);
      expect(generated, isNotNull);
      expect(await generated!.exists(), isTrue);

      final firstModified = await generated.lastModified();
      final cachedAgain = await thumbs.getThumbnail(doc);
      expect(cachedAgain?.path, generated.path);
      expect(await cachedAgain!.lastModified(), firstModified);
      expect(await thumbs.getThumbnailCacheSizeBytes(), greaterThan(0));

      await thumbs.clearCache();
      expect(await thumbs.getThumbnailCacheSizeBytes(), 0);
    },
  );

  test(
    '4. Backup & Restore: SHA-256 integrity verification, selective restore, and safe duplicate handling',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      await db.initialize();
      final security = _UnlockedVaultSecurity();
      final backupService = BackupService(db, security);

      final pdfDir = Directory(p.join(docsDir.path, 'vault_files', 'PDF'))
        ..createSync(recursive: true);
      final txtDir = Directory(p.join(docsDir.path, 'vault_files', 'Other'))
        ..createSync(recursive: true);
      await File(p.join(pdfDir.path, 'invoice.pdf')).writeAsBytes([1, 2, 3, 4]);
      await File(p.join(txtDir.path, 'notes.txt')).writeAsBytes([9, 8, 7, 6, 5]);

      final id1 = await db.importDocument(
        name: 'invoice.pdf',
        relativePath: 'vault_files/PDF/invoice.pdf',
        mimeType: 'application/pdf',
        sizeBytes: 4,
        category: 'PDF',
      );
      final id2 = await db.importDocument(
        name: 'notes.txt',
        relativePath: 'vault_files/Other/notes.txt',
        mimeType: 'text/plain',
        sizeBytes: 5,
        category: 'Other',
      );
      await db.saveAppSetting('theme', 'dark');

      // Create archive with both files
      final archiveBytes = await backupService.createArchive('BackupPass123!');
      final preview = await backupService.previewArchive(
        archiveBytes,
        'BackupPass123!',
      );
      expect(preview.integrityVerified, isTrue);
      expect(preview.documents, 2);

      // Delete only notes.txt, keep invoice.pdf
      await db.deleteDocument(id2);
      await File(p.join(txtDir.path, 'notes.txt')).delete();

      // Selective merge restore of BOTH id1 and id2:
      // id1 is an exact byte duplicate -> skipped safely; id2 -> restored!
      final mergeSummary = await backupService.restoreArchive(
        archiveBytes,
        'BackupPass123!',
        selectedDocumentIds: {id1, id2},
        replaceExisting: false,
      );
      expect(mergeSummary.restoredFiles, 1);
      expect(mergeSummary.skippedExactDuplicates, 1);
      expect((await db.watchDocuments().first).length, 2);
    },
  );

  test(
    '5. AppLock secret hashing & Storage breakdown reporting',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      await db.initialize();

      final pattern = PatternLockWidget.encodePattern([0, 1, 2, 5, 8]);
      expect(pattern, '0-1-2-5-8');
      final hash1 = await NativeBridgeService.hashAppLockSecret(
        pattern,
        'salt123',
      );
      final hash2 = await NativeBridgeService.hashAppLockSecret(
        '0-1-2-5-8',
        'salt123',
      );
      final wrong = await NativeBridgeService.hashAppLockSecret(
        '0-1-2-5',
        'salt123',
      );
      expect(hash1, equals(hash2));
      expect(hash1, isNot(equals(wrong)));

      await db.importDocument(
        name: 'doc1.pdf',
        relativePath: 'vault_files/PDF/doc1.pdf',
        mimeType: 'application/pdf',
        sizeBytes: 2048,
        category: 'PDF',
      );
      await db.importDocument(
        name: 'pic1.jpg',
        relativePath: 'vault_files/Images/pic1.jpg',
        mimeType: 'image/jpeg',
        sizeBytes: 4096,
        category: 'Images',
      );

      final stats = await NativeBridgeService().getStorageBreakdown(db);
      expect(stats.documentsBytes, 2048);
      expect(stats.imagesBytes, 4096);
      expect(stats.appTotalBytes, greaterThanOrEqualTo(6144));
    },
  );

  testWidgets(
    '6. Select & Select All, Large 120-document collection, and Responsive Phone/Tablet screen sizes',
    (WidgetTester tester) async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      await db.initialize();

      // Seed 120 documents to verify large collection performance & Select All
      for (var i = 0; i < 120; i++) {
        await db.importDocument(
          name: 'Report_${i.toString().padLeft(3, "0")}.pdf',
          relativePath: 'vault_files/PDF/Report_$i.pdf',
          mimeType: 'application/pdf',
          sizeBytes: 1024 * (i + 1),
          category: 'PDF',
        );
      }

      // Test on compact Android phone screen (360x780)
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            vaultSecurityProvider.overrideWithValue(_UnlockedVaultSecurity()),
          ],
          child: const MaterialApp(
            home: Scaffold(body: DocumentsBrowserView(imagesOnly: false)),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Enter selection mode
      await tester.tap(find.byTooltip('Select items'));
      await tester.pumpAndSettle();
      expect(find.text('0 selected'), findsOneWidget);

      // Select All selects all 120 documents
      await tester.tap(find.text('Select All'));
      await tester.pumpAndSettle();
      expect(find.text('120 selected'), findsOneWidget);

      // Deselect All resets count to 0
      await tester.ensureVisible(find.text('Deselect All'));
      await tester.tap(find.text('Deselect All'));
      await tester.pumpAndSettle();
      expect(find.text('0 selected'), findsOneWidget);

      // Test on wide tablet/landscape screen (960x700) without layout overflow
      tester.view.physicalSize = const Size(960, 700);
      final user = UserRow(
        id: 1,
        fullName: 'Tablet Tester',
        username: 'tablet',
        email: 'tablet@test.dev',
        passwordHash: 'h',
        passwordSalt: 's',
        avatarColor: 0xFF315C9F,
        createdAt: DateTime(2026, 12, 23),
        updatedAt: DateTime(2026, 12, 23),
      );
      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            databaseProvider.overrideWithValue(db),
            vaultSecurityProvider.overrideWithValue(_UnlockedVaultSecurity()),
            currentUserProvider.overrideWith((ref) => user),
            authInitializedProvider.overrideWith((ref) => true),
          ],
          child: const PrivateVaultApp(),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(NavigationRail), findsOneWidget);
    },
  );
}
