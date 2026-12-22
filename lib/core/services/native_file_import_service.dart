import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../database/app_database.dart';

class NativeImportedFile {
  const NativeImportedFile({
    required this.originalName,
    required this.storedName,
    required this.relativePath,
    required this.mimeType,
    required this.sizeBytes,
    required this.category,
  });

  factory NativeImportedFile.fromMap(Map<Object?, Object?> map) {
    final originalName = map['originalName'] as String?;
    final storedName = map['storedName'] as String?;
    final relativePath = map['relativePath'] as String?;
    final mimeType = map['mimeType'] as String?;
    final category = map['category'] as String?;
    final sizeBytes = map['sizeBytes'];
    if (originalName == null ||
        storedName == null ||
        relativePath == null ||
        mimeType == null ||
        category == null ||
        sizeBytes is! int) {
      throw const FormatException('Native import returned invalid metadata');
    }
    return NativeImportedFile(
      originalName: originalName,
      storedName: storedName,
      relativePath: relativePath,
      mimeType: mimeType,
      sizeBytes: sizeBytes,
      category: category,
    );
  }

  final String originalName;
  final String storedName;
  final String relativePath;
  final String mimeType;
  final int sizeBytes;
  final String category;
}

class NativeFileImportResult {
  const NativeFileImportResult({required this.files, required this.errors});

  final List<NativeImportedFile> files;
  final List<String> errors;
}

class NativeFileImportService {
  static const _channel = MethodChannel('com.privatevault/native_file_import');

  Future<NativeFileImportResult> pickAndImportFiles({
    bool allowMultiple = true,
  }) async {
    final response = await _invokePicker({'allowMultiple': allowMultiple});
    if (response == null) {
      throw const FormatException('Native file picker returned no response');
    }
    final rawFiles = response['files'];
    final rawErrors = response['errors'];
    final files = rawFiles is List
        ? rawFiles
              .whereType<Map>()
              .map(
                (item) => NativeImportedFile.fromMap(
                  Map<Object?, Object?>.from(item),
                ),
              )
              .toList()
        : <NativeImportedFile>[];
    final errors = rawErrors is List
        ? rawErrors.whereType<String>().toList()
        : <String>[];
    return NativeFileImportResult(files: files, errors: errors);
  }

  Future<NativeImportedFile?> pickBackupFile() async {
    final response = await _invokePicker({
      'allowMultiple': false,
      'mode': 'backup',
    });
    final rawFiles = response?['files'];
    if (rawFiles is! List || rawFiles.isEmpty || rawFiles.first is! Map) {
      return null;
    }
    final imported = NativeImportedFile.fromMap(
      Map<Object?, Object?>.from(rawFiles.first as Map),
    );
    _validateRelativePath(imported.relativePath);
    return imported;
  }

  Future<Map<Object?, Object?>?> _invokePicker(
    Map<String, Object> arguments,
  ) async {
    try {
      return await _channel.invokeMethod<Map<Object?, Object?>>(
        'pickAndImportFiles',
        arguments,
      );
    } on MissingPluginException {
      throw StateError(
        'Native file import is not registered in this APK. '
        'Install a freshly rebuilt Android APK instead of using hot reload.',
      );
    } on PlatformException catch (error) {
      final details = error.message?.trim();
      throw StateError(
        'Native file import failed (${error.code})'
        '${details == null || details.isEmpty ? '' : ': $details'}',
      );
    }
  }

  Future<NativeFileImportResult> importIntoDatabase(
    AppDatabase database, {
    int? folderId,
  }) async {
    final result = await pickAndImportFiles();
    final directory = await getApplicationDocumentsDirectory();
    for (final imported in result.files) {
      _validateRelativePath(imported.relativePath);
      final storedFile = File(p.join(directory.path, imported.relativePath));
      if (!await storedFile.exists() ||
          await storedFile.length() != imported.sizeBytes) {
        throw FileSystemException(
          'The imported file is not available in internal storage',
          imported.relativePath,
        );
      }
      await database.importDocument(
        name: imported.storedName,
        originalName: imported.originalName,
        relativePath: imported.relativePath,
        mimeType: imported.mimeType,
        sizeBytes: imported.sizeBytes,
        category: imported.category,
        folderId: folderId,
      );
    }
    return result;
  }

  void _validateRelativePath(String relativePath) {
    if (relativePath.isEmpty ||
        p.isAbsolute(relativePath) ||
        p.split(relativePath).contains('..') ||
        !relativePath.startsWith('vault_files${p.separator}')) {
      throw const FormatException('Native import returned an unsafe path');
    }
  }
}
