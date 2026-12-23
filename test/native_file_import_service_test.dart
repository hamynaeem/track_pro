// ignore_for_file: depend_on_referenced_packages
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:track_pro/core/database/app_database.dart';
import 'package:track_pro/core/services/native_file_import_service.dart';

class _FakePathProvider extends Fake
    with MockPlatformInterfaceMixin
    implements PathProviderPlatform {
  _FakePathProvider(this.documentsPath);
  final String documentsPath;

  @override
  Future<String?> getApplicationDocumentsPath() async => documentsPath;
}

class _TestAppDatabase extends AppDatabase {
  _TestAppDatabase() : super.forTesting(NativeDatabase.memory());
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.privatevault/native_file_import');

  late Directory tempDocsDir;
  late PathProviderPlatform originalPathProvider;

  setUp(() async {
    tempDocsDir = await Directory.systemTemp.createTemp('pvault_test_');
    originalPathProvider = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _FakePathProvider(tempDocsDir.path);
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    PathProviderPlatform.instance = originalPathProvider;
    if (await tempDocsDir.exists()) {
      await tempDocsDir.delete(recursive: true);
    }
  });

  test('imports files written to application documents vault_files directory', () async {
    final pdfDir = Directory(p.join(tempDocsDir.path, 'vault_files', 'PDF'));
    await pdfDir.create(recursive: true);
    final pdfBytes = List<int>.filled(128, 0x25);
    final storedPdf = File(p.join(pdfDir.path, 'pdf-sample_0.pdf'));
    await storedPdf.writeAsBytes(pdfBytes, flush: true);

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'pickAndImportFiles');
          return <String, Object?>{
            'cancelled': false,
            'files': <Map<String, Object?>>[
              <String, Object?>{
                'originalName': 'pdf-sample.pdf',
                'storedName': 'pdf-sample_0.pdf',
                'relativePath': 'vault_files/PDF/pdf-sample_0.pdf',
                'mimeType': 'application/pdf',
                'sizeBytes': pdfBytes.length,
                'category': 'PDF',
              },
            ],
            'errors': <String>[],
          };
        });

    final db = _TestAppDatabase();
    addTearDown(db.close);
    await db.initialize();

    final result = await NativeFileImportService().importIntoDatabase(db);
    expect(result.cancelled, isFalse);
    expect(result.files, hasLength(1));

    final docs = await db.watchDocuments().first;
    expect(docs, hasLength(1));
    expect(docs.first.relativePath, 'vault_files/PDF/pdf-sample_0.pdf');
    expect(docs.first.sizeBytes, pdfBytes.length);
  });

  test('rejects unsafe path traversal from native channel', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          return <String, Object?>{
            'cancelled': false,
            'files': <Map<String, Object?>>[
              <String, Object?>{
                'originalName': 'evil.pdf',
                'storedName': 'evil.pdf',
                'relativePath': 'vault_files/../evil.pdf',
                'mimeType': 'application/pdf',
                'sizeBytes': 10,
                'category': 'PDF',
              },
            ],
            'errors': <String>[],
          };
        });

    final db = _TestAppDatabase();
    addTearDown(db.close);
    await db.initialize();

    await expectLater(
      NativeFileImportService().importIntoDatabase(db),
      throwsA(isA<FormatException>()),
    );
  });
}
