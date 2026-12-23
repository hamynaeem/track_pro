import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/database/app_database.dart';
import '../../core/providers.dart';
import '../../core/share/share_receiver_service.dart';
import '../../core/upload/upload_manager_service.dart';
import '../../core/utils/formatters.dart';
import '../../core/widgets/liquid_glass.dart';
import '../documents/documents_browser_view.dart';
import '../viewer/document_viewer_screen.dart';

enum _ShareItemState { ready, uploading, succeeded, duplicate, failed, cancelled }

class _ShareItemStatus {
  const _ShareItemStatus({
    this.state = _ShareItemState.ready,
    this.progress = 0.0,
    this.uploadedBytes = 0,
    this.documentId,
    this.uploadId,
    this.error,
  });

  final _ShareItemState state;
  final double progress;
  final int uploadedBytes;
  final int? documentId;
  final int? uploadId;
  final String? error;
}

class SharedReceiveScreen extends ConsumerStatefulWidget {
  const SharedReceiveScreen({
    super.key,
    required this.initialFiles,
    this.initialErrors = const [],
  });

  final List<SharedIncomingFile> initialFiles;
  final List<String> initialErrors;

  @override
  ConsumerState<SharedReceiveScreen> createState() =>
      _SharedReceiveScreenState();
}

class _SharedReceiveScreenState extends ConsumerState<SharedReceiveScreen> {
  final List<SharedIncomingFile> _items = <SharedIncomingFile>[];
  final Set<String> _selectedIds = <String>{};
  final Map<String, _ShareItemStatus> _statuses = <String, _ShareItemStatus>{};
  final Set<String> _existingVaultShaSet = <String>{};

  StreamSubscription<SharedIncomingBatch>? _incomingSub;
  bool _uploadingBatch = false;
  bool _batchCancelRequested = false;
  int? _targetFolderId;
  late bool _alsoUploadToCloud = ref.read(cloudUploadEnabledProvider);

  @override
  void initState() {
    super.initState();
    _mergeIncomingFiles(widget.initialFiles);
    _checkExistingDuplicates();

    // Listen for additional incoming share intents while this screen is already open
    _incomingSub = ref
        .read(shareReceiverServiceProvider)
        .onSharedBatchReceived
        .listen((batch) {
          if (!mounted) return;
          _mergeIncomingFiles(batch.files);
          _checkExistingDuplicates();
          if (batch.errors.isNotEmpty) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(batch.errors.first)),
            );
          }
        });

    if (widget.initialErrors.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(widget.initialErrors.first)),
          );
        }
      });
    }
  }

  void _mergeIncomingFiles(List<SharedIncomingFile> incoming) {
    final existingIds = _items.map((e) => e.id).toSet();
    var changed = false;
    for (final file in incoming) {
      if (existingIds.add(file.id)) {
        _items.add(file);
        _selectedIds.add(file.id);
        _statuses[file.id] = const _ShareItemStatus();
        changed = true;
      }
    }
    if (changed && mounted) setState(() {});
  }

  Future<void> _checkExistingDuplicates() async {
    final db = ref.read(databaseProvider);
    await db.initialize();
    for (final item in _items) {
      if (item.sha256.isNotEmpty) {
        final match = await db.findDocumentBySha256(item.sha256);
        if (match != null) {
          _existingVaultShaSet.add(item.sha256);
        }
      }
    }
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _incomingSub?.cancel();
    super.dispose();
  }

  List<SharedIncomingFile> get _uploadableItems => _items.where((item) {
    final st = _statuses[item.id]?.state ?? _ShareItemState.ready;
    return st != _ShareItemState.succeeded && st != _ShareItemState.duplicate;
  }).toList();

  Future<void> _startUpload() async {
    if (_uploadingBatch) return;
    final targets = _items
        .where(
          (item) =>
              _selectedIds.contains(item.id) &&
              _statuses[item.id]?.state != _ShareItemState.succeeded &&
              _statuses[item.id]?.state != _ShareItemState.duplicate,
        )
        .toList();
    if (targets.isEmpty) return;

    setState(() {
      _uploadingBatch = true;
      _batchCancelRequested = false;
    });

    final uploadManager = ref.read(uploadManagerProvider);
    final shareService = ref.read(shareReceiverServiceProvider);
    final committedStagingIds = <String>[];
    var successCount = 0;
    var duplicateCount = 0;
    var failCount = 0;

    for (final item in targets) {
      if (_batchCancelRequested) {
        if (mounted) {
          setState(() {
            _statuses[item.id] = const _ShareItemStatus(
              state: _ShareItemState.cancelled,
              error: 'Cancelled',
            );
          });
        }
        continue;
      }

      if (mounted) {
        setState(() {
          _statuses[item.id] = const _ShareItemStatus(
            state: _ShareItemState.uploading,
            progress: 0.02,
          );
        });
      }

      try {
        final UploadItemOutcome outcome = await uploadManager.uploadFile(
          sourcePath: item.stagedPath,
          originalName: item.originalName,
          mimeType: item.mimeType,
          category: item.category,
          precomputedSha256: item.sha256,
          folderId: _targetFolderId,
          uploadToCloud: _alsoUploadToCloud,
          deleteSourceAfterLocalCommit: true,
          preventDuplicates: true,
          onProgress: (uploaded, total) {
            if (mounted) {
              setState(() {
                _statuses[item.id] = _ShareItemStatus(
                  state: _ShareItemState.uploading,
                  uploadedBytes: uploaded,
                  progress: total > 0
                      ? (uploaded / total).clamp(0.0, 1.0)
                      : 0.0,
                );
              });
            }
          },
        );

        if (outcome.cancelled) {
          if (mounted) {
            setState(() {
              _statuses[item.id] = _ShareItemStatus(
                state: _ShareItemState.cancelled,
                uploadId: outcome.uploadId,
                documentId: outcome.documentId,
                error: 'Upload cancelled',
              );
            });
          }
        } else if (outcome.duplicateSkipped) {
          duplicateCount++;
          committedStagingIds.add(item.id);
          if (mounted) {
            setState(() {
              _statuses[item.id] = _ShareItemStatus(
                state: _ShareItemState.duplicate,
                progress: 1.0,
                uploadedBytes: item.sizeBytes,
                documentId: outcome.documentId,
              );
            });
          }
        } else if (outcome.succeeded) {
          successCount++;
          committedStagingIds.add(item.id);
          if (mounted) {
            setState(() {
              _statuses[item.id] = _ShareItemStatus(
                state: _ShareItemState.succeeded,
                progress: 1.0,
                uploadedBytes: item.sizeBytes,
                uploadId: outcome.uploadId,
                documentId: outcome.documentId,
              );
            });
          }
        } else {
          failCount++;
          // If saved locally before cloud error, remove from share staging queue
          if (outcome.documentId != null) {
            committedStagingIds.add(item.id);
          }
          if (mounted) {
            setState(() {
              _statuses[item.id] = _ShareItemStatus(
                state: _ShareItemState.failed,
                uploadId: outcome.uploadId,
                documentId: outcome.documentId,
                error: outcome.errorMessage ?? 'Upload failed',
              );
            });
          }
        }
      } catch (e) {
        failCount++;
        if (mounted) {
          setState(() {
            _statuses[item.id] = _ShareItemStatus(
              state: _ShareItemState.failed,
              error: '$e',
            );
          });
        }
      }
    }

    if (committedStagingIds.isNotEmpty) {
      await shareService.removePendingSharedFiles(
        committedStagingIds,
        deleteFiles: true,
      );
    }

    // Refresh document lists, storage metrics, and automatic backup immediately
    ref.read(vaultRevisionProvider.notifier).update((v) => v + 1);
    ref.read(storageRefreshRevisionProvider.notifier).update((v) => v + 1);
    if (successCount > 0) {
      await triggerAutoBackupIfEnabled(ref);
    }

    if (mounted) {
      setState(() => _uploadingBatch = false);
      final summaryParts = <String>[
        if (successCount > 0) '$successCount uploaded',
        if (duplicateCount > 0) '$duplicateCount duplicate(s) skipped',
        if (failCount > 0) '$failCount failed',
      ];
      if (summaryParts.isNotEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Share upload: ${summaryParts.join(", ")}')),
        );
      }
    }
  }

  Future<void> _retrySingleItem(SharedIncomingFile item) async {
    final prev = _statuses[item.id];
    if (_uploadingBatch) return;
    setState(() {
      _uploadingBatch = true;
      _statuses[item.id] = const _ShareItemStatus(
        state: _ShareItemState.uploading,
        progress: 0.05,
      );
    });
    try {
      final manager = ref.read(uploadManagerProvider);
      final outcome = (prev?.uploadId != null && prev!.uploadId! > 0)
          ? await manager.retryUpload(
              prev.uploadId!,
              onProgress: (up, tot) {
                if (mounted) {
                  setState(() {
                    _statuses[item.id] = _ShareItemStatus(
                      state: _ShareItemState.uploading,
                      uploadedBytes: up,
                      progress: tot > 0 ? (up / tot).clamp(0.0, 1.0) : 0.0,
                    );
                  });
                }
              },
            )
          : await manager.uploadFile(
              sourcePath: item.stagedPath,
              originalName: item.originalName,
              mimeType: item.mimeType,
              category: item.category,
              precomputedSha256: item.sha256,
              folderId: _targetFolderId,
              uploadToCloud: _alsoUploadToCloud,
              deleteSourceAfterLocalCommit: true,
            );
      if (outcome.succeeded) {
        await ref
            .read(shareReceiverServiceProvider)
            .removePendingSharedFiles([item.id], deleteFiles: true);
        ref.read(vaultRevisionProvider.notifier).update((v) => v + 1);
        ref.read(storageRefreshRevisionProvider.notifier).update((v) => v + 1);
        if (mounted) {
          setState(() {
            _statuses[item.id] = _ShareItemStatus(
              state: _ShareItemState.succeeded,
              progress: 1.0,
              uploadedBytes: item.sizeBytes,
              documentId: outcome.documentId,
            );
          });
        }
      } else {
        if (mounted) {
          setState(() {
            _statuses[item.id] = _ShareItemStatus(
              state: _ShareItemState.failed,
              uploadId: outcome.uploadId,
              documentId: outcome.documentId,
              error: outcome.errorMessage ?? 'Retry failed',
            );
          });
        }
      }
    } finally {
      if (mounted) setState(() => _uploadingBatch = false);
    }
  }

  Future<void> _handleCancelOrClose() async {
    if (_uploadingBatch) {
      _batchCancelRequested = true;
      ref.read(uploadManagerProvider).cancelAllActive();
      return;
    }
    // Discard remaining un-uploaded items from staging so stale files don't linger
    final remainingIds = _uploadableItems.map((e) => e.id).toList();
    if (remainingIds.isNotEmpty) {
      await ref
          .read(shareReceiverServiceProvider)
          .removePendingSharedFiles(remainingIds, deleteFiles: true);
    }
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _openUploadedDocument(int docId) async {
    final doc = await ref.read(databaseProvider).findDocumentById(docId);
    if (doc == null || !mounted) return;
    await openDocumentInViewer(context, ref, doc);
  }

  @override
  Widget build(BuildContext context) {
    final db = ref.watch(databaseProvider);
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;

    final selectableItems = _uploadableItems;
    final selectedUploadable = selectableItems
        .where((i) => _selectedIds.contains(i.id))
        .toList();
    final selectedBytes = selectedUploadable.fold<int>(
      0,
      (sum, item) => sum + item.sizeBytes,
    );
    final allDone = _items.isNotEmpty && selectableItems.isEmpty;

    return PopScope(
      canPop: !_uploadingBatch,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) {
          final remainingIds = _uploadableItems.map((e) => e.id).toList();
          if (remainingIds.isNotEmpty) {
            await ref
                .read(shareReceiverServiceProvider)
                .removePendingSharedFiles(remainingIds, deleteFiles: true);
          }
        }
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            tooltip: _uploadingBatch ? 'Cancel active upload' : 'Close',
            onPressed: _handleCancelOrClose,
            icon: const Icon(Icons.close_rounded),
          ),
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Upload Shared Files'),
              Text(
                allDone
                    ? 'All shared files processed'
                    : '${selectedUploadable.length} of ${selectableItems.length} selected • ${formatBytes(selectedBytes)}',
                style: Theme.of(context).textTheme.labelSmall,
              ),
            ],
          ),
          actions: [
            if (selectableItems.isNotEmpty && !_uploadingBatch) ...[
              TextButton(
                onPressed: () {
                  setState(() {
                    for (final item in selectableItems) {
                      _selectedIds.add(item.id);
                    }
                  });
                },
                child: const Text('Select All'),
              ),
              TextButton(
                onPressed: _selectedIds.isEmpty
                    ? null
                    : () => setState(() => _selectedIds.clear()),
                child: const Text('Deselect All'),
              ),
            ],
          ],
        ),
        body: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: dark
                  ? const [
                      Color(0xFF071326),
                      Color(0xFF0D1830),
                      Color(0xFF070D1D),
                    ]
                  : const [
                      Color(0xFFF7FAFF),
                      Color(0xFFEAF1FF),
                      Color(0xFFF8F9FD),
                    ],
            ),
          ),
          child: SafeArea(
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                  child: LiquidGlassCard(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    borderRadius: 20,
                    child: Column(
                      children: [
                        StreamBuilder<List<FolderRow>>(
                          stream: db.watchFolders(),
                          builder: (_, snap) {
                            final folders = snap.data ?? const <FolderRow>[];
                            return DropdownButtonFormField<int?>(
                              initialValue: _targetFolderId,
                              decoration: const InputDecoration(
                                isDense: true,
                                labelText: 'Destination Folder',
                                prefixIcon: Icon(Icons.folder_outlined),
                              ),
                              items: [
                                const DropdownMenuItem<int?>(
                                  value: null,
                                  child: Text('Vault Root (All Documents)'),
                                ),
                                ...folders.map(
                                  (f) => DropdownMenuItem<int?>(
                                    value: f.id,
                                    child: Text(f.name),
                                  ),
                                ),
                              ],
                              onChanged: _uploadingBatch
                                  ? null
                                  : (v) => setState(() => _targetFolderId = v),
                            );
                          },
                        ),
                        SwitchListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          title: const Text(
                            'Also sync to configured Cloud Server',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          value: _alsoUploadToCloud,
                          onChanged: _uploadingBatch
                              ? null
                              : (v) => setState(() => _alsoUploadToCloud = v),
                        ),
                      ],
                    ),
                  ),
                ),
                Expanded(
                  child: _items.isEmpty
                      ? const Center(child: Text('No shared files queued.'))
                      : ListView.separated(
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                          itemCount: _items.length,
                          separatorBuilder: (_, _) =>
                              const SizedBox(height: 10),
                          itemBuilder: (context, index) {
                            final item = _items[index];
                            final status =
                                _statuses[item.id] ?? const _ShareItemStatus();
                            final isSelected = _selectedIds.contains(item.id);
                            final isDuplicateHint = _existingVaultShaSet
                                .contains(item.sha256);
                            return _SharedFileCard(
                              item: item,
                              status: status,
                              isSelected: isSelected,
                              isDuplicateHint: isDuplicateHint,
                              selectionLocked:
                                  _uploadingBatch ||
                                  status.state == _ShareItemState.succeeded ||
                                  status.state == _ShareItemState.duplicate,
                              onToggleSelected: () {
                                setState(() {
                                  if (isSelected) {
                                    _selectedIds.remove(item.id);
                                  } else {
                                    _selectedIds.add(item.id);
                                  }
                                });
                              },
                              onOpenUploaded: status.documentId == null
                                  ? null
                                  : () => _openUploadedDocument(
                                      status.documentId!,
                                    ),
                              onRetry: status.state == _ShareItemState.failed ||
                                      status.state == _ShareItemState.cancelled
                                  ? () => _retrySingleItem(item)
                                  : null,
                            );
                          },
                        ),
                ),
                // Bottom Upload / Cancel Action Bar
                Container(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                  decoration: BoxDecoration(
                    color: scheme.surface.withValues(alpha: 0.94),
                    border: Border(
                      top: BorderSide(
                        color: scheme.outlineVariant.withValues(alpha: 0.4),
                      ),
                    ),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _handleCancelOrClose,
                          icon: Icon(
                            _uploadingBatch
                                ? Icons.stop_circle_outlined
                                : Icons.close_rounded,
                          ),
                          label: Text(
                            _uploadingBatch
                                ? 'Cancel Upload'
                                : (allDone ? 'Done' : 'Cancel'),
                          ),
                        ),
                      ),
                      if (!allDone) ...[
                        const SizedBox(width: 12),
                        Expanded(
                          flex: 2,
                          child: FilledButton.icon(
                            key: const ValueKey('share_upload_button'),
                            onPressed:
                                (_uploadingBatch || selectedUploadable.isEmpty)
                                ? null
                                : _startUpload,
                            icon: _uploadingBatch
                                ? const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.cloud_upload_rounded),
                            label: Text(
                              _uploadingBatch
                                  ? 'Uploading...'
                                  : 'Upload (${selectedUploadable.length})',
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SharedFileCard extends ConsumerWidget {
  const _SharedFileCard({
    required this.item,
    required this.status,
    required this.isSelected,
    required this.isDuplicateHint,
    required this.selectionLocked,
    required this.onToggleSelected,
    this.onOpenUploaded,
    this.onRetry,
  });

  final SharedIncomingFile item;
  final _ShareItemStatus status;
  final bool isSelected;
  final bool isDuplicateHint;
  final bool selectionLocked;
  final VoidCallback onToggleSelected;
  final VoidCallback? onOpenUploaded;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final shareService = ref.read(shareReceiverServiceProvider);

    return LiquidGlassCard(
      padding: const EdgeInsets.all(12),
      borderRadius: 20,
      onTap: selectionLocked ? onOpenUploaded : onToggleSelected,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Checkbox(
                value:
                    status.state == _ShareItemState.succeeded ||
                        status.state == _ShareItemState.duplicate
                    ? true
                    : isSelected,
                onChanged: selectionLocked ? null : (_) => onToggleSelected(),
              ),
              _StagedFilePreviewBox(item: item, shareService: shareService),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.originalName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 14.5,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: scheme.primaryContainer,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            item.extension,
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w800,
                              color: scheme.onPrimaryContainer,
                            ),
                          ),
                        ),
                        Text(
                          formatBytes(item.sizeBytes),
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        if (isDuplicateHint &&
                            status.state == _ShareItemState.ready)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.amber.withValues(alpha: 0.2),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: const Text(
                              'Already in Vault',
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                                color: Colors.amber,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              _buildTrailingAction(context, scheme),
            ],
          ),
          if (status.state == _ShareItemState.uploading) ...[
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: LinearProgressIndicator(
                value: status.progress,
                minHeight: 6,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Uploading ${(status.progress * 100).round()}% (${formatBytes(status.uploadedBytes)} / ${formatBytes(item.sizeBytes)})',
              style: Theme.of(context).textTheme.labelSmall,
            ),
          ],
          if (status.state == _ShareItemState.failed &&
              status.error != null) ...[
            const SizedBox(height: 8),
            Text(
              status.error!,
              style: TextStyle(
                color: scheme.error,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildTrailingAction(BuildContext context, ColorScheme scheme) {
    return switch (status.state) {
      _ShareItemState.succeeded => FilledButton.tonalIcon(
        onPressed: onOpenUploaded,
        icon: const Icon(Icons.check_circle_rounded, color: Colors.green, size: 18),
        label: const Text('Open'),
      ),
      _ShareItemState.duplicate => OutlinedButton.icon(
        onPressed: onOpenUploaded,
        icon: const Icon(Icons.done_all_rounded, size: 16),
        label: const Text('Saved'),
      ),
      _ShareItemState.failed || _ShareItemState.cancelled =>
        FilledButton.tonalIcon(
          onPressed: onRetry,
          icon: Icon(Icons.refresh_rounded, color: scheme.error, size: 18),
          label: const Text('Retry'),
        ),
      _ShareItemState.uploading => const Padding(
        padding: EdgeInsets.all(8),
        child: SizedBox(
          width: 22,
          height: 22,
          child: CircularProgressIndicator(strokeWidth: 2.2),
        ),
      ),
      _ShareItemState.ready => const SizedBox.shrink(),
    };
  }
}

class _StagedFilePreviewBox extends StatelessWidget {
  const _StagedFilePreviewBox({required this.item, required this.shareService});

  final SharedIncomingFile item;
  final ShareReceiverService shareService;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (!item.isPdf && !item.isImage) {
      return Container(
        width: 58,
        height: 58,
        decoration: BoxDecoration(
          color: scheme.primaryContainer.withValues(alpha: 0.45),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Icon(Icons.description_rounded, color: scheme.primary, size: 28),
      );
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: SizedBox(
        width: 58,
        height: 58,
        child: FutureBuilder<File?>(
          future: shareService.getStagedPreviewThumbnail(item),
          builder: (context, snapshot) {
            final thumb = snapshot.data;
            if (thumb != null && thumb.existsSync()) {
              return Image.file(
                thumb,
                fit: BoxFit.cover,
                cacheWidth: 200,
                errorBuilder: (_, _, _) => _fallback(scheme),
              );
            }
            if (item.isImage && File(item.stagedPath).existsSync()) {
              return Image.file(
                File(item.stagedPath),
                fit: BoxFit.cover,
                cacheWidth: 200,
                errorBuilder: (_, _, _) => _fallback(scheme),
              );
            }
            return _fallback(
              scheme,
              loading: snapshot.connectionState == ConnectionState.waiting,
            );
          },
        ),
      ),
    );
  }

  Widget _fallback(ColorScheme scheme, {bool loading = false}) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: scheme.primaryContainer.withValues(alpha: 0.35),
      ),
      child: Center(
        child: loading
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : Icon(
                item.isPdf
                    ? Icons.picture_as_pdf_rounded
                    : Icons.image_rounded,
                color: scheme.primary,
              ),
      ),
    );
  }
}
