// ignore_for_file: depend_on_referenced_packages
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:track_pro/core/api/api_client.dart';
import 'package:track_pro/core/auth/auth_service.dart';
import 'package:track_pro/core/backup/backup_service.dart';
import 'package:track_pro/core/database/app_database.dart';
import 'package:track_pro/core/passwords/google_passwords_csv_service.dart';
import 'package:track_pro/core/notifications/notification_service.dart';
import 'package:track_pro/core/providers.dart';
import 'package:track_pro/core/security/vault_security.dart';
import 'package:track_pro/core/services/native_bridge_service.dart';
import 'package:track_pro/core/services/thumbnail_service.dart';
import 'package:track_pro/core/share/share_receiver_service.dart';
import 'package:track_pro/core/upload/upload_manager_service.dart';
import 'package:track_pro/core/widgets/pattern_lock_widget.dart';
import 'package:track_pro/features/documents/documents_browser_view.dart';
import 'package:track_pro/features/share/shared_receive_screen.dart';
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

  @override
  Future<String> encryptText(String plainText) async => 'enc:$plainText';

  @override
  Future<String> decryptText(String cipherText) async =>
      cipherText.startsWith('enc:') ? cipherText.substring(4) : cipherText;

  @override
  Future<String> encryptSensitive(String plainText) async => 'sens:$plainText';

  @override
  Future<String> decryptSensitive(String value) async =>
      value.startsWith('sens:') ? value.substring(5) : value;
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

      // Valid login with email, @username, full name, and trailing keyboard spaces
      final loggedIn = await auth.login(
        usernameOrEmail: '  ALICE@trackpro.dev  ',
        password: 'Password99 ',
        rememberSession: false,
      );
      expect(loggedIn.id, created.id);
      expect(await auth.restoreRememberedSession(), isNull);

      final loggedInWithAt = await auth.login(
        usernameOrEmail: '@alice_k',
        password: 'Password99',
        rememberSession: false,
      );
      expect(loggedInWithAt.id, created.id);

      final loggedInWithFullName = await auth.login(
        usernameOrEmail: 'Alice Khan',
        password: 'Password99',
        rememberSession: false,
      );
      expect(loggedInWithFullName.id, created.id);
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

  test(
    '7. Multi-User Account Isolation: new user starts 100% fresh & clean; returning user sees all saved data on Sign In',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      await db.initialize();
      final session = InMemorySessionStorage();
      final auth = AuthService(db: db, sessionStorage: session);
      final security = _UnlockedVaultSecurity();
      final backupService = BackupService(db, security);

      // 1. User A creates an account and populates data
      final userA = await auth.signUp(
        fullName: 'User Alpha',
        username: 'alpha_user',
        email: 'alpha@privatevault.app',
        password: 'AlphaPass123',
        confirmPassword: 'AlphaPass123',
        rememberSession: true,
      );
      db.setActiveUser(userA.id);

      await db.createFolder('Work');
      final folderA = (await db.watchFolders().first).single.id;
      final userAPdfDir = Directory(
        p.join(docsDir.path, 'vault_files', db.userStorageScope, 'PDF'),
      )..createSync(recursive: true);
      final userAPdf = File(p.join(userAPdfDir.path, 'alpha_tax.pdf'));
      await userAPdf.writeAsBytes([0x25, 0x50, 0x44, 0x46, 0x2D, 0x31]);

      final docAId = await db.importDocument(
        name: 'alpha_tax.pdf',
        relativePath:
            'vault_files/${db.userStorageScope}/PDF/alpha_tax.pdf',
        mimeType: 'application/pdf',
        sizeBytes: 6,
        folderId: folderA,
        category: 'PDF',
      );
      await db.recordDocumentOpened(docAId);
      await db.addPassword(
        title: 'Alpha Bank',
        username: 'alpha',
        email: 'alpha@bank.com',
        encryptedPassword: 'enc_secret_alpha',
        url: 'https://bank.example',
        category: 'Finance',
        encryptedNotes: '',
      );
      await db.saveAppSetting('theme', 'dark');
      await backupService.createAndSaveLocalBackup();

      expect(await db.watchDocuments().first, hasLength(1));
      expect(await db.watchFolders().first, hasLength(1));
      expect(await db.watchRecentFiles().first, hasLength(1));
      expect(await db.watchPasswords().first, hasLength(1));
      expect(await db.watchBackupHistory().first, hasLength(1));
      expect(await db.getAppSetting('theme'), 'dark');
      expect((await db.getAllSettings())['theme'], 'dark');

      // 2. User A logs out -> User B creates a brand-new account
      await auth.logout();
      db.setActiveUser(null);
      expect(await db.watchDocuments().first, isEmpty);

      final userB = await auth.signUp(
        fullName: 'User Bravo',
        username: 'bravo_user',
        email: 'bravo@privatevault.app',
        password: 'BravoPass123',
        confirmPassword: 'BravoPass123',
        rememberSession: true,
      );
      db.setActiveUser(userB.id);

      // User B MUST see a 100% fresh, neat, and clean workspace!
      expect(await db.watchDocuments().first, isEmpty);
      expect(await db.watchFolders().first, isEmpty);
      expect(await db.watchRecentFiles().first, isEmpty);
      expect(await db.watchPasswords().first, isEmpty);
      expect(await db.watchBackupHistory().first, isEmpty);
      expect(await db.watchUploadHistory().first, isEmpty);
      expect(await db.getAppSetting('theme'), isNull);
      expect(await db.getAllSettings(), isEmpty);
      expect(await db.folderExistsInParent('Work'), isFalse);

      // User B can create their own "Work" folder & add their own file
      await db.createFolder('Work');
      final folderB = (await db.watchFolders().first).single.id;
      expect(folderB, isNot(equals(folderA)));
      await db.importDocument(
        name: 'bravo_photo.jpg',
        relativePath:
            'vault_files/${db.userStorageScope}/Images/bravo_photo.jpg',
        mimeType: 'image/jpeg',
        sizeBytes: 128,
        folderId: folderB,
        category: 'Images',
      );
      expect(await db.watchDocuments().first, hasLength(1));
      expect((await db.watchDocuments().first).single.name, 'bravo_photo.jpg');

      // 3. User B logs out -> User A signs back in -> User A's data is restored intact
      await auth.logout();
      final signedInA = await auth.login(
        usernameOrEmail: 'alpha_user',
        password: 'AlphaPass123',
        rememberSession: true,
      );
      db.setActiveUser(signedInA.id);

      final docsA = await db.watchDocuments().first;
      expect(docsA, hasLength(1));
      expect(docsA.single.name, 'alpha_tax.pdf');
      expect(await db.watchFolders().first, hasLength(1));
      expect(await db.watchRecentFiles().first, hasLength(1));
      expect(await db.watchPasswords().first, hasLength(1));
      expect(await db.watchBackupHistory().first, hasLength(1));
      expect(await db.getAppSetting('theme'), 'dark');
      expect((await db.getAllSettings())['theme'], 'dark');
    },
  );

  test(
    '8. Upload System: chunked upload progress, SHA-256 deduplication, and upload history',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      await db.initialize();
      db.setActiveUser(1);

      final notifications = NotificationService();
      addTearDown(notifications.dispose);
      final uploadManager = UploadManagerService(
        db: db,
        notifications: notifications,
        apiClient: TrackProApiClient(),
      );

      final stageDir = Directory(p.join(docsDir.path, 'shared_staging', 'b1'))
        ..createSync(recursive: true);
      final sharedTxt = File(p.join(stageDir.path, 'meeting_notes.txt'));
      await sharedTxt.writeAsString(
        'Project milestones and deliverables for Q4 release.',
        flush: true,
      );

      final progressUpdates = <int>[];
      final firstUpload = await uploadManager.uploadFile(
        sourcePath: sharedTxt.path,
        originalName: 'meeting_notes.txt',
        mimeType: 'text/plain',
        category: 'Other',
        onProgress: (uploaded, total) {
          progressUpdates.add(uploaded);
        },
      );
      expect(firstUpload.succeeded, isTrue);
      expect(firstUpload.duplicateSkipped, isFalse);
      expect(progressUpdates, isNotEmpty);

      // Re-uploading identical content is prevented by SHA-256 deduplication
      final dupUpload = await uploadManager.uploadFile(
        sourcePath: sharedTxt.path,
        originalName: 'meeting_notes_copy.txt',
        mimeType: 'text/plain',
        category: 'Other',
      );
      expect(dupUpload.succeeded, isTrue);
      expect(dupUpload.duplicateSkipped, isTrue);
      expect((await db.watchDocuments().first).length, 1);
      expect((await db.watchUploadHistory().first).length, 1);

      await db.clearCompletedUploadHistory();
      expect(await db.watchUploadHistory().first, isEmpty);
    },
  );

  testWidgets(
    '9. Custom In-App Share Screen: staged file display, Select All / Deselect All, and Upload to Document Manager',
    (WidgetTester tester) async {
      late AppDatabase db;
      late NotificationService notifications;
      late UploadManagerService uploadManager;
      late SharedIncomingFile incomingTxt;

      await tester.runAsync(() async {
        db = AppDatabase.forTesting(NativeDatabase.memory());
        await db.initialize();
        db.setActiveUser(1);

        notifications = NotificationService();
        uploadManager = UploadManagerService(
          db: db,
          notifications: notifications,
          apiClient: TrackProApiClient(),
        );

        final stageDir = Directory(p.join(docsDir.path, 'shared_staging', 'b2'))
          ..createSync(recursive: true);
        final sharedFile = File(p.join(stageDir.path, 'shared_guide.txt'));
        await sharedFile.writeAsString(
          'Shared file received from Android Sharesheet.',
          flush: true,
        );

        incomingTxt = SharedIncomingFile(
          id: 'share_item_txt_1',
          batchId: 'b2',
          originalName: 'shared_guide.txt',
          stagedPath: sharedFile.path,
          mimeType: 'text/plain',
          extension: 'TXT',
          category: 'Other',
          sizeBytes: await sharedFile.length(),
          sha256: '',
          receivedAt: DateTime(2026, 12, 24),
        );
      });
      addTearDown(() async {
        notifications.dispose();
        await db.close();
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            vaultSecurityProvider.overrideWithValue(_UnlockedVaultSecurity()),
            notificationServiceProvider.overrideWithValue(notifications),
            uploadManagerProvider.overrideWithValue(uploadManager),
          ],
          child: MaterialApp(
            home: SharedReceiveScreen(initialFiles: [incomingTxt]),
          ),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 80)),
      );
      await tester.pump();

      expect(find.text('shared_guide.txt'), findsOneWidget);
      expect(find.text('Upload (1)'), findsOneWidget);

      // Deselect All shows 0 selected
      await tester.tap(find.text('Deselect All'));
      await tester.pump();
      expect(find.text('Upload (0)'), findsOneWidget);

      // Select All re-selects the shared file
      await tester.tap(find.text('Select All'));
      await tester.pump();
      expect(find.text('Upload (1)'), findsOneWidget);

      // Tap Upload inside runAsync and wait until upload stream commits & closes file handles
      List<DocumentRow> allDocs = const [];
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('share_upload_button')));
        for (var i = 0; i < 60; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
          allDocs = await db.watchDocuments().first;
          if (allDocs.isNotEmpty) {
            await Future<void>.delayed(const Duration(milliseconds: 50));
            break;
          }
        }
      });
      await tester.pump();

      expect(allDocs.map((d) => d.name), contains('shared_guide.txt'));
      expect(find.text('Open'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets(
    '10. Create Folder dialog closes cleanly without controller-disposed error and clicking folder opens & views its contents',
    (WidgetTester tester) async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      await db.initialize();
      db.setActiveUser(1);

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

      // Open Create Folder dialog
      await tester.tap(find.byTooltip('Create folder'));
      await tester.pumpAndSettle();
      expect(find.text('Create Folder'), findsOneWidget);

      // Type folder name and tap Create — full exit animation must complete with zero errors
      await tester.enterText(find.byType(TextFormField).first, 'Certificates');
      await tester.tap(find.widgetWithText(FilledButton, 'Create'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // Folder card appears immediately and is clickable
      expect(find.text('Certificates'), findsOneWidget);

      // Add a document inside that folder and click the folder card to view it
      final createdFolder = (await db.watchFolders().first).single;
      await db.importDocument(
        name: 'degree_certificate.pdf',
        relativePath: 'vault_files/u_1/PDF/degree_certificate.pdf',
        mimeType: 'application/pdf',
        sizeBytes: 1024,
        folderId: createdFolder.id,
        category: 'PDF',
      );
      await db.importDocument(
        name: 'root_only_file.pdf',
        relativePath: 'vault_files/u_1/PDF/root_only_file.pdf',
        mimeType: 'application/pdf',
        sizeBytes: 512,
        category: 'PDF',
      );
      await tester.pumpAndSettle();

      // Click the "Certificates" folder card to enter and view only that folder's files
      await tester.tap(find.text('Certificates'));
      await tester.pumpAndSettle();

      expect(find.text('degree_certificate.pdf'), findsOneWidget);
      expect(find.text('root_only_file.pdf'), findsNothing);
      expect(find.text('Add Files'), findsOneWidget);

      // Verify Immediate Auto-Lock (0 mins) is the default and locks immediately on paused
      final container = ProviderContainer();
      addTearDown(container.dispose);
      expect(container.read(autoLockMinutesProvider), 0);
      expect(AppLockConfiguration.empty.lockSelfOnResume, isTrue);
      expect(AppLockConfiguration.empty.relockImmediately, isTrue);
    },
  );

  test(
    '11. Phone Sync auto-creates and populates real phone album/folder names (Camera Photos, Screenshots, WhatsApp, Downloads, PDFs)',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      await db.initialize();
      db.setActiveUser(1);

      final imgDir = Directory(
        p.join(docsDir.path, 'vault_files', 'u_1', 'Images'),
      )..createSync(recursive: true);
      final pdfDir = Directory(
        p.join(docsDir.path, 'vault_files', 'u_1', 'PDF'),
      )..createSync(recursive: true);

      await File(p.join(imgDir.path, 'IMG_20261224.jpg')).writeAsBytes([1, 2, 3]);
      await File(p.join(imgDir.path, 'Screenshot_20261224.png')).writeAsBytes([4, 5, 6]);
      await File(p.join(imgDir.path, 'IMG-20261224-WA0001.jpg')).writeAsBytes([7, 8, 9]);
      await File(p.join(pdfDir.path, 'statement.pdf')).writeAsBytes([0x25, 0x50, 0x44, 0x46]);

      const channel = MethodChannel('com.privatevault/device_storage');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'scanDeviceDocuments') {
              return [
                {
                  'sourceUri': 'content://media/external/images/media/101',
                  'originalName': 'IMG_20261224.jpg',
                  'storedName': 'IMG_20261224.jpg',
                  'relativePath': 'vault_files/u_1/Images/IMG_20261224.jpg',
                  'mimeType': 'image/jpeg',
                  'category': 'Images',
                  'sourceFolder': 'Camera Photos',
                  'sizeBytes': 3,
                  'modifiedMs': 1700000001000,
                },
                {
                  'sourceUri': 'content://media/external/images/media/102',
                  'originalName': 'Screenshot_20261224.png',
                  'storedName': 'Screenshot_20261224.png',
                  'relativePath':
                      'vault_files/u_1/Images/Screenshot_20261224.png',
                  'mimeType': 'image/png',
                  'category': 'Images',
                  'sourceFolder': 'Screenshots',
                  'sizeBytes': 3,
                  'modifiedMs': 1700000002000,
                },
                {
                  'sourceUri': 'content://media/external/images/media/103',
                  'originalName': 'IMG-20261224-WA0001.jpg',
                  'storedName': 'IMG-20261224-WA0001.jpg',
                  'relativePath':
                      'vault_files/u_1/Images/IMG-20261224-WA0001.jpg',
                  'mimeType': 'image/jpeg',
                  'category': 'Images',
                  'sourceFolder': 'WhatsApp',
                  'sizeBytes': 3,
                  'modifiedMs': 1700000003000,
                },
                {
                  'sourceUri': 'content://media/external/downloads/104',
                  'originalName': 'statement.pdf',
                  'storedName': 'statement.pdf',
                  'relativePath': 'vault_files/u_1/PDF/statement.pdf',
                  'mimeType': 'application/pdf',
                  'category': 'PDF',
                  'sourceFolder': 'Downloads',
                  'sizeBytes': 4,
                  'modifiedMs': 1700000004000,
                },
              ];
            }
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      final synced = await NativeBridgeService().scanAndSyncDeviceDocuments(db);
      expect(synced, 4);

      final folders = await db.watchFolders().first;
      final folderNames = folders.map((f) => f.name).toSet();
      expect(
        folderNames,
        containsAll(['Camera Photos', 'Screenshots', 'WhatsApp', 'Downloads']),
      );

      final folderById = {for (final f in folders) f.id: f.name};
      final docs = await db.watchDocuments().first;
      final docFolders = {
        for (final d in docs) d.name: folderById[d.folderId],
      };
      expect(docFolders['IMG_20261224.jpg'], 'Camera Photos');
      expect(docFolders['Screenshot_20261224.png'], 'Screenshots');
      expect(docFolders['IMG-20261224-WA0001.jpg'], 'WhatsApp');
      expect(docFolders['statement.pdf'], 'Downloads');
    },
  );

  test(
    '12. Google Passwords CSV: parse quoted fields & Android app URIs, import with encryption + dedupe, and export in Google format',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      await db.initialize();
      db.setActiveUser(1);
      final security = _UnlockedVaultSecurity();

      const csv = '\uFEFFname,url,username,password,note\r\n'
          'GitHub,https://github.com/login,dev@mail.com,"p,ass""word1","line1\nline2"\r\n'
          ',android://hash123@com.whatsapp/,+923001234567,WaPass99,\r\n'
          'Bank,https://bank.example,me,Secret1,\r\n';

      final apps = [
        const InstalledAppInfo(
          packageName: 'com.whatsapp',
          appName: 'WhatsApp',
          isSystemApp: false,
        ),
      ];
      final parsed = GooglePasswordsCsvService.parseGoogleCsv(
        csv,
        installedApps: apps,
      );
      expect(parsed, hasLength(3));
      expect(parsed[0].password, 'p,ass"word1');
      expect(parsed[0].note, 'line1\nline2');
      expect(parsed[1].name, 'WhatsApp');
      expect(
        GooglePasswordsCsvService.extractAndroidPackage(parsed[1].url),
        'com.whatsapp',
      );

      const service = GooglePasswordsCsvService();
      final first = await service.importCsvIntoVault(
        csvContent: csv,
        db: db,
        security: security,
        installedApps: apps,
      );
      expect(first.importedCount, 3);
      final again = await service.importCsvIntoVault(
        csvContent: csv,
        db: db,
        security: security,
        installedApps: apps,
      );
      expect(again.importedCount, 0);
      expect(again.skippedDuplicates, 3);

      final exported = await service.exportVaultToGoogleCsv(
        db: db,
        security: security,
      );
      expect(exported.startsWith('name,url,username,password,note'), isTrue);
      final roundTrip = GooglePasswordsCsvService.parseGoogleCsv(exported);
      expect(roundTrip, hasLength(3));
      expect(
        roundTrip.map((r) => r.password),
        containsAll(['p,ass"word1', 'WaPass99', 'Secret1']),
      );
    },
  );
}
