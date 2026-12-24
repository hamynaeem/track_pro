import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../core/providers.dart';
import 'scanner_image_crop.dart';

class ScannerScreen extends ConsumerStatefulWidget {
  const ScannerScreen({super.key});

  @override
  ConsumerState<ScannerScreen> createState() => _ScannerScreenState();
}

class _ScannerScreenState extends ConsumerState<ScannerScreen> {
  CameraController? _controller;
  final _pages = <File>[];
  bool _loading = true;
  bool _saving = false;
  String? _error;
  int? _folderId;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    try {
      final cameras = await availableCameras();
      if (cameras.isEmpty) {
        if (mounted) {
          setState(() {
            _loading = false;
            _error = 'No camera is available on this device';
          });
        }
        return;
      }
      final camera = cameras.firstWhere(
        (camera) => camera.lensDirection == CameraLensDirection.back,
        orElse: () => cameras.first,
      );
      _controller = CameraController(camera, ResolutionPreset.high);
      await _controller!.initialize();
    } catch (error) {
      _controller = null;
      _error =
          'Camera could not be started. Check camera permission and try again. $error';
    }
    if (mounted) setState(() => _loading = false);
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  Future<void> _capture() async {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized || _saving) {
      return;
    }
    try {
      final image = await controller.takePicture();
      if (mounted) setState(() => _pages.add(File(image.path)));
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not capture page: $error')),
        );
      }
    }
  }

  Future<void> _savePdf() async {
    if (_pages.isEmpty || _saving) return;
    var typedName = 'Scanned Document';
    final name = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        scrollable: true,
        title: const Text('Save scan'),
        content: TextFormField(
          initialValue: typedName,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Document name'),
          onChanged: (v) => typedName = v,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, typedName.trim()),
            child: const Text('Save PDF'),
          ),
        ],
      ),
    );
    if (!mounted || name == null || name.trim().isEmpty) return;
    setState(() => _saving = true);
    var persisted = false;
    try {
      final db = ref.read(databaseProvider);
      final scope = db.userStorageScope;
      final dir = await getApplicationDocumentsDirectory();
      final vaultDir = Directory(
        p.join(dir.path, 'vault_files', scope, 'Scanned'),
      );
      await vaultDir.create(recursive: true);
      final safeName = p
          .basename(name.trim())
          .replaceAll(RegExp(r'[\x00-\x1f]'), '_');
      final outputName =
          '${DateTime.now().microsecondsSinceEpoch}_$safeName.pdf';
      final output = File(p.join(vaultDir.path, outputName));
      final pdf = pw.Document();
      for (final page in _pages) {
        final bytes = autoCropScannedPage(await page.readAsBytes());
        final image = pw.MemoryImage(bytes);
        pdf.addPage(
          pw.Page(
            pageFormat: PdfPageFormat.a4,
            build: (_) =>
                pw.Center(child: pw.Image(image, fit: pw.BoxFit.contain)),
          ),
        );
      }

      await output.writeAsBytes(await pdf.save(), flush: true);
      try {
        await ref
            .read(databaseProvider)
            .importDocument(
              name: '$safeName.pdf',
              originalName: '$safeName.pdf',
              relativePath: p.posix.join(
                'vault_files',
                scope,
                'Scanned',
                p.basename(output.path),
              ),
              mimeType: 'application/pdf',
              sizeBytes: await output.length(),
              category: 'Scanned',
              isScanned: true,
              folderId: _folderId,
            );
      } catch (_) {
        await output.delete();
        rethrow;
      }
      persisted = true;
      ref.read(vaultRevisionProvider.notifier).update((value) => value + 1);
      final capturedPages = List<File>.from(_pages);
      if (mounted) {
        setState(() => _pages.clear());
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Scanned PDF saved to PrivateVault')),
        );
      }
      for (final page in capturedPages) {
        try {
          if (await page.exists()) await page.delete();
        } on FileSystemException catch (error) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  'Scan was saved, but a temporary capture could not be removed: $error',
                ),
              ),
            );
          }
        }
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              persisted
                  ? 'Scan was saved, but cleanup failed: $error'
                  : 'Could not save scan: $error',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _saveImages() async {
    if (_pages.isEmpty || _saving) return;
    var typedName = 'Scanned Document';
    final baseName = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        scrollable: true,
        title: const Text('Save scan pages'),
        content: TextFormField(
          initialValue: typedName,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Document name'),
          onChanged: (v) => typedName = v,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, typedName.trim()),
            child: const Text('Save images'),
          ),
        ],
      ),
    );
    if (!mounted || baseName == null || baseName.trim().isEmpty) return;
    setState(() => _saving = true);
    final savedFiles = <File>[];
    var persisted = false;
    try {
      final db = ref.read(databaseProvider);
      final scope = db.userStorageScope;
      final dir = await getApplicationDocumentsDirectory();
      final vaultDir = Directory(
        p.join(dir.path, 'vault_files', scope, 'Scanned'),
      );
      await vaultDir.create(recursive: true);
      final safeName = p
          .basename(baseName.trim())
          .replaceAll(RegExp(r'[\x00-\x1f]'), '_');
      final timestamp = DateTime.now().microsecondsSinceEpoch;
      for (var index = 0; index < _pages.length; index++) {
        final name = '${timestamp}_${safeName}_${index + 1}.jpg';
        final output = File(p.join(vaultDir.path, name));
        final bytes = autoCropScannedPage(await _pages[index].readAsBytes());
        await output.writeAsBytes(bytes, flush: true);
        savedFiles.add(output);
      }
      await db.transaction(() async {
        for (final file in savedFiles) {
          await db.importDocument(
            name: p.basename(file.path),
            originalName: p.basename(file.path),
            relativePath: p.posix.join(
              'vault_files',
              scope,
              'Scanned',
              p.basename(file.path),
            ),
            mimeType: 'image/jpeg',
            sizeBytes: await file.length(),
            category: 'Scanned',
            isScanned: true,
            folderId: _folderId,
          );
        }
      });
      db.notifyTablesUpdated(const ['documents']);
      persisted = true;
      ref.read(vaultRevisionProvider.notifier).update((value) => value + 1);
      final capturedPages = List<File>.from(_pages);
      if (mounted) {
        setState(() => _pages.clear());
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '${savedFiles.length} scan image(s) saved to PrivateVault',
            ),
          ),
        );
      }
      for (final page in capturedPages) {
        try {
          if (await page.exists()) await page.delete();
        } on FileSystemException catch (error) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  'Scan images were saved, but a temporary capture could not be removed: $error',
                ),
              ),
            );
          }
        }
      }
    } catch (error) {
      if (!persisted) {
        for (final file in savedFiles) {
          if (await file.exists()) await file.delete();
        }
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              persisted
                  ? 'Scan images were saved, but cleanup failed: $error'
                  : 'Could not save scan images: $error',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(
        body: SafeArea(child: Center(child: CircularProgressIndicator())),
      );
    }
    final controller = _controller;
    if (controller == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Document scanner')),
        body: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                _error ?? 'Camera unavailable on this device',
                textAlign: TextAlign.center,
              ),
            ),
          ),
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(title: const Text('Document scanner')),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: Center(
                child: CameraPreview(controller),
              ),
            ),
            StreamBuilder(
              stream: ref.watch(databaseProvider).watchFolders(),
              builder: (_, snapshot) {
                final folders = snapshot.data ?? const [];
                return Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: DropdownButtonFormField<int?>(
                    initialValue: _folderId,
                    decoration: const InputDecoration(
                      labelText: 'Save in folder',
                    ),
                    items: [
                      const DropdownMenuItem<int?>(
                        value: null,
                        child: Text('No folder'),
                      ),
                      ...folders.map(
                        (folder) => DropdownMenuItem<int?>(
                          value: folder.id,
                          child: Text(folder.name),
                        ),
                      ),
                    ],
                    onChanged: (value) => setState(() => _folderId = value),
                  ),
                );
              },
            ),
            Container(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      Text(
                        '${_pages.length} page(s)',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      IconButton(
                        onPressed: _pages.isEmpty || _saving
                            ? null
                            : () async {
                                final last = _pages.removeLast();
                                if (await last.exists()) await last.delete();
                                if (mounted) setState(() {});
                              },
                        tooltip: 'Retake last page',
                        icon: const Icon(Icons.undo),
                      ),
                      FloatingActionButton(
                        onPressed: _saving ? null : _capture,
                        child: const Icon(Icons.camera_alt),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.tonal(
                          onPressed: _pages.isEmpty || _saving
                              ? null
                              : _savePdf,
                          child: Text(_saving ? 'Saving...' : 'Save PDF'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: FilledButton.tonal(
                          onPressed: _pages.isEmpty || _saving
                              ? null
                              : _saveImages,
                          child: const Text('Save images'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
