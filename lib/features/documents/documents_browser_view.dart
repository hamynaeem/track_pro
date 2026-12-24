import 'dart:convert';
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/database/app_database.dart';
import '../../core/providers.dart';
import '../../core/services/native_bridge_service.dart';
import '../../core/services/native_file_import_service.dart';
import '../../core/utils/formatters.dart';
import '../../core/widgets/document_thumbnail.dart';
import '../../core/widgets/liquid_glass.dart';
import '../backup/backup_screen.dart';
import '../scanner/scanner_screen.dart';
import '../upload/upload_center_screen.dart';
import '../viewer/document_viewer_screen.dart';

enum DocumentSortOption {
  dateNewest('Newest first', Icons.schedule_rounded),
  dateOldest('Oldest first', Icons.history_toggle_off_rounded),
  nameAsc('Name (A–Z)', Icons.sort_by_alpha_rounded),
  nameDesc('Name (Z–A)', Icons.sort_by_alpha_rounded),
  sizeDesc('Size (Largest)', Icons.data_usage_rounded),
  sizeAsc('Size (Smallest)', Icons.compress_rounded);

  const DocumentSortOption(this.label, this.icon);
  final String label;
  final IconData icon;
}

Future<void> importFilesWithDialog(
  BuildContext context,
  WidgetRef ref, {
  int? folderId,
}) async {
  BuildContext? dialogContext;
  void closeProgress() {
    final ctx = dialogContext;
    dialogContext = null;
    if (ctx != null && ctx.mounted) {
      Navigator.of(ctx).pop();
    }
  }

  if (context.mounted) {
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        dialogContext = ctx;
        return const AlertDialog(
          title: Text('Importing files'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              LinearProgressIndicator(),
              SizedBox(height: 12),
              Text('Copying selected files into secure storage...'),
            ],
          ),
        );
      },
    );
  }
  ref.read(externalActivityCountProvider.notifier).update((v) => v + 1);
  try {
    final db = ref.read(databaseProvider);
    final result = await NativeFileImportService().importIntoDatabase(
      db,
      folderId: folderId,
    );
    closeProgress();
    if (result.cancelled) return;
    ref.read(vaultRevisionProvider.notifier).update((v) => v + 1);
    ref.read(storageRefreshRevisionProvider.notifier).update((v) => v + 1);
    await triggerAutoBackupIfEnabled(ref);
    if (context.mounted) {
      final String msg;
      if (result.files.isEmpty && result.errors.isNotEmpty) {
        msg = 'Import failed: ${result.errors.first}';
      } else if (result.errors.isNotEmpty) {
        msg =
            '${result.files.length} imported; ${result.errors.length} failed (${result.errors.first})';
      } else {
        msg = '${result.files.length} file(s) imported successfully';
      }
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    }
  } catch (e) {
    closeProgress();
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Import failed: $e')));
    }
  } finally {
    ref
        .read(externalActivityCountProvider.notifier)
        .update((v) => v > 0 ? v - 1 : 0);
  }
}

Future<void> triggerAutoBackupIfEnabled(WidgetRef ref) async {
  if (!ref.read(autoBackupEnabledProvider)) return;
  final security = ref.read(vaultSecurityProvider);
  if (!security.isUnlocked) return;
  final notifications = ref.read(notificationServiceProvider);
  try {
    await notifications.notifyBackupStarted(
      description: 'Running automatic encrypted vault backup...',
    );
    final record = await ref
        .read(backupServiceProvider)
        .createAndSaveLocalBackup(isAutomatic: true);
    ref.read(storageRefreshRevisionProvider.notifier).update((v) => v + 1);
    await notifications.notifyBackupCompleted(
      fileName: record.fileName,
      description:
          'Automatic backup saved (${record.itemCount} file(s), ${formatBytes(record.sizeBytes)})',
    );
  } catch (e) {
    await notifications.notifyBackupFailed(error: 'Automatic backup failed: $e');
  }
}

Future<void> showCreateFolderDialog(
  BuildContext context,
  WidgetRef ref, {
  int? initialParentId,
}) async {
  final db = ref.read(databaseProvider);
  final folders = await db.watchFolders().first;
  if (!context.mounted) return;
  var typedName = '';
  int? parentId = folders.any((f) => f.id == initialParentId)
      ? initialParentId
      : null;
  String? errorText;

  final submittedName = await showDialog<String>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (_, setDialogState) => AlertDialog(
        scrollable: true,
        title: const Text('Create Folder'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextFormField(
              autofocus: true,
              textInputAction: TextInputAction.done,
              decoration: InputDecoration(
                labelText: 'Folder name',
                hintText: 'e.g. Work, Certificates, Photos',
                errorText: errorText,
                border: const OutlineInputBorder(),
              ),
              onChanged: (val) {
                typedName = val;
                if (errorText != null) {
                  setDialogState(() => errorText = null);
                }
              },
              onFieldSubmitted: (val) {
                final trimmed = val.trim();
                if (trimmed.isEmpty) {
                  setDialogState(() => errorText = 'Please enter a folder name');
                  return;
                }
                Navigator.pop(dialogContext, trimmed);
              },
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<int?>(
              initialValue: parentId,
              decoration: const InputDecoration(
                labelText: 'Parent folder',
                border: OutlineInputBorder(),
              ),
              items: [
                const DropdownMenuItem<int?>(value: null, child: Text('Root')),
                ...folders.map(
                  (f) => DropdownMenuItem<int?>(
                    value: f.id,
                    child: Text(f.name),
                  ),
                ),
              ],
              onChanged: (v) => setDialogState(() => parentId = v),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              final trimmed = typedName.trim();
              if (trimmed.isEmpty) {
                setDialogState(() => errorText = 'Please enter a folder name');
                return;
              }
              Navigator.pop(dialogContext, trimmed);
            },
            child: const Text('Create'),
          ),
        ],
      ),
    ),
  );
  final name = (submittedName ?? '').trim();
  if (name.isEmpty) return;

  if (await db.folderExistsInParent(name, parentId: parentId)) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('A folder with that name already exists')),
      );
    }
    return;
  }
  await db.createFolder(name, parentId: parentId);
  ref.read(vaultRevisionProvider.notifier).update((v) => v + 1);
  if (context.mounted) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('Folder "$name" created')));
  }
}

Future<void> showRenameFolderDialog(
  BuildContext context,
  WidgetRef ref,
  FolderRow folder,
) async {
  var typedName = folder.name;
  String? errorText;
  final newName = await showDialog<String>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (_, setDialogState) => AlertDialog(
        scrollable: true,
        title: const Text('Rename Folder'),
        content: TextFormField(
          initialValue: folder.name,
          autofocus: true,
          decoration: InputDecoration(
            labelText: 'Folder name',
            errorText: errorText,
            border: const OutlineInputBorder(),
          ),
          onChanged: (v) {
            typedName = v;
            if (errorText != null) {
              setDialogState(() => errorText = null);
            }
          },
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              final trimmed = typedName.trim();
              if (trimmed.isEmpty) {
                setDialogState(() => errorText = 'Please enter a folder name');
                return;
              }
              Navigator.pop(dialogContext, trimmed);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    ),
  );
  if (newName == null || newName.trim().isEmpty) return;
  final db = ref.read(databaseProvider);
  if (await db.folderExistsInParent(
    newName,
    parentId: folder.parentId,
    excludeId: folder.id,
  )) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('A folder with that name already exists')),
      );
    }
    return;
  }
  await db.renameFolder(folder.id, newName);
  ref.read(vaultRevisionProvider.notifier).update((v) => v + 1);
}

Future<void> showGalleryAlbumSyncDialog(
  BuildContext context,
  WidgetRef ref,
) async {
  final bridge = ref.read(nativeBridgeProvider);
  await bridge.requestStoragePermissions();
  final albums = await bridge.getGalleryAlbums();
  if (!context.mounted) return;

  final fallbackNames = const [
    'Camera Photos',
    'Screenshots',
    'WhatsApp',
    'Downloads',
    'PDFs',
  ];
  final displayAlbums = albums.isNotEmpty
      ? albums
      : fallbackNames.map((n) => GalleryAlbumInfo(albumName: n, count: 0)).toList();

  final selected = Set<String>.from(ref.read(autoSyncFoldersProvider));
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (_, setDialogState) => AlertDialog(
        scrollable: true,
        title: const Text('Sync Personal Gallery Albums'),
        content: SizedBox(
          width: 360,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                albums.isNotEmpty
                    ? 'Select the albums from your phone gallery to sync:'
                    : 'No gallery albums detected yet. Select albums to sync:',
                style: Theme.of(ctx).textTheme.bodySmall,
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  TextButton(
                    onPressed: () => setDialogState(() {
                      selected.addAll(displayAlbums.map((a) => a.albumName));
                    }),
                    child: const Text('Select All'),
                  ),
                  TextButton(
                    onPressed: () => setDialogState(selected.clear),
                    child: const Text('Clear'),
                  ),
                ],
              ),
              ...displayAlbums.map((album) {
                return CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(album.albumName),
                  subtitle: album.count > 0
                      ? Text('${album.count} photo(s)')
                      : null,
                  value: selected.contains(album.albumName),
                  onChanged: (val) => setDialogState(() {
                    if (val == true) {
                      selected.add(album.albumName);
                    } else {
                      selected.remove(album.albumName);
                    }
                  }),
                );
              }),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton.icon(
            onPressed: selected.isEmpty ? null : () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.sync_rounded, size: 18),
            label: const Text('Sync Selected'),
          ),
        ],
      ),
    ),
  );

  if (confirmed != true || selected.isEmpty) return;

  final db = ref.read(databaseProvider);
  ref.read(autoSyncEnabledProvider.notifier).state = true;
  ref.read(autoSyncFoldersProvider.notifier).state = selected;
  await db.saveAppSetting('autoSyncEnabled', 'true');
  await db.saveAppSetting('autoSyncFolders', jsonEncode(selected.toList()));

  final added = await bridge.scanAndSyncDeviceDocuments(
    db,
    allowedFolders: selected,
  );
  ref.read(vaultRevisionProvider.notifier).update((v) => v + 1);
  ref.read(storageRefreshRevisionProvider.notifier).update((v) => v + 1);
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          added > 0
              ? 'Synced $added file(s) from ${selected.length} selected album(s)'
              : 'Selected albums are already up to date',
        ),
      ),
    );
  }
}

class DocumentsBrowserView extends ConsumerStatefulWidget {
  const DocumentsBrowserView({
    super.key,
    required this.imagesOnly,
    this.includeAllFileTypes = false,
    this.showBackAppBar = false,
    this.initialFolderId,
    this.customTitle,
  });

  final bool imagesOnly;
  final bool includeAllFileTypes;
  final bool showBackAppBar;
  final int? initialFolderId;
  final String? customTitle;

  @override
  ConsumerState<DocumentsBrowserView> createState() =>
      _DocumentsBrowserViewState();
}

class _DocumentsBrowserViewState extends ConsumerState<DocumentsBrowserView> {
  final Set<int> _selectedIds = <int>{};
  final TextEditingController _searchController = TextEditingController();
  bool _selectionMode = false;
  late bool _gridMode = widget.imagesOnly;
  bool _scanningDevice = false;
  String _search = '';
  String _typeFilter = 'All';
  int? _folderId;
  DocumentSortOption _sort = DocumentSortOption.dateNewest;

  @override
  void initState() {
    super.initState();
    _folderId = widget.initialFolderId;
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  List<String> get _filterChips => widget.includeAllFileTypes
      ? const [
          'All',
          'PDF',
          'Image',
          'DOC/DOCX',
          'TXT',
          'Spreadsheet',
          'Presentation',
          'Other',
        ]
      : widget.imagesOnly
      ? const ['All', 'JPEG', 'PNG', 'WEBP', 'Scanned']
      : const [
          'All',
          'PDF',
          'DOC/DOCX',
          'TXT',
          'Spreadsheet',
          'Presentation',
          'Other',
        ];

  bool _matchesFilter(DocumentRow doc) {
    if (!widget.includeAllFileTypes) {
      if (widget.imagesOnly && !doc.isImage) return false;
      if (!widget.imagesOnly && doc.isImage) return false;
    }
    if (_folderId != null && doc.folderId != _folderId) return false;
    if (_search.isNotEmpty &&
        !doc.name.toLowerCase().contains(_search) &&
        !doc.originalName.toLowerCase().contains(_search)) {
      return false;
    }
    if (_typeFilter == 'All') return true;
    final fmt = doc.formatLabel;
    if (_typeFilter == 'Image') return doc.isImage;
    if (widget.imagesOnly && !widget.includeAllFileTypes) {
      if (_typeFilter == 'JPEG') return fmt == 'JPG' || fmt == 'JPEG';
      if (_typeFilter == 'PNG') return fmt == 'PNG';
      if (_typeFilter == 'WEBP') return fmt == 'WEBP';
      if (_typeFilter == 'Scanned') return doc.isScanned;
      return true;
    } else {
      if (_typeFilter == 'PDF') return doc.isPdf;
      if (_typeFilter == 'DOC/DOCX') {
        return fmt == 'DOC' ||
            fmt == 'DOCX' ||
            fmt == 'ODT' ||
            fmt == 'RTF' ||
            doc.mimeType.contains('word');
      }
      if (_typeFilter == 'TXT') {
        return fmt == 'TXT' ||
            fmt == 'MD' ||
            fmt == 'JSON' ||
            doc.mimeType.startsWith('text/');
      }
      if (_typeFilter == 'Spreadsheet') {
        return fmt == 'XLS' ||
            fmt == 'XLSX' ||
            fmt == 'ODS' ||
            fmt == 'CSV' ||
            doc.mimeType.contains('spreadsheet') ||
            doc.mimeType.contains('excel');
      }
      if (_typeFilter == 'Presentation') {
        return fmt == 'PPT' ||
            fmt == 'PPTX' ||
            fmt == 'ODP' ||
            doc.mimeType.contains('presentation') ||
            doc.mimeType.contains('powerpoint');
      }
      if (_typeFilter == 'Other') {
        return !doc.isPdf &&
            fmt != 'DOC' &&
            fmt != 'DOCX' &&
            fmt != 'ODT' &&
            fmt != 'TXT' &&
            fmt != 'XLS' &&
            fmt != 'XLSX' &&
            fmt != 'PPT' &&
            fmt != 'PPTX';
      }
      return true;
    }
  }

  List<DocumentRow> _applySort(List<DocumentRow> items) {
    final sorted = List<DocumentRow>.from(items);
    sorted.sort((a, b) {
      return switch (_sort) {
        DocumentSortOption.dateNewest => b.createdAt.compareTo(a.createdAt),
        DocumentSortOption.dateOldest => a.createdAt.compareTo(b.createdAt),
        DocumentSortOption.nameAsc =>
          a.name.toLowerCase().compareTo(b.name.toLowerCase()),
        DocumentSortOption.nameDesc =>
          b.name.toLowerCase().compareTo(a.name.toLowerCase()),
        DocumentSortOption.sizeDesc => b.sizeBytes.compareTo(a.sizeBytes),
        DocumentSortOption.sizeAsc => a.sizeBytes.compareTo(b.sizeBytes),
      };
    });
    return sorted;
  }

  Future<void> _scanDeviceStorage() async {
    if (_scanningDevice) return;
    if (!ref.read(autoSyncEnabledProvider)) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Phone Sync is turned off. Enable "Phone Photos & PDFs Sync" in Settings and select folders first.',
            ),
          ),
        );
      }
      return;
    }
    setState(() => _scanningDevice = true);
    try {
      final bridge = ref.read(nativeBridgeProvider);
      await bridge.requestStoragePermissions();
      final added = await bridge.scanAndSyncDeviceDocuments(
        ref.read(databaseProvider),
        allowedFolders: ref.read(autoSyncFoldersProvider),
      );
      ref.read(vaultRevisionProvider.notifier).update((v) => v + 1);
      ref.read(storageRefreshRevisionProvider.notifier).update((v) => v + 1);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              added > 0
                  ? 'Discovered and indexed $added new file(s) from device'
                  : 'Device scan complete — list is up to date',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _scanningDevice = false);
    }
  }

  void _toggleItemSelection(int id) {
    setState(() {
      if (_selectedIds.contains(id)) {
        _selectedIds.remove(id);
      } else {
        _selectedIds.add(id);
      }
      _selectionMode = true;
    });
  }

  void _exitSelectionMode() {
    setState(() {
      _selectedIds.clear();
      _selectionMode = false;
    });
  }

  Future<void> _confirmBulkDelete(List<DocumentRow> selectedDocs) async {
    if (selectedDocs.isEmpty) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete ${selectedDocs.length} item(s)?'),
        content: Text(
          selectedDocs.length == 1
              ? 'Permanently delete "${selectedDocs.first.name}"?'
              : 'Permanently delete ${selectedDocs.length} selected files? This action cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    final docsDir = await getApplicationDocumentsDirectory();
    final db = ref.read(databaseProvider);
    await db.deleteDocumentsBulk(selectedDocs.map((d) => d.id));
    for (final doc in selectedDocs) {
      final file = resolveVaultFile(docsDir, doc.relativePath);
      try {
        if (await file.exists()) await file.delete();
      } catch (_) {}
    }
    _exitSelectionMode();
    ref.read(vaultRevisionProvider.notifier).update((v) => v + 1);
    ref.read(storageRefreshRevisionProvider.notifier).update((v) => v + 1);
    await triggerAutoBackupIfEnabled(ref);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Deleted ${selectedDocs.length} item(s)')),
      );
    }
  }

  Future<void> _updateSelected(List<DocumentRow> selectedDocs) async {
    if (selectedDocs.isEmpty) return;
    final db = ref.read(databaseProvider);
    if (selectedDocs.length == 1) {
      final doc = selectedDocs.first;
      final action = await showModalBottomSheet<String>(
        context: context,
        showDragHandle: true,
        builder: (ctx) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.drive_file_rename_outline_rounded),
                title: const Text('Rename file'),
                onTap: () => Navigator.pop(ctx, 'rename'),
              ),
              ListTile(
                leading: const Icon(Icons.drive_file_move_outlined),
                title: const Text('Move to folder'),
                onTap: () => Navigator.pop(ctx, 'move'),
              ),
            ],
          ),
        ),
      );
      if (action == 'rename' && mounted) {
        await _renameSingleDialog(doc);
      } else if (action == 'move' && mounted) {
        await _moveDocsDialog(selectedDocs);
      }
    } else {
      await _moveDocsDialog(selectedDocs);
    }
    await db.initialize();
  }

  Future<void> _renameSingleDialog(DocumentRow doc) async {
    var typedName = doc.name;
    final newName = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('Rename'),
        content: TextFormField(
          initialValue: doc.name,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'File name',
            border: OutlineInputBorder(),
          ),
          onChanged: (v) => typedName = v,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, typedName.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (newName == null || newName.isEmpty) return;
    await ref.read(databaseProvider).renameDocument(doc.id, newName);
    ref.read(vaultRevisionProvider.notifier).update((v) => v + 1);
    _exitSelectionMode();
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Renamed to "$newName"')));
    }
  }

  Future<void> _moveDocsDialog(List<DocumentRow> docs) async {
    final db = ref.read(databaseProvider);
    final folders = await db.watchFolders().first;
    if (!mounted) return;
    final targetFolder = await showDialog<int>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text('Move ${docs.length} item(s) to folder'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, -1),
            child: const Row(
              children: [
                Icon(Icons.folder_off_outlined),
                SizedBox(width: 12),
                Text('Root (No folder)'),
              ],
            ),
          ),
          ...folders.map(
            (f) => SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, f.id),
              child: Row(
                children: [
                  const Icon(Icons.folder_outlined),
                  const SizedBox(width: 12),
                  Expanded(child: Text(f.name)),
                ],
              ),
            ),
          ),
        ],
      ),
    );
    if (targetFolder == null) return;
    await db.moveDocumentsBulk(
      docs.map((d) => d.id),
      targetFolder == -1 ? null : targetFolder,
    );
    ref.read(vaultRevisionProvider.notifier).update((v) => v + 1);
    _exitSelectionMode();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Moved ${docs.length} item(s)')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(vaultRevisionProvider);
    final db = ref.watch(databaseProvider);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final title =
        widget.customTitle ??
        (widget.includeAllFileTypes
            ? 'Folder Files'
            : (widget.imagesOnly ? 'Images' : 'Documents'));

    final content = DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: dark
              ? const [Color(0xFF071326), Color(0xFF0D1830), Color(0xFF070D1D)]
              : const [Color(0xFFF7FAFF), Color(0xFFEAF1FF), Color(0xFFF8F9FD)],
        ),
      ),
      child: SafeArea(
        child: StreamBuilder<List<DocumentRow>>(
          stream: db.watchDocuments(),
          builder: (context, snapshot) {
            final allDocs = snapshot.data ?? const <DocumentRow>[];
            final visibleDocs = _applySort(
              allDocs.where(_matchesFilter).toList(),
            );
            final visibleIdSet = visibleDocs.map((d) => d.id).toSet();
            final selectedDocs = allDocs
                .where((d) => _selectedIds.contains(d.id))
                .toList();
            final allVisibleSelected =
                visibleDocs.isNotEmpty &&
                visibleIdSet.every(_selectedIds.contains);

            return Column(
              children: [
                if (_selectionMode)
                  _buildSelectionTopBar(
                    context,
                    visibleDocs: visibleDocs,
                    allVisibleSelected: allVisibleSelected,
                  )
                else
                  _buildNormalTopBar(context, title),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: LiquidGlassSearchBar(
                          controller: _searchController,
                          hintText: 'Search ${title.toLowerCase()} by name...',
                          onChanged: (val) =>
                              setState(() => _search = val.trim().toLowerCase()),
                        ),
                      ),
                      const SizedBox(width: 8),
                      LiquidGlassIconButton(
                        tooltip: 'Sort by',
                        onPressed: () => _showModernSortSheet(context),
                        icon: const Icon(Icons.tune_rounded, size: 20),
                      ),
                      const SizedBox(width: 6),
                      LiquidGlassIconButton(
                        tooltip: _gridMode
                            ? 'Switch to List view'
                            : 'Switch to Grid view',
                        onPressed: () =>
                            setState(() => _gridMode = !_gridMode),
                        icon: Icon(
                          _gridMode
                              ? Icons.view_agenda_outlined
                              : Icons.grid_view_rounded,
                          size: 20,
                        ),
                      ),
                    ],
                  ),
                ),
                _buildFolderFilterRow(db, allDocs),
                SizedBox(
                  height: 42,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    children: _filterChips
                        .map(
                          (chip) => Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: ChoiceChip(
                              label: Text(chip),
                              selected: _typeFilter == chip,
                              onSelected: (_) =>
                                  setState(() => _typeFilter = chip),
                            ),
                          ),
                        )
                        .toList(),
                  ),
                ),
                if (_scanningDevice) const LinearProgressIndicator(minHeight: 2),
                if (_selectionMode && selectedDocs.isNotEmpty)
                  _buildBulkActionBar(context, selectedDocs),
                Expanded(
                  child: RefreshIndicator(
                    onRefresh: _scanDeviceStorage,
                    child: visibleDocs.isEmpty
                        ? _buildEmptyState(context, title)
                        : _gridMode
                        ? _buildGrid(context, visibleDocs)
                        : _buildList(context, visibleDocs, db),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );

    if (widget.showBackAppBar) {
      return Scaffold(
        appBar: AppBar(title: Text(title)),
        body: content,
      );
    }
    return content;
  }

  Widget _buildNormalTopBar(BuildContext context, String title) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 8, 4),
      child: Row(
        children: [
          if (!widget.showBackAppBar)
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
            )
          else
            const Spacer(),
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: 'Sync phone gallery albums',
            onPressed: () => showGalleryAlbumSyncDialog(context, ref),
            icon: const Icon(Icons.sync_rounded),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: 'Select items',
            onPressed: () => setState(() => _selectionMode = true),
            icon: const Icon(Icons.checklist_rounded),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: 'Auto-scan device storage',
            onPressed: _scanningDevice ? null : _scanDeviceStorage,
            icon: const Icon(Icons.radar_rounded),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: 'Camera scan',
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const ScannerScreen()),
            ),
            icon: const Icon(Icons.document_scanner_outlined),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: 'Create folder',
            onPressed: () => showCreateFolderDialog(
              context,
              ref,
              initialParentId: _folderId,
            ),
            icon: const Icon(Icons.create_new_folder_outlined),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: 'Upload manager',
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const UploadCenterScreen(),
              ),
            ),
            icon: const Icon(Icons.cloud_sync_outlined),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: 'Import files',
            onPressed: () =>
                importFilesWithDialog(context, ref, folderId: _folderId),
            icon: const Icon(Icons.upload_file_rounded),
          ),
        ],
      ),
    );
  }

  Widget _buildSelectionTopBar(
    BuildContext context, {
    required List<DocumentRow> visibleDocs,
    required bool allVisibleSelected,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      decoration: BoxDecoration(
        color: scheme.secondaryContainer,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Row(
        children: [
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: 'Exit selection',
            onPressed: _exitSelectionMode,
            icon: const Icon(Icons.close_rounded),
          ),
          Expanded(
            child: Text(
              '${_selectedIds.length} selected',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(
                context,
              ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
            ),
          ),
          Flexible(
            flex: 2,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextButton(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    onPressed: visibleDocs.isEmpty
                        ? null
                        : () {
                            setState(() {
                              for (final doc in visibleDocs) {
                                _selectedIds.add(doc.id);
                              }
                            });
                          },
                    child: const Text('Select All'),
                  ),
                  if (_selectedIds.isNotEmpty)
                    TextButton(
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      onPressed: () => setState(() => _selectedIds.clear()),
                      child: const Text('Deselect All'),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBulkActionBar(
    BuildContext context,
    List<DocumentRow> selectedDocs,
  ) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 4, 12, 6),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.92),
        borderRadius: BorderRadius.circular(18),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            FilledButton.tonalIcon(
              onPressed: () =>
                  downloadDocumentsToDevice(context, ref, selectedDocs),
              icon: const Icon(Icons.download_rounded, size: 18),
              label: const Text('Download'),
            ),
            const SizedBox(width: 6),
            FilledButton.tonalIcon(
              onPressed: () => _updateSelected(selectedDocs),
              icon: const Icon(Icons.edit_note_rounded, size: 18),
              label: Text(selectedDocs.length == 1 ? 'Update' : 'Move'),
            ),
            const SizedBox(width: 6),
            FilledButton.tonalIcon(
              onPressed: () => shareDocumentsBulk(context, ref, selectedDocs),
              icon: const Icon(Icons.share_rounded, size: 18),
              label: const Text('Share'),
            ),
            const SizedBox(width: 6),
            FilledButton.tonalIcon(
              onPressed: () {
                final ids = selectedDocs.map((d) => d.id).toSet();
                Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) =>
                        BackupScreen(initialSelectedDocumentIds: ids),
                  ),
                );
              },
              icon: const Icon(Icons.backup_outlined, size: 18),
              label: const Text('Backup'),
            ),
            const SizedBox(width: 6),
            FilledButton.tonalIcon(
              onPressed: () {
                Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const BackupScreen(openRestoreOnStart: true),
                  ),
                );
              },
              icon: const Icon(Icons.restore_rounded, size: 18),
              label: const Text('Restore'),
            ),
            const SizedBox(width: 6),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: scheme.error,
                foregroundColor: scheme.onError,
              ),
              onPressed: () => _confirmBulkDelete(selectedDocs),
              icon: const Icon(Icons.delete_outline_rounded, size: 18),
              label: const Text('Delete'),
            ),
          ],
        ),
      ),
    );
  }

  IconData _iconForFolderName(String name) {
    final lower = name.toLowerCase();
    if (lower.contains('camera')) return Icons.camera_alt_rounded;
    if (lower.contains('screenshot')) return Icons.screenshot_rounded;
    if (lower.contains('whatsapp')) return Icons.chat_bubble_rounded;
    if (lower.contains('download')) return Icons.download_for_offline_rounded;
    if (lower.contains('pdf')) return Icons.picture_as_pdf_rounded;
    if (lower.contains('telegram')) return Icons.send_rounded;
    if (lower.contains('instagram') || lower.contains('photo') || lower.contains('picture')) {
      return Icons.photo_album_rounded;
    }
    return Icons.folder_rounded;
  }

  Color? _accentForFolderName(String name, ColorScheme scheme) {
    final lower = name.toLowerCase();
    if (lower.contains('whatsapp')) return const Color(0xFF25D366);
    if (lower.contains('camera')) return const Color(0xFF3B82F6);
    if (lower.contains('screenshot')) return const Color(0xFF8B5CF6);
    if (lower.contains('download')) return const Color(0xFF0EA5E9);
    if (lower.contains('pdf')) return const Color(0xFFEF4444);
    return scheme.primary;
  }

  Widget _buildFolderFilterRow(AppDatabase db, List<DocumentRow> allDocs) {
    return StreamBuilder<List<FolderRow>>(
      stream: db.watchFolders(),
      builder: (context, snapshot) {
        final folders = snapshot.data ?? const <FolderRow>[];
        if (folders.isEmpty) return const SizedBox.shrink();

        // Count total docs and tab-relevant docs per folder
        final totalByFolder = <int, int>{};
        final tabRelevantByFolder = <int, int>{};
        final hasSubfolderSet = <int>{};
        for (final f in folders) {
          if (f.parentId != null) hasSubfolderSet.add(f.parentId!);
        }
        for (final doc in allDocs) {
          final fId = doc.folderId;
          if (fId == null) continue;
          totalByFolder[fId] = (totalByFolder[fId] ?? 0) + 1;
          final relevant = widget.includeAllFileTypes ||
              (widget.imagesOnly ? doc.isImage : !doc.isImage);
          if (relevant) {
            tabRelevantByFolder[fId] = (tabRelevantByFolder[fId] ?? 0) + 1;
          }
        }

        final activeFolder = _folderId == null
            ? null
            : folders.where((f) => f.id == _folderId).firstOrNull;
        final childFolders = folders.where((f) {
          if (f.parentId != _folderId) return false;
          if (widget.includeAllFileTypes) return true;
          final total = totalByFolder[f.id] ?? 0;
          final relevant = tabRelevantByFolder[f.id] ?? 0;
          // Show folder if it contains matching items for this tab, has subfolders, or is newly created (empty)
          return relevant > 0 || total == 0 || hasSubfolderSet.contains(f.id);
        }).toList();

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (activeFolder != null)
              Container(
                margin: const EdgeInsets.fromLTRB(16, 2, 16, 6),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: Theme.of(
                    context,
                  ).colorScheme.primaryContainer.withValues(alpha: 0.55),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Row(
                  children: [
                    if (!widget.showBackAppBar)
                      InkWell(
                        borderRadius: BorderRadius.circular(10),
                        onTap: () =>
                            setState(() => _folderId = activeFolder.parentId),
                        child: const Padding(
                          padding: EdgeInsets.all(4),
                          child: Icon(Icons.arrow_back_rounded, size: 18),
                        ),
                      ),
                    if (!widget.showBackAppBar) const SizedBox(width: 6),
                    Icon(
                      _iconForFolderName(activeFolder.name),
                      size: 18,
                      color: _accentForFolderName(
                        activeFolder.name,
                        Theme.of(context).colorScheme,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        activeFolder.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                    TextButton.icon(
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                      ),
                      onPressed: () => importFilesWithDialog(
                        context,
                        ref,
                        folderId: activeFolder.id,
                      ),
                      icon: const Icon(Icons.add_rounded, size: 16),
                      label: const Text('Add Files'),
                    ),
                    if (!widget.showBackAppBar)
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        tooltip: 'Show all files',
                        onPressed: () => setState(() => _folderId = null),
                        icon: const Icon(Icons.close_rounded, size: 18),
                      ),
                  ],
                ),
              ),
            if (childFolders.isNotEmpty)
              SizedBox(
                height: 54,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
                  itemCount: childFolders.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 8),
                  itemBuilder: (ctx, i) {
                    final f = childFolders[i];
                    final scheme = Theme.of(ctx).colorScheme;
                    final accent = _accentForFolderName(f.name, scheme);
                    final count = widget.includeAllFileTypes
                        ? (totalByFolder[f.id] ?? 0)
                        : (tabRelevantByFolder[f.id] ?? 0);
                    return Material(
                      color: scheme.surfaceContainerHighest.withValues(
                        alpha: 0.72,
                      ),
                      borderRadius: BorderRadius.circular(14),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(14),
                        onTap: () {
                          if (widget.showBackAppBar) {
                            Navigator.of(ctx).push(
                              MaterialPageRoute<void>(
                                builder: (_) => DocumentsBrowserView(
                                  imagesOnly: false,
                                  includeAllFileTypes: true,
                                  showBackAppBar: true,
                                  initialFolderId: f.id,
                                  customTitle: f.name,
                                ),
                              ),
                            );
                          } else {
                            setState(() => _folderId = f.id);
                          }
                        },
                        onLongPress: () => showRenameFolderDialog(ctx, ref, f),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                _iconForFolderName(f.name),
                                size: 20,
                                color: accent,
                              ),
                              const SizedBox(width: 8),
                              Text(
                                f.name,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              if (count > 0) ...[
                                const SizedBox(width: 6),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 1.5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: (accent ?? scheme.primary)
                                        .withValues(alpha: 0.16),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Text(
                                    '$count',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w800,
                                      color: accent,
                                    ),
                                  ),
                                ),
                              ],
                              const SizedBox(width: 4),
                              const Icon(
                                Icons.chevron_right_rounded,
                                size: 16,
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _buildEmptyState(BuildContext context, String title) {
    final inFolder = _folderId != null;
    return ListView(
      padding: const EdgeInsets.all(32),
      children: [
        const SizedBox(height: 48),
        Icon(
          inFolder
              ? Icons.folder_open_rounded
              : widget.imagesOnly
              ? Icons.photo_library_outlined
              : Icons.folder_copy_outlined,
          size: 64,
          color: Theme.of(context).colorScheme.outline,
        ),
        const SizedBox(height: 16),
        Text(
          inFolder ? 'This folder is empty' : 'No ${title.toLowerCase()} found',
          textAlign: TextAlign.center,
          style: Theme.of(
            context,
          ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 8),
        Text(
          inFolder
              ? 'Import files into this folder, create a subfolder, or move existing files here.'
              : 'Scan device storage automatically or import files from your phone.',
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodyMedium,
        ),
        const SizedBox(height: 20),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 12,
          runSpacing: 10,
          children: [
            if (!inFolder)
              FilledButton.icon(
                onPressed: _scanningDevice ? null : _scanDeviceStorage,
                icon: const Icon(Icons.radar_rounded),
                label: const Text('Scan Device'),
              ),
            FilledButton.tonalIcon(
              onPressed: () =>
                  importFilesWithDialog(context, ref, folderId: _folderId),
              icon: const Icon(Icons.upload_file_rounded),
              label: Text(inFolder ? 'Import into Folder' : 'Import Files'),
            ),
            if (inFolder)
              OutlinedButton.icon(
                onPressed: () => showCreateFolderDialog(
                  context,
                  ref,
                  initialParentId: _folderId,
                ),
                icon: const Icon(Icons.create_new_folder_outlined),
                label: const Text('New Subfolder'),
              ),
          ],
        ),
      ],
    );
  }

  Widget _buildList(
    BuildContext context,
    List<DocumentRow> docs,
    AppDatabase db,
  ) {
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 100),
      itemCount: docs.length,
      separatorBuilder: (_, _) => const SizedBox(height: 6),
      itemBuilder: (context, index) {
        final doc = docs[index];
        final isSelected = _selectedIds.contains(doc.id);
        return Card(
          elevation: 0,
          margin: EdgeInsets.zero,
          color: isSelected
              ? Theme.of(
                  context,
                ).colorScheme.primaryContainer.withValues(alpha: 0.45)
              : Theme.of(context).colorScheme.surface.withValues(alpha: 0.78),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(
              color: isSelected
                  ? Theme.of(context).colorScheme.primary
                  : Theme.of(
                      context,
                    ).colorScheme.outlineVariant.withValues(alpha: 0.45),
            ),
          ),
          child: ListTile(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
            ),
            onLongPress: () => _toggleItemSelection(doc.id),
            onTap: () {
              if (_selectionMode) {
                _toggleItemSelection(doc.id);
              } else {
                openDocumentInViewer(context, ref, doc);
              }
            },
            leading: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_selectionMode)
                  Checkbox(
                    value: isSelected,
                    onChanged: (_) => _toggleItemSelection(doc.id),
                  ),
                DocumentThumbnail(
                  document: doc,
                  width: 48,
                  height: 48,
                  borderRadius: 12,
                  showFormatBadge: false,
                ),
              ],
            ),
            title: Text(
              doc.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            subtitle: Text(
              '${doc.formatLabel} • ${formatBytes(doc.sizeBytes)} • ${formatShortDate(doc.createdAt)}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: _selectionMode
                ? null
                : IconButton(
                    tooltip: 'File actions',
                    onPressed: () =>
                        _showModernDocumentActionSheet(context, doc),
                    icon: const Icon(Icons.more_horiz_rounded),
                  ),
          ),
        );
      },
    );
  }

  Widget _buildGrid(BuildContext context, List<DocumentRow> docs) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final cols = constraints.maxWidth >= 900
            ? 4
            : constraints.maxWidth >= 600
            ? 3
            : 2;
        return GridView.builder(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 100),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: cols,
            mainAxisSpacing: 12,
            crossAxisSpacing: 12,
            childAspectRatio: widget.imagesOnly ? 0.88 : 0.82,
          ),
          itemCount: docs.length,
          itemBuilder: (context, index) {
            final doc = docs[index];
            final isSelected = _selectedIds.contains(doc.id);
            final scheme = Theme.of(context).colorScheme;
            return Material(
              color: isSelected
                  ? scheme.primaryContainer.withValues(alpha: 0.55)
                  : scheme.surface.withValues(alpha: 0.84),
              borderRadius: BorderRadius.circular(20),
              child: InkWell(
                borderRadius: BorderRadius.circular(20),
                onLongPress: () => _toggleItemSelection(doc.id),
                onTap: () {
                  if (_selectionMode) {
                    _toggleItemSelection(doc.id);
                  } else {
                    openDocumentInViewer(context, ref, doc);
                  }
                },
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      width: isSelected ? 2 : 1,
                      color: isSelected
                          ? scheme.primary
                          : scheme.outlineVariant.withValues(alpha: 0.45),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            Padding(
                              padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
                              child: DocumentThumbnail(
                                document: doc,
                                borderRadius: 14,
                              ),
                            ),
                            if (_selectionMode)
                              Positioned(
                                top: 6,
                                left: 6,
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: scheme.surface.withValues(
                                      alpha: 0.86,
                                    ),
                                    shape: BoxShape.circle,
                                  ),
                                  child: Checkbox(
                                    value: isSelected,
                                    onChanged: (_) =>
                                        _toggleItemSelection(doc.id),
                                  ),
                                ),
                              )
                            else
                              Positioned(
                                top: 10,
                                right: 10,
                                child: Material(
                                  color: Colors.black.withValues(alpha: 0.48),
                                  shape: const CircleBorder(),
                                  clipBehavior: Clip.antiAlias,
                                  child: InkWell(
                                    onTap: () => _showModernDocumentActionSheet(
                                      context,
                                      doc,
                                    ),
                                    child: const Padding(
                                      padding: EdgeInsets.all(6),
                                      child: Icon(
                                        Icons.more_horiz_rounded,
                                        size: 18,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              doc.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.bodyMedium
                                  ?.copyWith(fontWeight: FontWeight.w700),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '${formatBytes(doc.sizeBytes)} • ${formatShortDate(doc.createdAt)}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.labelSmall,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _showModernSortSheet(BuildContext context) async {
    final chosen = await showModalBottomSheet<DocumentSortOption>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        final scheme = Theme.of(ctx).colorScheme;
        final isDark = Theme.of(ctx).brightness == Brightness.dark;
        return ClipRRect(
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 22, sigmaY: 22),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: (isDark ? const Color(0xFF0E1930) : Colors.white)
                    .withValues(alpha: 0.94),
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(28),
                ),
                border: Border.all(
                  color: scheme.outlineVariant.withValues(alpha: 0.35),
                ),
              ),
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(18, 12, 18, 18),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Center(
                        child: Container(
                          width: 40,
                          height: 4,
                          decoration: BoxDecoration(
                            color: scheme.onSurfaceVariant.withValues(
                              alpha: 0.35,
                            ),
                            borderRadius: BorderRadius.circular(4),
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),
                      Text(
                        'Sort By',
                        style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 10),
                      ...DocumentSortOption.values.map((opt) {
                        final active = _sort == opt;
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Material(
                            color: active
                                ? scheme.primaryContainer.withValues(alpha: 0.7)
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(16),
                            child: ListTile(
                              dense: true,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(16),
                              ),
                              onTap: () => Navigator.pop(ctx, opt),
                              leading: Icon(
                                opt.icon,
                                color: active
                                    ? scheme.primary
                                    : scheme.onSurfaceVariant,
                              ),
                              title: Text(
                                opt.label,
                                style: TextStyle(
                                  fontWeight: active
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                ),
                              ),
                              trailing: active
                                  ? Icon(
                                      Icons.check_circle_rounded,
                                      color: scheme.primary,
                                    )
                                  : null,
                            ),
                          ),
                        );
                      }),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
    if (chosen != null && mounted) {
      setState(() => _sort = chosen);
    }
  }

  Future<void> _showModernDocumentActionSheet(
    BuildContext context,
    DocumentRow doc,
  ) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        final theme = Theme.of(ctx);
        final scheme = theme.colorScheme;
        final isDark = theme.brightness == Brightness.dark;
        final accent = colorForDocument(doc);

        return ClipRRect(
          borderRadius: const BorderRadius.vertical(top: Radius.circular(30)),
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: (isDark ? const Color(0xFF0D172E) : Colors.white)
                    .withValues(alpha: 0.94),
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(30),
                ),
                border: Border.all(
                  color: scheme.onSurface.withValues(
                    alpha: isDark ? 0.14 : 0.08,
                  ),
                ),
              ),
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(18, 12, 18, 20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Center(
                        child: Container(
                          width: 42,
                          height: 4,
                          decoration: BoxDecoration(
                            color: scheme.onSurfaceVariant.withValues(
                              alpha: 0.35,
                            ),
                            borderRadius: BorderRadius.circular(4),
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      // File preview header card
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerHighest.withValues(
                            alpha: isDark ? 0.38 : 0.65,
                          ),
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                            color: scheme.outlineVariant.withValues(
                              alpha: 0.35,
                            ),
                          ),
                        ),
                        child: Row(
                          children: [
                            DocumentThumbnail(
                              document: doc,
                              width: 54,
                              height: 54,
                              borderRadius: 14,
                              showFormatBadge: false,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    doc.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.titleMedium
                                        ?.copyWith(fontWeight: FontWeight.w800),
                                  ),
                                  const SizedBox(height: 4),
                                  Row(
                                    children: [
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          color: accent.withValues(alpha: 0.16),
                                          borderRadius: BorderRadius.circular(
                                            8,
                                          ),
                                        ),
                                        child: Text(
                                          doc.formatLabel,
                                          style: TextStyle(
                                            color: accent,
                                            fontSize: 11,
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Text(
                                          '${formatBytes(doc.sizeBytes)} • ${formatShortDate(doc.createdAt)}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: theme.textTheme.bodySmall
                                              ?.copyWith(
                                                color: scheme.onSurfaceVariant,
                                              ),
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
                      const SizedBox(height: 16),
                      // Modern 4-pill quick action bar
                      Row(
                        children: [
                          Expanded(
                            child: _ModernQuickActionTile(
                              icon: Icons.visibility_rounded,
                              label: 'Open',
                              color: const Color(0xFF3B82F6),
                              onTap: () => Navigator.pop(ctx, 'open'),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: _ModernQuickActionTile(
                              icon: Icons.download_rounded,
                              label: 'Download',
                              color: const Color(0xFF10B981),
                              onTap: () => Navigator.pop(ctx, 'download'),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: _ModernQuickActionTile(
                              icon: Icons.ios_share_rounded,
                              label: 'Share',
                              color: const Color(0xFF06B6D4),
                              onTap: () => Navigator.pop(ctx, 'share'),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: _ModernQuickActionTile(
                              icon: Icons.check_circle_outline_rounded,
                              label: 'Select',
                              color: const Color(0xFF8B5CF6),
                              onTap: () => Navigator.pop(ctx, 'select'),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      // Grouped management actions
                      Container(
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerHighest.withValues(
                            alpha: isDark ? 0.30 : 0.55,
                          ),
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                            color: scheme.outlineVariant.withValues(alpha: 0.3),
                          ),
                        ),
                        child: Column(
                          children: [
                            _ModernSheetListTile(
                              icon: Icons.drive_file_rename_outline_rounded,
                              iconColor: const Color(0xFFF59E0B),
                              title: 'Rename / Update',
                              subtitle: 'Change display file name',
                              onTap: () => Navigator.pop(ctx, 'rename'),
                            ),
                            Divider(
                              height: 1,
                              indent: 58,
                              color: scheme.outlineVariant.withValues(
                                alpha: 0.3,
                              ),
                            ),
                            _ModernSheetListTile(
                              icon: Icons.drive_file_move_rounded,
                              iconColor: const Color(0xFF3B82F6),
                              title: 'Move to Folder',
                              subtitle: 'Organize inside a vault folder',
                              onTap: () => Navigator.pop(ctx, 'move'),
                            ),
                            Divider(
                              height: 1,
                              indent: 58,
                              color: scheme.outlineVariant.withValues(
                                alpha: 0.3,
                              ),
                            ),
                            _ModernSheetListTile(
                              icon: Icons.cloud_upload_rounded,
                              iconColor: const Color(0xFF8B5CF6),
                              title: 'Backup File',
                              subtitle: 'Save an encrypted .pvault copy',
                              onTap: () => Navigator.pop(ctx, 'backup'),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                      // Separated destructive card
                      Container(
                        decoration: BoxDecoration(
                          color: scheme.errorContainer.withValues(
                            alpha: isDark ? 0.28 : 0.45,
                          ),
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(
                            color: scheme.error.withValues(alpha: 0.30),
                          ),
                        ),
                        child: _ModernSheetListTile(
                          icon: Icons.delete_outline_rounded,
                          iconColor: scheme.error,
                          title: 'Delete Permanently',
                          subtitle: 'Remove from vault storage',
                          isDestructive: true,
                          onTap: () => Navigator.pop(ctx, 'delete'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );

    if (action == null || !context.mounted) return;
    switch (action) {
      case 'open':
        await openDocumentInViewer(context, ref, doc);
      case 'select':
        _toggleItemSelection(doc.id);
      case 'download':
        await downloadDocumentsToDevice(context, ref, [doc]);
      case 'rename':
        await _renameSingleDialog(doc);
      case 'move':
        await _moveDocsDialog([doc]);
      case 'share':
        await shareDocumentsBulk(context, ref, [doc]);
      case 'backup':
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => BackupScreen(initialSelectedDocumentIds: {doc.id}),
          ),
        );
      case 'delete':
        await _confirmBulkDelete([doc]);
    }
  }
}

class _ModernQuickActionTile extends StatelessWidget {
  const _ModernQuickActionTile({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Material(
      color: color.withValues(alpha: isDark ? 0.16 : 0.11),
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: isDark ? 0.24 : 0.18),
                  shape: BoxShape.circle,
                ),
                child: Icon(icon, color: color, size: 20),
              ),
              const SizedBox(height: 6),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: isDark ? Colors.white : Colors.black87,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ModernSheetListTile extends StatelessWidget {
  const _ModernSheetListTile({
    required this.icon,
    required this.iconColor,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.isDestructive = false,
  });

  final IconData icon;
  final Color iconColor;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final bool isDestructive;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListTile(
      dense: true,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      onTap: onTap,
      leading: Container(
        width: 38,
        height: 38,
        decoration: BoxDecoration(
          color: iconColor.withValues(alpha: 0.16),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Icon(icon, color: iconColor, size: 20),
      ),
      title: Text(
        title,
        style: TextStyle(
          fontWeight: FontWeight.w700,
          fontSize: 14,
          color: isDestructive ? scheme.error : scheme.onSurface,
        ),
      ),
      subtitle: Text(
        subtitle,
        style: TextStyle(
          fontSize: 11.5,
          color: isDestructive
              ? scheme.error.withValues(alpha: 0.8)
              : scheme.onSurfaceVariant,
        ),
      ),
      trailing: Icon(
        Icons.chevron_right_rounded,
        size: 18,
        color: isDestructive ? scheme.error : scheme.onSurfaceVariant,
      ),
    );
  }
}
