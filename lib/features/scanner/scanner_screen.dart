import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../core/providers.dart';

class ScannerScreen extends ConsumerStatefulWidget {
  const ScannerScreen({super.key});

  @override
  ConsumerState<ScannerScreen> createState() => _ScannerScreenState();
}

class _ScannerScreenState extends ConsumerState<ScannerScreen> {
  CameraController? _controller;
  final _pages = <File>[];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    try {
      final cameras = await availableCameras();
      if (cameras.isEmpty) {
        if (mounted) setState(() => _loading = false);
        return;
      }
      _controller = CameraController(cameras.first, ResolutionPreset.high);
      await _controller!.initialize();
    } catch (_) {
      _controller = null;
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
    if (controller == null || !controller.value.isInitialized) return;
    final image = await controller.takePicture();
    setState(() => _pages.add(File(image.path)));
  }

  Future<void> _savePdf() async {
    if (_pages.isEmpty) return;
    final nameController = TextEditingController(text: 'Scanned Document');
    final name = await showDialog<String>(context: context, builder: (_) => AlertDialog(
      title: const Text('Save scan'),
      content: TextField(controller: nameController),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, nameController.text.trim()), child: const Text('Save PDF')),
      ],
    ));
    if (name == null || name.isEmpty) return;

    final dir = await getApplicationDocumentsDirectory();
    final vaultDir = Directory(p.join(dir.path, 'vault_files'));
    await vaultDir.create(recursive: true);
    final output = File(p.join(vaultDir.path, '${DateTime.now().microsecondsSinceEpoch}_$name.pdf'));
    final pdf = pw.Document();
    for (final page in _pages) {
      final bytes = await page.readAsBytes();
      final image = pw.MemoryImage(bytes);
      pdf.addPage(pw.Page(pageFormat: PdfPageFormat.a4, build: (_) => pw.Center(child: pw.Image(image, fit: pw.BoxFit.contain))));
    }
    await output.writeAsBytes(await pdf.save());
    await ref.read(databaseProvider).importDocument(
      name: '$name.pdf',
      relativePath: p.relative(output.path, from: dir.path),
      mimeType: 'application/pdf',
      sizeBytes: await output.length(),
      isScanned: true,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const SafeArea(child: Center(child: CircularProgressIndicator()));
    final controller = _controller;
    if (controller == null) {
      return const SafeArea(child: Center(child: Text('Camera unavailable on this device')));
    }
    return SafeArea(
      child: Column(children: [
        Expanded(child: AspectRatio(aspectRatio: controller.value.aspectRatio, child: CameraPreview(controller))),
        Container(
          padding: const EdgeInsets.all(16),
          child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
            Text('${_pages.length} page(s)', style: Theme.of(context).textTheme.titleMedium),
            FloatingActionButton(onPressed: _capture, child: const Icon(Icons.camera_alt)),
            FilledButton.tonal(onPressed: _pages.isEmpty ? null : _savePdf, child: const Text('Save PDF')),
          ]),
        ),
      ]),
    );
  }
}
