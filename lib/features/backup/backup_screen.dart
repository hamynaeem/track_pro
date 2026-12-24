import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/backup/backup_service.dart';
import '../../core/database/app_database.dart';
import '../../core/notifications/notification_service.dart';
import '../../core/providers.dart';
import '../../core/services/native_file_import_service.dart';
import '../../core/utils/formatters.dart';
import '../../core/widgets/document_thumbnail.dart';
import '../../core/widgets/liquid_glass.dart';

class BackupScreen extends ConsumerStatefulWidget {
  const BackupScreen({
    super.key,
    this.initialSelectedDocumentIds,
    this.openRestoreOnStart = false,
  });

  final Set<int>? initialSelectedDocumentIds;
  final bool openRestoreOnStart;

  @override
  ConsumerState<BackupScreen> createState() => _BackupScreenState();
}

class _BackupScreenState extends ConsumerState<BackupScreen> {
  final Set<int> _selectedDocIds = <int>{};
  bool _initializedSelection = false;
  bool _busy = false;
  double _progress = 0;
  String _stage = '';

  @override
  void initState() {
    super.initState();
    if (widget.openRestoreOnStart) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _pickAndInspectRestore();
      });
    }
  }

  Future<String?> _promptPassword({
    required String title,
    required bool confirm,
  }) async {
    var passVal = '';
    var confirmVal = '';
    String? err;
    final chosen = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (_, setDialogState) => AlertDialog(
          scrollable: true,
          title: Text(title),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                confirm
                    ? 'Protect your exported backup with a password (at least 8 characters).'
                    : 'Enter the password used when this backup was created.',
              ),
              const SizedBox(height: 12),
              TextFormField(
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: 'Backup password',
                  border: OutlineInputBorder(),
                ),
                onChanged: (v) => passVal = v,
              ),
              if (confirm) ...[
                const SizedBox(height: 10),
                TextFormField(
                  obscureText: true,
                  decoration: const InputDecoration(
                    labelText: 'Confirm password',
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (v) => confirmVal = v,
                ),
              ],
              if (err != null) ...[
                const SizedBox(height: 8),
                Text(
                  err!,
                  style: TextStyle(color: Theme.of(ctx).colorScheme.error),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                if (passVal.length < 8 && confirm) {
                  setDialogState(
                    () => err = 'Use at least 8 characters for backup password',
                  );
                  return;
                }
                if (confirm && passVal != confirmVal) {
                  setDialogState(() => err = 'Passwords do not match');
                  return;
                }
                Navigator.pop(ctx, passVal);
              },
              child: const Text('Continue'),
            ),
          ],
        ),
      ),
    );
    return chosen;
  }

  Future<void> _ensureVaultUnlocked() async {
    final security = ref.read(vaultSecurityProvider);
    if (!security.isUnlocked) {
      if (!await security.hasPin()) {
        await security.createPin('123456');
      } else {
        await security.unlockWithDeviceKey();
      }
    }
  }

  Future<void> _createLocalBackup(List<DocumentRow> allDocs) async {
    if (_busy) return;
    await _ensureVaultUnlocked();
    final isSubset = _selectedDocIds.length < allDocs.length;
    final targetCount = isSubset ? _selectedDocIds.length : allDocs.length;
    final notifications = ref.read(notificationServiceProvider);
    var lastNotifiedPct = 0;
    setState(() {
      _busy = true;
      _progress = 0.02;
      _stage = 'Starting local backup...';
    });
    unawaited(
      notifications.notifyBackupStarted(
        description: 'Encrypting $targetCount file(s) and vault settings...',
      ),
    );
    try {
      final record = await ref
          .read(backupServiceProvider)
          .createAndSaveLocalBackup(
            selectedDocumentIds: isSubset
                ? Set<int>.from(_selectedDocIds)
                : null,
            onProgress: (p, stage) {
              if (mounted) {
                setState(() {
                  _progress = p;
                  _stage = stage;
                });
              }
              final pct = (p * 100).round().clamp(1, 99);
              if (pct - lastNotifiedPct >= 15) {
                lastNotifiedPct = pct;
                unawaited(
                  notifications.notifyBackupProgress(
                    percent: pct,
                    stage: stage,
                  ),
                );
              }
            },
          );
      ref.read(storageRefreshRevisionProvider.notifier).update((v) => v + 1);
      unawaited(
        notifications.notifyBackupCompleted(
          fileName: record.fileName,
          description:
              '${record.itemCount} file(s) • ${formatBytes(record.sizeBytes)}',
        ),
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Backup created (${record.itemCount} files, ${formatBytes(record.sizeBytes)})',
            ),
          ),
        );
      }
    } catch (e) {
      unawaited(notifications.notifyBackupFailed(error: '$e'));
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Local backup failed: $e')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _exportCloudOrDeviceBackup(List<DocumentRow> allDocs) async {
    if (_busy) return;
    await _ensureVaultUnlocked();
    final password = await _promptPassword(
      title: 'Export Encrypted Backup',
      confirm: true,
    );
    if (password == null) return;
    final isSubset = _selectedDocIds.length < allDocs.length;
    final targetCount = isSubset ? _selectedDocIds.length : allDocs.length;
    final notifications = ref.read(notificationServiceProvider);
    var lastNotifiedPct = 0;
    setState(() {
      _busy = true;
      _progress = 0.05;
      _stage = 'Building encrypted archive...';
    });
    unawaited(
      notifications.notifyBackupStarted(
        description:
            'Building encrypted .pvault archive ($targetCount file(s))...',
      ),
    );
    try {
      final service = ref.read(backupServiceProvider);
      final bytes = await service.createArchive(
        password,
        selectedDocumentIds: isSubset ? Set<int>.from(_selectedDocIds) : null,
        onProgress: (p, stage) {
          if (mounted) {
            setState(() {
              _progress = p;
              _stage = stage;
            });
          }
          final pct = (p * 100).round().clamp(1, 99);
          if (pct - lastNotifiedPct >= 15) {
            lastNotifiedPct = pct;
            unawaited(
              notifications.notifyBackupProgress(percent: pct, stage: stage),
            );
          }
        },
      );
      final preview = await service.previewArchive(bytes, password);
      final fileName =
          'trackpro_backup_${DateTime.now().millisecondsSinceEpoch}.pvault';
      ref.read(externalActivityCountProvider.notifier).update((v) => v + 1);
      Uri? savedUri;
      try {
        savedUri = await FilePicker.saveFile(
          dialogTitle: 'Save Backup (Local or Cloud Storage)',
          fileName: fileName,
          bytes: bytes,
        );
      } finally {
        ref
            .read(externalActivityCountProvider.notifier)
            .update((v) => v > 0 ? v - 1 : 0);
      }
      if (savedUri != null) {
        await ref.read(databaseProvider).recordBackup(
              fileName: fileName,
              sizeBytes: bytes.length,
              itemCount: preview.documents,
              successful: true,
            );
        unawaited(
          notifications.notifyBackupCompleted(
            fileName: fileName,
            description:
                'Exported & verified (${preview.documents} file(s), ${formatBytes(bytes.length)})',
          ),
        );
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'Exported & verified backup (${formatBytes(bytes.length)})',
              ),
            ),
          );
        }
      } else {
        unawaited(notifications.cancel(NotificationService.backupProgressId));
      }
    } catch (e) {
      unawaited(notifications.notifyBackupFailed(error: '$e'));
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Export backup failed: $e')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pickAndInspectRestore() async {
    if (_busy) return;
    await _ensureVaultUnlocked();
    NativeImportedFile? picked;
    ref.read(externalActivityCountProvider.notifier).update((v) => v + 1);
    try {
      picked = await NativeFileImportService().pickBackupFile();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not open backup file: $e')),
        );
      }
      return;
    } finally {
      ref
          .read(externalActivityCountProvider.notifier)
          .update((v) => v > 0 ? v - 1 : 0);
    }
    if (picked == null) return;
    final docsDir = await getApplicationDocumentsDirectory();
    final tempFile = resolveVaultFile(docsDir, picked.relativePath);
    Uint8List? bytes;
    try {
      bytes = await tempFile.readAsBytes();
    } finally {
      try {
        if (await tempFile.exists()) await tempFile.delete();
      } catch (_) {}
    }
    if (!mounted) return;
    await _inspectAndRestoreBytes(bytes, picked.originalName);
  }

  Future<void> _inspectAndRestoreBytes(
    Uint8List bytes,
    String sourceLabel,
  ) async {
    await _ensureVaultUnlocked();
    String? password;
    if (BackupService.archiveRequiresPassword(bytes)) {
      password = await _promptPassword(
        title: 'Unlock Backup Archive',
        confirm: false,
      );
      if (password == null) return;
    }

    BackupPreview preview;
    final notifications = ref.read(notificationServiceProvider);
    try {
      preview = await ref
          .read(backupServiceProvider)
          .previewArchive(bytes, password);
    } catch (e) {
      unawaited(
        notifications.notifyRestoreFailed(
          error: 'Backup verification failed ($sourceLabel): $e',
        ),
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Backup verification failed: $e')),
        );
      }
      return;
    }
    if (!mounted) return;

    final selectedIds = preview.manifestItems.map((m) => m.id).toSet();
    var completeReplace = false;

    final confirmed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          return DraggableScrollableSheet(
            expand: false,
            initialChildSize: 0.78,
            maxChildSize: 0.94,
            minChildSize: 0.5,
            builder: (_, scrollController) => Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.verified_rounded, color: Colors.green),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Integrity Verified • $sourceLabel',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Date: ${formatDateTimeShort(preview.createdAt)} • Size: ${formatBytes(preview.archiveSizeBytes)} • ${preview.documents} file(s)',
                    style: Theme.of(ctx).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 10),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Replace all existing vault data'),
                    subtitle: Text(
                      completeReplace
                          ? 'Complete restore: replaces all files, folders & settings'
                          : 'Safe merge restore: restores selected files & handles duplicates safely',
                    ),
                    value: completeReplace,
                    onChanged: (val) => setSheetState(() {
                      completeReplace = val;
                      if (val) {
                        selectedIds.addAll(
                          preview.manifestItems.map((m) => m.id),
                        );
                      }
                    }),
                  ),
                  if (!completeReplace && preview.manifestItems.isNotEmpty)
                    Row(
                      children: [
                        Text(
                          '${selectedIds.length} of ${preview.manifestItems.length} selected',
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        const Spacer(),
                        TextButton(
                          onPressed: () => setSheetState(() {
                            selectedIds.addAll(
                              preview.manifestItems.map((m) => m.id),
                            );
                          }),
                          child: const Text('Select All'),
                        ),
                        TextButton(
                          onPressed: () =>
                              setSheetState(() => selectedIds.clear()),
                          child: const Text('Deselect All'),
                        ),
                      ],
                    ),
                  const Divider(),
                  Expanded(
                    child: preview.manifestItems.isEmpty
                        ? const Center(
                            child: Text('No documents inside this backup.'),
                          )
                        : ListView.builder(
                            controller: scrollController,
                            itemCount: preview.manifestItems.length,
                            itemBuilder: (_, i) {
                              final item = preview.manifestItems[i];
                              final checked = selectedIds.contains(item.id);
                              return CheckboxListTile(
                                value: completeReplace ? true : checked,
                                onChanged: completeReplace
                                    ? null
                                    : (val) => setSheetState(() {
                                        if (val == true) {
                                          selectedIds.add(item.id);
                                        } else {
                                          selectedIds.remove(item.id);
                                        }
                                      }),
                                title: Text(
                                  item.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                subtitle: Text(
                                  '${item.category} • ${formatBytes(item.sizeBytes)}',
                                ),
                              );
                            },
                          ),
                  ),
                  const SizedBox(height: 10),
                  FilledButton.icon(
                    onPressed: (!completeReplace &&
                            preview.manifestItems.isNotEmpty &&
                            selectedIds.isEmpty)
                        ? null
                        : () => Navigator.pop(ctx, true),
                    icon: const Icon(Icons.restore_rounded),
                    label: Text(
                      completeReplace
                          ? 'Restore Complete Backup'
                          : 'Restore ${selectedIds.length} Selected File(s)',
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
    if (confirmed != true) return;

    setState(() {
      _busy = true;
      _progress = 0.1;
      _stage = 'Restoring backup...';
    });
    try {
      final summary = await ref.read(backupServiceProvider).restoreArchive(
            bytes,
            password,
            selectedDocumentIds: completeReplace ? null : selectedIds,
            replaceExisting: completeReplace,
            onProgress: (p, stage) {
              if (mounted) {
                setState(() {
                  _progress = p;
                  _stage = stage;
                });
              }
            },
          );
      ref.read(vaultRevisionProvider.notifier).update((v) => v + 1);
      ref.read(storageRefreshRevisionProvider.notifier).update((v) => v + 1);
      final details = <String>[
        '${summary.restoredFiles} restored',
        if (summary.renamedDuplicates > 0)
          '${summary.renamedDuplicates} renamed to avoid collision',
        if (summary.skippedExactDuplicates > 0)
          '${summary.skippedExactDuplicates} identical duplicate(s) skipped',
      ].join(', ');
      unawaited(
        notifications.notifyRestoreCompleted(
          description: '$sourceLabel • $details',
        ),
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Restore successful ($details)')),
        );
      }
    } catch (e) {
      unawaited(notifications.notifyRestoreFailed(error: '$e'));
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Restore failed: $e')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final db = ref.watch(databaseProvider);
    final autoBackup = ref.watch(autoBackupEnabledProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Backup & Restore'),
        actions: [
          IconButton(
            tooltip: 'Restore from .pvault file',
            onPressed: _busy ? null : _pickAndInspectRestore,
            icon: const Icon(Icons.folder_open_rounded),
          ),
        ],
      ),
      body: SafeArea(
        child: StreamBuilder<List<DocumentRow>>(
          stream: db.watchDocuments(),
          builder: (context, docSnap) {
            final allDocs = docSnap.data ?? const <DocumentRow>[];
            if (!_initializedSelection && docSnap.hasData) {
              _initializedSelection = true;
              if (widget.initialSelectedDocumentIds != null) {
                _selectedDocIds.addAll(widget.initialSelectedDocumentIds!);
              } else {
                _selectedDocIds.addAll(allDocs.map((d) => d.id));
              }
            }
            final selectedBytes = allDocs
                .where((d) => _selectedDocIds.contains(d.id))
                .fold<int>(0, (sum, d) => sum + d.sizeBytes);

            return ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (_busy) ...[
                  LiquidGlassCard(
                    margin: const EdgeInsets.only(bottom: 14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                _stage,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            Text('${(_progress * 100).round()}%'),
                          ],
                        ),
                        const SizedBox(height: 8),
                        LinearProgressIndicator(value: _progress),
                      ],
                    ),
                  ),
                ],
                LiquidGlassCard(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: SwitchListTile(
                    secondary: const Icon(Icons.autorenew_rounded),
                    title: const Text(
                      'Automatic Local Backup',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                    subtitle: const Text(
                      'Automatically back up documents & settings when changes occur',
                    ),
                    value: autoBackup,
                    onChanged: (enabled) async {
                      ref.read(autoBackupEnabledProvider.notifier).state =
                          enabled;
                      await db.saveAppSetting('autoBackupEnabled', '$enabled');
                      if (enabled && allDocs.isNotEmpty) {
                        await _createLocalBackup(allDocs);
                      }
                    },
                  ),
                ),
                const SizedBox(height: 14),
                LiquidGlassCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              'Select Files for Backup',
                              style: Theme.of(context).textTheme.titleMedium
                                  ?.copyWith(fontWeight: FontWeight.w700),
                            ),
                          ),
                          TextButton(
                            onPressed: () => setState(() {
                              _selectedDocIds.addAll(allDocs.map((d) => d.id));
                            }),
                            child: const Text('Select All'),
                          ),
                          TextButton(
                            onPressed: () =>
                                setState(() => _selectedDocIds.clear()),
                            child: const Text('Clear'),
                          ),
                        ],
                      ),
                      Text(
                        '${_selectedDocIds.length} of ${allDocs.length} file(s) selected • ${formatBytes(selectedBytes)} + settings',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      const SizedBox(height: 10),
                      if (allDocs.isNotEmpty)
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxHeight: 240),
                          child: ListView.builder(
                            shrinkWrap: true,
                            itemCount: allDocs.length,
                            itemBuilder: (_, index) {
                              final doc = allDocs[index];
                              final checked = _selectedDocIds.contains(doc.id);
                              return CheckboxListTile(
                                dense: true,
                                contentPadding: EdgeInsets.zero,
                                secondary: DocumentThumbnail(
                                  document: doc,
                                  width: 38,
                                  height: 38,
                                  borderRadius: 8,
                                  showFormatBadge: false,
                                ),
                                title: Text(
                                  doc.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                subtitle: Text(
                                  '${doc.formatLabel} • ${formatBytes(doc.sizeBytes)}',
                                ),
                                value: checked,
                                onChanged: (val) => setState(() {
                                  if (val == true) {
                                    _selectedDocIds.add(doc.id);
                                  } else {
                                    _selectedDocIds.remove(doc.id);
                                  }
                                }),
                              );
                            },
                          ),
                        ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 10,
                        runSpacing: 10,
                        children: [
                          FilledButton.icon(
                            onPressed: _busy
                                ? null
                                : () => _createLocalBackup(allDocs),
                            icon: const Icon(Icons.save_rounded),
                            label: const Text('Create Local Backup'),
                          ),
                          OutlinedButton.icon(
                            onPressed: _busy
                                ? null
                                : () => _exportCloudOrDeviceBackup(allDocs),
                            icon: const Icon(Icons.cloud_upload_outlined),
                            label: const Text('Export to Device / Cloud'),
                          ),
                          FilledButton.tonalIcon(
                            onPressed: _busy ? null : _pickAndInspectRestore,
                            icon: const Icon(Icons.restore_page_outlined),
                            label: const Text('Restore from File'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 18),
                Text(
                  'Saved Backups',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 8),
                StreamBuilder<List<BackupRecordRow>>(
                  stream: db.watchBackupHistory(),
                  builder: (context, histSnap) {
                    final records =
                        histSnap.data ?? const <BackupRecordRow>[];
                    if (records.isEmpty) {
                      return const LiquidGlassCard(
                        child: Text(
                          'No backups recorded yet. Create a manual backup or enable Automatic Backup above.',
                        ),
                      );
                    }
                    return Column(
                      children: records.map((record) {
                        final hasLocalFile =
                            record.filePath != null &&
                            File(record.filePath!).existsSync();
                        return Card(
                          elevation: 0,
                          margin: const EdgeInsets.only(bottom: 8),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
                            side: BorderSide(
                              color: Theme.of(
                                context,
                              ).colorScheme.outlineVariant,
                            ),
                          ),
                          child: ListTile(
                            leading: CircleAvatar(
                              child: Icon(
                                record.isAutomatic
                                    ? Icons.schedule_rounded
                                    : Icons.archive_outlined,
                              ),
                            ),
                            title: Text(
                              record.fileName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            subtitle: Text(
                              '${formatDateTimeShort(record.createdAt)} • ${formatBytes(record.sizeBytes)} • ${record.itemCount} file(s)${record.isAutomatic ? " • Auto" : ""}',
                            ),
                            trailing: IconButton(
                              tooltip: 'Backup actions',
                              icon: const Icon(Icons.more_horiz_rounded),
                              onPressed: () async {
                                final action =
                                    await showModalBottomSheet<String>(
                                      context: context,
                                      showDragHandle: true,
                                      builder: (ctx) => SafeArea(
                                        child: Padding(
                                          padding: const EdgeInsets.fromLTRB(
                                            16,
                                            0,
                                            16,
                                            16,
                                          ),
                                          child: Column(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              if (hasLocalFile)
                                                ListTile(
                                                  shape: RoundedRectangleBorder(
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                          16,
                                                        ),
                                                  ),
                                                  leading: const CircleAvatar(
                                                    child: Icon(
                                                      Icons.restore_rounded,
                                                    ),
                                                  ),
                                                  title: const Text(
                                                    'Inspect & Restore',
                                                    style: TextStyle(
                                                      fontWeight:
                                                          FontWeight.w700,
                                                    ),
                                                  ),
                                                  subtitle: const Text(
                                                    'Verify integrity and restore complete or selected files',
                                                  ),
                                                  onTap: () => Navigator.pop(
                                                    ctx,
                                                    'restore',
                                                  ),
                                                ),
                                              if (hasLocalFile)
                                                ListTile(
                                                  shape: RoundedRectangleBorder(
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                          16,
                                                        ),
                                                  ),
                                                  leading: const CircleAvatar(
                                                    child: Icon(
                                                      Icons.ios_share_rounded,
                                                    ),
                                                  ),
                                                  title: const Text(
                                                    'Share / Save to Cloud',
                                                    style: TextStyle(
                                                      fontWeight:
                                                          FontWeight.w700,
                                                    ),
                                                  ),
                                                  subtitle: const Text(
                                                    'Export encrypted .pvault archive',
                                                  ),
                                                  onTap: () => Navigator.pop(
                                                    ctx,
                                                    'share',
                                                  ),
                                                ),
                                              ListTile(
                                                shape: RoundedRectangleBorder(
                                                  borderRadius:
                                                      BorderRadius.circular(16),
                                                ),
                                                leading: CircleAvatar(
                                                  backgroundColor: Theme.of(
                                                    ctx,
                                                  ).colorScheme.errorContainer,
                                                  foregroundColor: Theme.of(
                                                    ctx,
                                                  ).colorScheme.error,
                                                  child: const Icon(
                                                    Icons
                                                        .delete_outline_rounded,
                                                  ),
                                                ),
                                                title: Text(
                                                  'Delete Backup Record',
                                                  style: TextStyle(
                                                    fontWeight: FontWeight.w700,
                                                    color: Theme.of(
                                                      ctx,
                                                    ).colorScheme.error,
                                                  ),
                                                ),
                                                onTap: () => Navigator.pop(
                                                  ctx,
                                                  'delete',
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    );
                                if (action == 'restore' && hasLocalFile) {
                                  final bytes = await File(
                                    record.filePath!,
                                  ).readAsBytes();
                                  await _inspectAndRestoreBytes(
                                    bytes,
                                    record.fileName,
                                  );
                                } else if (action == 'share' && hasLocalFile) {
                                  ref
                                      .read(
                                        externalActivityCountProvider.notifier,
                                      )
                                      .update((v) => v + 1);
                                  try {
                                    await SharePlus.instance.share(
                                      ShareParams(
                                        files: [XFile(record.filePath!)],
                                        text: record.fileName,
                                      ),
                                    );
                                  } finally {
                                    ref
                                        .read(
                                          externalActivityCountProvider
                                              .notifier,
                                        )
                                        .update((v) => v > 0 ? v - 1 : 0);
                                  }
                                } else if (action == 'delete') {
                                  if (record.filePath != null) {
                                    final f = File(record.filePath!);
                                    if (await f.exists()) await f.delete();
                                  }
                                  await db.deleteBackupRecord(record.id);
                                  ref
                                      .read(
                                        storageRefreshRevisionProvider.notifier,
                                      )
                                      .update((v) => v + 1);
                                }
                              },
                            ),
                          ),
                        );
                      }).toList(),
                    );
                  },
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
