import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdfx/pdfx.dart';

import '../database/app_database.dart';

class ThumbnailService {
  final Map<String, File> _memoryCache = {};
  final Map<String, Future<File?>> _inFlight = {};
  Future<void> _pdfRenderQueue = Future<void>.value();

  String _cacheKey(DocumentRow doc) =>
      '${doc.id}_${doc.sizeBytes}_${doc.updatedAt.millisecondsSinceEpoch}';

  File? peekCached(DocumentRow doc) => _memoryCache[_cacheKey(doc)];

  Future<Directory> _thumbnailDir() async {
    final cacheRoot = await getTemporaryDirectory();
    final dir = Directory(p.join(cacheRoot.path, 'thumbnails'));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  File _resolveVaultFile(Directory docsDir, String relativePath) {
    final segments = relativePath
        .split(RegExp(r'[\\/]+'))
        .where((s) => s.isNotEmpty)
        .toList();
    return File(p.joinAll([docsDir.path, ...segments]));
  }

  Future<File?> getThumbnail(DocumentRow doc) {
    if (!doc.isImage && !doc.isPdf) return Future<File?>.value(null);
    final key = _cacheKey(doc);
    final mem = _memoryCache[key];
    if (mem != null && mem.existsSync()) {
      return Future<File?>.value(mem);
    }
    final existingFuture = _inFlight[key];
    if (existingFuture != null) return existingFuture;

    final future = _generateOrLoad(doc, key);
    _inFlight[key] = future;
    future.whenComplete(() => _inFlight.remove(key));
    return future;
  }

  Future<File?> _generateOrLoad(DocumentRow doc, String key) async {
    try {
      final thumbDir = await _thumbnailDir();
      final thumbFile = File(p.join(thumbDir.path, 'thumb_$key.jpg'));
      if (await thumbFile.exists() && await thumbFile.length() > 0) {
        _evictIfNeeded();
        _memoryCache[key] = thumbFile;
        return thumbFile;
      }

      final docsDir = await getApplicationDocumentsDirectory();
      final sourceFile = _resolveVaultFile(docsDir, doc.relativePath);
      if (!await sourceFile.exists() || await sourceFile.length() == 0) {
        return null;
      }

      Uint8List? renderedBytes;
      if (doc.isPdf) {
        renderedBytes = await _enqueuePdfThumbnail(sourceFile.path);
      } else if (doc.isImage) {
        renderedBytes = await _generateImageThumbnail(sourceFile.path);
      }

      if (renderedBytes == null || renderedBytes.isEmpty) {
        return null;
      }
      await thumbFile.writeAsBytes(renderedBytes, flush: true);
      _evictIfNeeded();
      _memoryCache[key] = thumbFile;
      return thumbFile;
    } catch (_) {
      return null;
    }
  }

  /// Serializes PDF rendering because Android PdfRenderer forbids parallel page opens/renders.
  Future<Uint8List?> _enqueuePdfThumbnail(String filePath) {
    final completer = Completer<Uint8List?>();
    _pdfRenderQueue = _pdfRenderQueue.then((_) async {
      PdfDocument? document;
      PdfPage? page;
      try {
        document = await PdfDocument.openFile(filePath);
        if (document.pagesCount < 1) {
          completer.complete(null);
          return;
        }
        page = await document.getPage(1);
        final scale = 360.0 / (page.width > 0 ? page.width : 360.0);
        final targetWidth = (page.width * scale).clamp(180.0, 540.0);
        final targetHeight = (page.height * scale).clamp(180.0, 760.0);
        final image = await page.render(
          width: targetWidth,
          height: targetHeight,
          format: PdfPageImageFormat.jpeg,
          backgroundColor: '#FFFFFF',
          quality: 82,
        );
        completer.complete(image?.bytes);
      } catch (_) {
        if (!completer.isCompleted) completer.complete(null);
      } finally {
        try {
          await page?.close();
        } catch (_) {}
        try {
          await document?.close();
        } catch (_) {}
      }
    });
    return completer.future;
  }

  Future<Uint8List?> _generateImageThumbnail(String filePath) async {
    final bytes = await File(filePath).readAsBytes();
    if (bytes.isEmpty) return null;
    return Isolate.run<Uint8List?>(() {
      final decoded = img.decodeImage(bytes);
      if (decoded == null) return null;
      final resized = decoded.width >= decoded.height
          ? img.copyResize(
              decoded,
              width: decoded.width > 360 ? 360 : decoded.width,
            )
          : img.copyResize(
              decoded,
              height: decoded.height > 360 ? 360 : decoded.height,
            );
      return Uint8List.fromList(img.encodeJpg(resized, quality: 82));
    });
  }

  void _evictIfNeeded() {
    if (_memoryCache.length > 250) {
      final keysToRemove = _memoryCache.keys.take(60).toList();
      for (final k in keysToRemove) {
        _memoryCache.remove(k);
      }
    }
  }

  Future<int> getThumbnailCacheSizeBytes() async {
    try {
      final dir = await _thumbnailDir();
      if (!await dir.exists()) return 0;
      var total = 0;
      await for (final entity in dir.list(recursive: true, followLinks: false)) {
        if (entity is File) {
          total += await entity.length();
        }
      }
      return total;
    } catch (_) {
      return 0;
    }
  }

  Future<void> clearCache() async {
    _memoryCache.clear();
    try {
      final dir = await _thumbnailDir();
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    } catch (_) {}
  }
}
