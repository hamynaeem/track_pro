import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/app_database.dart';
import '../providers.dart';
import '../utils/formatters.dart';

class DocumentThumbnail extends ConsumerStatefulWidget {
  const DocumentThumbnail({
    super.key,
    required this.document,
    this.width,
    this.height,
    this.borderRadius = 14,
    this.fit = BoxFit.cover,
    this.showFormatBadge = true,
  });

  final DocumentRow document;
  final double? width;
  final double? height;
  final double borderRadius;
  final BoxFit fit;
  final bool showFormatBadge;

  @override
  ConsumerState<DocumentThumbnail> createState() => _DocumentThumbnailState();
}

class _DocumentThumbnailState extends ConsumerState<DocumentThumbnail> {
  Future<File?>? _thumbFuture;

  @override
  void initState() {
    super.initState();
    _prepare();
  }

  @override
  void didUpdateWidget(covariant DocumentThumbnail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.document.id != widget.document.id ||
        oldWidget.document.sizeBytes != widget.document.sizeBytes ||
        oldWidget.document.updatedAt != widget.document.updatedAt) {
      _prepare();
    }
  }

  void _prepare() {
    final doc = widget.document;
    if (doc.isImage || doc.isPdf) {
      _thumbFuture = ref.read(thumbnailServiceProvider).getThumbnail(doc);
    } else {
      _thumbFuture = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final doc = widget.document;
    final accent = colorForDocument(doc);
    final cached = ref.read(thumbnailServiceProvider).peekCached(doc);

    Widget content;
    if (cached != null && cached.existsSync()) {
      content = _buildImage(cached, accent);
    } else if (_thumbFuture != null) {
      content = FutureBuilder<File?>(
        future: _thumbFuture,
        builder: (context, snapshot) {
          final file = snapshot.data;
          if (file != null) {
            return _buildImage(file, accent);
          }
          return _buildFallbackIcon(context, accent, loading: snapshot.connectionState == ConnectionState.waiting);
        },
      );
    } else {
      content = _buildFallbackIcon(context, accent, loading: false);
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(widget.borderRadius),
      child: SizedBox(
        width: widget.width,
        height: widget.height,
        child: Stack(
          fit: StackFit.expand,
          children: [
            content,
            if (widget.showFormatBadge)
              Positioned(
                right: 6,
                bottom: 6,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.90),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    child: Text(
                      doc.formatLabel,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.3,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildImage(File file, Color accent) {
    return Image.file(
      file,
      fit: widget.fit,
      cacheWidth: 360,
      gaplessPlayback: true,
      errorBuilder: (context, _, _) =>
          _buildFallbackIcon(context, accent, loading: false),
    );
  }

  Widget _buildFallbackIcon(
    BuildContext context,
    Color accent, {
    required bool loading,
  }) {
    final isCompact = (widget.width != null && widget.width! <= 64) ||
        (widget.height != null && widget.height! <= 64);
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            accent.withValues(alpha: 0.18),
            accent.withValues(alpha: 0.08),
          ],
        ),
      ),
      child: Center(
        child: loading && !isCompact
            ? SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: accent,
                ),
              )
            : Icon(
                iconForDocument(widget.document),
                color: accent,
                size: isCompact ? 24 : 38,
              ),
      ),
    );
  }
}
