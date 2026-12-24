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
    this.sourceFolder,
  });

  factory NativeImportedFile.fromMap(Map<Object?, Object?> map) {
    final originalName = map['originalName'] as String?;
    final storedName = map['storedName'] as String?;
    final relativePath = map['relativePath'] as String?;
    final mimeType = map['mimeType'] as String?;
    final category = map['category'] as String?;
    final sourceFolder = (map['sourceFolder'] as String?)?.trim();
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
      sourceFolder: (sourceFolder != null && sourceFolder.isNotEmpty)
          ? sourceFolder
          : null,
    );
  }

  final String originalName;
  final String storedName;
  final String relativePath;
  final String mimeType;
  final int sizeBytes;
  final String category;
  final String? sourceFolder;
}

class NativeFileImportResult {
  const NativeFileImportResult({
    required this.files,
    required this.errors,
    this.cancelled = false,
  });

  final List<NativeImportedFile> files;
  final List<String> errors;
  final bool cancelled;
}

class NativeFileImportService {
  static const _channel = MethodChannel('com.privatevault/native_file_import');

  Future<NativeFileImportResult> pickAndImportFiles({
    bool allowMultiple = true,
    String userScope = 'u_0',
  }) async {
    final response = await _invokePicker({
      'allowMultiple': allowMultiple,
      'userScope': userScope,
    });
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
    final cancelled = response['cancelled'] == true;
    return NativeFileImportResult(
      files: files,
      errors: errors,
      cancelled: cancelled,
    );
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
    _normalizeAndValidateSegments(imported.relativePath);
    return imported;
  }

  Future<NativeImportedFile?> pickCsvFile({String userScope = 'u_0'}) async {
    final response = await _invokePicker({
      'allowMultiple': false,
      'mode': 'csv',
      'userScope': userScope,
    });
    if (response == null || response['cancelled'] == true) {
      return null;
    }
    final rawErrors = response['errors'];
    final rawFiles = response['files'];
    if ((rawFiles is! List || rawFiles.isEmpty) &&
        rawErrors is List &&
        rawErrors.isNotEmpty) {
      throw FormatException('${rawErrors.first}');
    }
    if (rawFiles is! List || rawFiles.isEmpty || rawFiles.first is! Map) {
      return null;
    }
    final imported = NativeImportedFile.fromMap(
      Map<Object?, Object?>.from(rawFiles.first as Map),
    );
    _normalizeAndValidateSegments(imported.relativePath);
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
    final result = await pickAndImportFiles(
      userScope: database.userStorageScope,
    );
    if (result.cancelled || result.files.isEmpty) {
      return result;
    }
    final directory = await getApplicationDocumentsDirectory();
    final folderCache = <String, int>{};
    for (final imported in result.files) {
      final segments = _normalizeAndValidateSegments(imported.relativePath);
      final normalizedRelativePath = p.posix.joinAll(segments);
      final storedFile = File(p.joinAll([directory.path, ...segments]));
      if (!await storedFile.exists() ||
          await storedFile.length() != imported.sizeBytes) {
        throw FileSystemException(
          'The imported file is not available in internal storage',
          normalizedRelativePath,
        );
      }
      int? effectiveFolderId = folderId;
      if (effectiveFolderId == null &&
          imported.sourceFolder != null &&
          imported.sourceFolder!.isNotEmpty) {
        final key = imported.sourceFolder!.toLowerCase();
        effectiveFolderId =
            folderCache[key] ??
            (folderCache[key] = await database.ensureRootFolder(
              imported.sourceFolder!,
            ));
      }
      await database.importDocument(
        name: imported.storedName,
        originalName: imported.originalName,
        relativePath: normalizedRelativePath,
        mimeType: imported.mimeType,
        sizeBytes: imported.sizeBytes,
        category: imported.category,
        folderId: effectiveFolderId,
      );
    }
    return result;
  }

  List<String> _normalizeAndValidateSegments(String relativePath) {
    if (relativePath.isEmpty ||
        relativePath.startsWith('/') ||
        relativePath.startsWith(r'\') ||
        relativePath.contains(':') ||
        p.isAbsolute(relativePath)) {
      throw const FormatException('Native import returned an unsafe path');
    }
    final segments = relativePath.split(RegExp(r'[\\/]+'));
    if (segments.length < 2 ||
        segments.first != 'vault_files' ||
        segments.any((s) => s.isEmpty || s == '.' || s == '..')) {
      throw const FormatException('Native import returned an unsafe path');
    }
    return segments;
  }
}
