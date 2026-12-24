import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdfx/pdfx.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/database/app_database.dart';
import '../../core/providers.dart';
import '../../core/utils/formatters.dart';
import '../../core/widgets/document_thumbnail.dart';

Future<void> openDocumentInViewer(
  BuildContext context,
  WidgetRef ref,
  DocumentRow doc,
) async {
  await ref.read(databaseProvider).recordDocumentOpened(doc.id);
  if (!context.mounted) return;
  await Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => DocumentViewerScreen(document: doc),
    ),
  );
}

Future<void> downloadDocumentsToDevice(
  BuildContext context,
  WidgetRef ref,
  List<DocumentRow> docs,
) async {
  if (docs.isEmpty) return;
  final docsDir = await getApplicationDocumentsDirectory();
  final bridge = ref.read(nativeBridgeProvider);

  if (docs.length == 1) {
    final doc = docs.first;
    final file = resolveVaultFile(docsDir, doc.relativePath);
    if (!await file.exists()) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('File "${doc.name}" is missing on disk')),
        );
      }
      return;
    }
    try {
      final savedLocation = await bridge.saveFileToDeviceDownloads(
        sourcePath: file.path,
        displayName: doc.name,
        mimeType: doc.mimeType,
        docId: doc.id,
      );
      if (savedLocation != null) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Downloaded to $savedLocation')),
          );
        }
        return;
      }
      // Fallback to system SAF save dialog on non-Android platforms
      final Uint8List bytes = await file.readAsBytes();
      ref.read(externalActivityCountProvider.notifier).update((v) => v + 1);
      Uri? uri;
      try {
        uri = await FilePicker.saveFile(
          dialogTitle: 'Save ${doc.name}',
          fileName: doc.name,
          bytes: bytes,
          mimeType: doc.mimeType,
        );
      } finally {
        ref
            .read(externalActivityCountProvider.notifier)
            .update((v) => v > 0 ? v - 1 : 0);
      }
      if (uri != null && context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Saved "${doc.name}"')));
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Download failed: $e')));
      }
    }
    return;
  }

  var savedCount = 0;
  var failedCount = 0;
  for (final doc in docs) {
    final file = resolveVaultFile(docsDir, doc.relativePath);
    if (!await file.exists()) {
      failedCount++;
      continue;
    }
    try {
      final res = await bridge.saveFileToDeviceDownloads(
        sourcePath: file.path,
        displayName: doc.name,
        mimeType: doc.mimeType,
        docId: doc.id,
      );
      if (res != null) {
        savedCount++;
      } else {
        failedCount++;
      }
    } catch (_) {
      failedCount++;
    }
  }
  if (context.mounted) {
    final suffix = failedCount > 0 ? ' ($failedCount failed)' : '';
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Downloaded $savedCount file(s) to Downloads/TrackPro$suffix',
        ),
      ),
    );
  }
}

Future<void> shareDocumentsBulk(
  BuildContext context,
  WidgetRef ref,
  List<DocumentRow> docs,
) async {
  if (docs.isEmpty) return;
  final docsDir = await getApplicationDocumentsDirectory();
  final xFiles = <XFile>[];
  for (final doc in docs) {
    final file = resolveVaultFile(docsDir, doc.relativePath);
    if (await file.exists()) {
      xFiles.add(XFile(file.path, mimeType: doc.mimeType, name: doc.name));
    }
  }
  if (xFiles.isEmpty) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Selected files could not be found')),
      );
    }
    return;
  }
  ref.read(externalActivityCountProvider.notifier).update((v) => v + 1);
  try {
    await SharePlus.instance.share(
      ShareParams(
        files: xFiles,
        text: docs.length == 1
            ? docs.first.name
            : '${xFiles.length} documents from TrackPro Vault',
      ),
    );
  } finally {
    ref
        .read(externalActivityCountProvider.notifier)
        .update((v) => v > 0 ? v - 1 : 0);
  }
}

class DocumentViewerScreen extends ConsumerStatefulWidget {
  const DocumentViewerScreen({super.key, required this.document});

  final DocumentRow document;

  @override
  ConsumerState<DocumentViewerScreen> createState() =>
      _DocumentViewerScreenState();
}

class _DocumentViewerScreenState extends ConsumerState<DocumentViewerScreen> {
  File? _file;
  bool _loading = true;
  String? _error;
  String? _textPreview;
  PdfControllerPinch? _pdfController;
  int _currentPage = 1;
  int _totalPages = 0;
  double _textScale = 15.0;

  @override
  void initState() {
    super.initState();
    _loadDocument();
  }

  Future<void> _loadDocument() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final docsDir = await getApplicationDocumentsDirectory();
      final resolved = resolveVaultFile(docsDir, widget.document.relativePath);
      if (!await resolved.exists()) {
        setState(() {
          _loading = false;
          _error = 'This file is missing from internal storage.';
        });
        return;
      }
      if (await resolved.length() == 0) {
        setState(() {
          _loading = false;
          _error = 'This file is empty (0 bytes) and cannot be previewed.';
        });
        return;
      }

      _file = resolved;
      final doc = widget.document;
      final lower = doc.relativePath.toLowerCase();

      if (doc.isPdf) {
        _pdfController?.dispose();
        _pdfController = PdfControllerPinch(
          document: PdfDocument.openFile(resolved.path),
        );
      } else if (!doc.isImage) {
        if (doc.mimeType.startsWith('text/') ||
            doc.mimeType == 'application/json' ||
            lower.endsWith('.txt') ||
            lower.endsWith('.md') ||
            lower.endsWith('.csv') ||
            lower.endsWith('.json')) {
          _textPreview = await resolved.readAsString();
        } else if (lower.endsWith('.docx') || lower.endsWith('.odt')) {
          _textPreview = await ref
              .read(nativeBridgeProvider)
              .extractOfficeDocumentText(resolved.path);
        }
      }
    } catch (e) {
      _error = 'Could not load preview: $e';
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  void dispose() {
    _pdfController?.dispose();
    super.dispose();
  }

  Future<void> _openExternally() async {
    final file = _file;
    if (file == null) return;
    ref.read(externalActivityCountProvider.notifier).update((v) => v + 1);
    try {
      final result = await OpenFilex.open(
        file.path,
        type: widget.document.mimeType,
      );
      if (result.type != ResultType.done && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'No external app available to open this format (${result.message})',
            ),
          ),
        );
      }
    } finally {
      ref
          .read(externalActivityCountProvider.notifier)
          .update((v) => v > 0 ? v - 1 : 0);
    }
  }

  @override
  Widget build(BuildContext context) {
    final doc = widget.document;
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              doc.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
            Text(
              '${doc.formatLabel} • ${formatBytes(doc.sizeBytes)}',
              style: Theme.of(context).textTheme.labelSmall,
            ),
          ],
        ),
        actions: [
          if (_textPreview != null) ...[
            IconButton(
              tooltip: 'Decrease text size',
              onPressed: () => setState(
                () => _textScale = (_textScale - 2).clamp(11.0, 28.0),
              ),
              icon: const Icon(Icons.text_decrease_rounded),
            ),
            IconButton(
              tooltip: 'Increase text size',
              onPressed: () => setState(
                () => _textScale = (_textScale + 2).clamp(11.0, 28.0),
              ),
              icon: const Icon(Icons.text_increase_rounded),
            ),
          ],
          IconButton(
            tooltip: 'Download to device',
            onPressed: () => downloadDocumentsToDevice(context, ref, [doc]),
            icon: const Icon(Icons.download_rounded),
          ),
          IconButton(
            tooltip: 'Share document',
            onPressed: () => shareDocumentsBulk(context, ref, [doc]),
            icon: const Icon(Icons.share_rounded),
          ),
          if (!doc.isPdf && !doc.isImage)
            IconButton(
              tooltip: 'Open in external app',
              onPressed: _openExternally,
              icon: const Icon(Icons.open_in_new_rounded),
            ),
        ],
      ),
      body: SafeArea(child: _buildBody(context)),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_loading) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: 12),
            Text('Loading document...'),
          ],
        ),
      );
    }
    if (_error != null || _file == null) {
      return _buildErrorState(context, _error ?? 'Unable to open document.');
    }

    final doc = widget.document;
    if (doc.isPdf && _pdfController != null) {
      return Stack(
        children: [
          PdfViewPinch(
            controller: _pdfController!,
            onDocumentLoaded: (loaded) {
              if (mounted) {
                setState(() {
                  _totalPages = loaded.pagesCount;
                  _currentPage = 1;
                });
              }
            },
            onPageChanged: (page) {
              if (mounted) setState(() => _currentPage = page);
            },
            builders: PdfViewPinchBuilders<DefaultBuilderOptions>(
              options: const DefaultBuilderOptions(),
              documentLoaderBuilder: (_) =>
                  const Center(child: CircularProgressIndicator()),
              pageLoaderBuilder: (_) =>
                  const Center(child: CircularProgressIndicator()),
              errorBuilder: (_, error) => _buildErrorState(
                context,
                'Could not render PDF: $error',
              ),
            ),
          ),
          if (_totalPages > 0)
            Positioned(
              bottom: 16,
              left: 0,
              right: 0,
              child: Center(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.70),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 6,
                    ),
                    child: Text(
                      'Page $_currentPage of $_totalPages',
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      );
    }

    if (doc.isImage) {
      return Container(
        color: Colors.black,
        alignment: Alignment.center,
        child: PhotoView(
          imageProvider: FileImage(_file!),
          minScale: PhotoViewComputedScale.contained * 0.8,
          maxScale: PhotoViewComputedScale.covered * 4.0,
          loadingBuilder: (_, _) =>
              const Center(child: CircularProgressIndicator()),
          errorBuilder: (ctx, err, _) =>
              _buildErrorState(ctx, 'Could not decode image: $err'),
        ),
      );
    }

    if (_textPreview != null && _textPreview!.trim().isNotEmpty) {
      return SingleChildScrollView(
        padding: const EdgeInsets.all(18),
        child: SelectableText(
          _textPreview!,
          style: TextStyle(fontSize: _textScale, height: 1.5),
        ),
      );
    }

    // Structured in-app preview summary for legacy Office/ZIP formats
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Card(
            elevation: 0,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(24),
              side: BorderSide(
                color: Theme.of(context).colorScheme.outlineVariant,
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  DocumentThumbnail(
                    document: doc,
                    width: 96,
                    height: 96,
                    borderRadius: 22,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    doc.name,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '${doc.formatLabel} • ${formatBytes(doc.sizeBytes)} • ${formatShortDate(doc.createdAt)}',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 20),
                  FilledButton.icon(
                    onPressed: _openExternally,
                    icon: const Icon(Icons.open_in_new_rounded),
                    label: const Text('Open with Installed Viewer'),
                  ),
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    onPressed: () =>
                        downloadDocumentsToDevice(context, ref, [doc]),
                    icon: const Icon(Icons.download_rounded),
                    label: const Text('Download to Device'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildErrorState(BuildContext context, String message) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.broken_image_outlined, size: 54, color: scheme.error),
            const SizedBox(height: 12),
            Text(
              'Preview Unavailable',
              style: Theme.of(
                context,
              ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 6),
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 16),
            Wrap(
              spacing: 10,
              children: [
                OutlinedButton.icon(
                  onPressed: _loadDocument,
                  icon: const Icon(Icons.refresh_rounded),
                  label: const Text('Retry'),
                ),
                if (_file != null)
                  FilledButton.tonalIcon(
                    onPressed: _openExternally,
                    icon: const Icon(Icons.open_in_new_rounded),
                    label: const Text('Open Externally'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
