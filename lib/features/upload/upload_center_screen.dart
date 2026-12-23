import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../core/database/app_database.dart';
import '../../core/providers.dart';
import '../../core/utils/formatters.dart';
import '../../core/widgets/liquid_glass.dart';
import '../documents/documents_browser_view.dart';
import '../viewer/document_viewer_screen.dart';

class UploadCenterScreen extends ConsumerStatefulWidget {
  const UploadCenterScreen({super.key});

  @override
  ConsumerState<UploadCenterScreen> createState() => _UploadCenterScreenState();
}

class _UploadCenterScreenState extends ConsumerState<UploadCenterScreen> {
  bool _picking = false;

  String _categoryForExt(String ext) {
    return switch (ext.toLowerCase()) {
      'pdf' => 'PDF',
      'jpg' || 'jpeg' || 'png' || 'webp' || 'gif' || 'bmp' || 'heic' =>
        'Images',
      'doc' || 'docx' || 'odt' || 'rtf' => 'Word',
      'xls' || 'xlsx' || 'ods' || 'csv' => 'Excel',
      'ppt' || 'pptx' || 'odp' => 'PowerPoint',
      _ => 'Other',
    };
  }

  String _mimeForExt(String ext) {
    return switch (ext.toLowerCase()) {
      'pdf' => 'application/pdf',
      'jpg' || 'jpeg' => 'image/jpeg',
      'png' => 'image/png',
      'webp' => 'image/webp',
      'doc' => 'application/msword',
      'docx' =>
        'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
      'xls' => 'application/vnd.ms-excel',
      'xlsx' =>
        'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
      'ppt' => 'application/vnd.ms-powerpoint',
      'pptx' =>
        'application/vnd.openxmlformats-officedocument.presentationml.presentation',
      'txt' => 'text/plain',
      _ => 'application/octet-stream',
    };
  }

  Future<void> _pickAndUploadFiles() async {
    if (_picking) return;
    setState(() => _picking = true);
    List<PlatformFile> picked = const [];
    ref.read(externalActivityCountProvider.notifier).update((v) => v + 1);
    try {
      picked = await FilePicker.pickFiles(allowMultiple: true);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Could not pick files: $e')));
      }
    } finally {
      ref
          .read(externalActivityCountProvider.notifier)
          .update((v) => v > 0 ? v - 1 : 0);
      if (mounted) setState(() => _picking = false);
    }

    if (picked.isEmpty) return;
    final uploadManager = ref.read(uploadManagerProvider);
    final cloudEnabled = ref.read(cloudUploadEnabledProvider);
    var uploaded = 0;
    var duplicates = 0;

    for (final pf in picked) {
      final path = pf.path;
      if (path == null || path.isEmpty) continue;
      final ext = p.extension(pf.name).replaceFirst('.', '');
      final outcome = await uploadManager.uploadFile(
        sourcePath: path,
        originalName: pf.name,
        mimeType: _mimeForExt(ext),
        category: _categoryForExt(ext),
        uploadToCloud: cloudEnabled,
        deleteSourceAfterLocalCommit: false,
      );
      if (outcome.duplicateSkipped) {
        duplicates++;
      } else if (outcome.succeeded) {
        uploaded++;
      }
    }

    ref.read(vaultRevisionProvider.notifier).update((v) => v + 1);
    ref.read(storageRefreshRevisionProvider.notifier).update((v) => v + 1);
    if (uploaded > 0) {
      await triggerAutoBackupIfEnabled(ref);
    }
    if (mounted && (uploaded > 0 || duplicates > 0)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '$uploaded uploaded${duplicates > 0 ? ", $duplicates duplicate(s) prevented" : ""}',
          ),
        ),
      );
    }
  }

  Future<void> _configureCloudDialog() async {
    final api = ref.read(apiClientProvider);
    await api.loadBaseUrl();
    final currentToken = await api.getToken() ?? '';
    if (!mounted) return;

    final urlCtrl = TextEditingController(text: api.baseUrl);
    final tokenCtrl = TextEditingController(text: currentToken);

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('Cloud Upload Endpoint'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'Configure your backend or cloud storage API URL for real-time multipart uploads.',
            ),
            const SizedBox(height: 12),
            TextField(
              controller: urlCtrl,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(
                labelText: 'Server Base URL',
                hintText: 'https://your-server.example.com',
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: tokenCtrl,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'Auth Bearer Token (optional)',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    final newUrl = urlCtrl.text.trim();
    final newToken = tokenCtrl.text.trim();
    urlCtrl.dispose();
    tokenCtrl.dispose();

    if (saved == true && newUrl.isNotEmpty) {
      await api.setBaseUrl(newUrl);
      if (newToken.isNotEmpty) {
        await api.saveToken(newToken);
      } else {
        await api.clearToken();
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Cloud upload endpoint set to $newUrl')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final db = ref.watch(databaseProvider);
    final uploadManager = ref.watch(uploadManagerProvider);
    final cloudEnabled = ref.watch(cloudUploadEnabledProvider);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Upload Manager & History'),
        actions: [
          IconButton(
            tooltip: 'Clear completed history',
            onPressed: () => db.clearCompletedUploadHistory(),
            icon: const Icon(Icons.playlist_remove_rounded),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _picking ? null : _pickAndUploadFiles,
        icon: const Icon(Icons.cloud_upload_rounded),
        label: const Text('Upload Files'),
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
          child: StreamBuilder<List<UploadRecordRow>>(
            stream: db.watchUploadHistory(),
            builder: (context, snapshot) {
              final records = snapshot.data ?? const <UploadRecordRow>[];
              final hasActive = records.any((r) => r.isActive);

              return ListView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
                children: [
                  LiquidGlassCard(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Column(
                      children: [
                        SwitchListTile(
                          secondary: const Icon(Icons.cloud_sync_rounded),
                          title: const Text(
                            'Cloud Backend Upload',
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                          subtitle: Text(
                            cloudEnabled
                                ? 'Uploads save locally AND stream to your cloud server'
                                : 'Local PrivateVault storage mode (offline)',
                          ),
                          value: cloudEnabled,
                          onChanged: (enabled) async {
                            ref
                                .read(cloudUploadEnabledProvider.notifier)
                                .state = enabled;
                            await db.saveAppSetting(
                              'cloudUploadEnabled',
                              '$enabled',
                            );
                          },
                        ),
                        ListTile(
                          dense: true,
                          leading: const Icon(Icons.dns_outlined),
                          title: const Text('Configure Cloud Server URL'),
                          trailing: TextButton(
                            onPressed: _configureCloudDialog,
                            child: const Text('Configure'),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Uploads (${records.length})',
                          style: Theme.of(context).textTheme.titleMedium
                              ?.copyWith(fontWeight: FontWeight.w800),
                        ),
                      ),
                      if (hasActive)
                        TextButton.icon(
                          onPressed: uploadManager.cancelAllActive,
                          icon: Icon(
                            Icons.cancel_outlined,
                            color: scheme.error,
                            size: 18,
                          ),
                          label: Text(
                            'Cancel All',
                            style: TextStyle(color: scheme.error),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  if (records.isEmpty)
                    const LiquidGlassCard(
                      child: Padding(
                        padding: EdgeInsets.symmetric(vertical: 18),
                        child: Column(
                          children: [
                            Icon(Icons.cloud_done_outlined, size: 44),
                            SizedBox(height: 8),
                            Text(
                              'No upload activity yet.\nShare files from Gallery, Google Photos, or File Manager — or tap "Upload Files" below.',
                              textAlign: TextAlign.center,
                            ),
                          ],
                        ),
                      ),
                    )
                  else
                    ...records.map(
                      (rec) => Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: _UploadRecordTile(record: rec),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class _UploadRecordTile extends ConsumerWidget {
  const _UploadRecordTile({required this.record});

  final UploadRecordRow record;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final manager = ref.read(uploadManagerProvider);
    final db = ref.read(databaseProvider);

    final (Color badgeColor, IconData badgeIcon, String badgeLabel) = switch (
      record.status
    ) {
      'completed' => (
        Colors.green,
        Icons.check_circle_rounded,
        record.target == 'local' ? 'Saved Locally' : 'Synced to Cloud',
      ),
      'failed' => (scheme.error, Icons.error_outline_rounded, 'Failed'),
      'cancelled' => (
        Colors.orange,
        Icons.cancel_outlined,
        'Cancelled',
      ),
      _ => (
        scheme.primary,
        Icons.cloud_upload_rounded,
        'Uploading ${(record.progress * 100).round()}%',
      ),
    };

    return LiquidGlassCard(
      padding: const EdgeInsets.all(14),
      borderRadius: 18,
      onTap: record.documentId == null
          ? null
          : () async {
              final doc = await db.findDocumentById(record.documentId!);
              if (doc != null && context.mounted) {
                await openDocumentInViewer(context, ref, doc);
              }
            },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              CircleAvatar(
                backgroundColor: badgeColor.withValues(alpha: 0.14),
                foregroundColor: badgeColor,
                child: Icon(badgeIcon, size: 20),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      record.fileName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '$badgeLabel • ${formatBytes(record.sizeBytes)} • ${formatDateTimeShort(record.updatedAt)}',
                      style: Theme.of(context).textTheme.labelSmall,
                    ),
                  ],
                ),
              ),
              if (record.isActive)
                IconButton(
                  tooltip: 'Cancel upload',
                  onPressed: () => manager.cancelUpload(record.id),
                  icon: Icon(Icons.close_rounded, color: scheme.error),
                )
              else if (record.canRetry)
                FilledButton.tonalIcon(
                  onPressed: () async {
                    final outcome = await manager.retryUpload(record.id);
                    ref
                        .read(vaultRevisionProvider.notifier)
                        .update((v) => v + 1);
                    ref
                        .read(storageRefreshRevisionProvider.notifier)
                        .update((v) => v + 1);
                    if (context.mounted && !outcome.succeeded) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            outcome.errorMessage ?? 'Retry failed',
                          ),
                        ),
                      );
                    }
                  },
                  icon: const Icon(Icons.refresh_rounded, size: 16),
                  label: const Text('Retry'),
                )
              else if (record.documentId != null)
                TextButton(
                  onPressed: () async {
                    final doc = await db.findDocumentById(record.documentId!);
                    if (doc != null && context.mounted) {
                      await openDocumentInViewer(context, ref, doc);
                    }
                  },
                  child: const Text('Open'),
                ),
            ],
          ),
          if (record.isActive) ...[
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: LinearProgressIndicator(
                value: record.progress,
                minHeight: 6,
              ),
            ),
          ],
          if (record.errorMessage != null &&
              record.errorMessage!.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              record.errorMessage!,
              style: TextStyle(
                color: scheme.error,
                fontSize: 12,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
