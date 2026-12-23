import 'dart:ui' show ImageFilter;

import 'package:drift/drift.dart' show Variable;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/database/app_database.dart';
import '../../core/providers.dart';
import '../../core/utils/formatters.dart';
import '../../core/widgets/document_thumbnail.dart';
import '../../core/widgets/liquid_glass.dart';
import '../applock/applock_screen.dart';
import '../authentication/profile_screen.dart';
import '../backup/backup_screen.dart';
import '../documents/documents_browser_view.dart';
import '../scanner/scanner_screen.dart';
import '../settings/settings_screen.dart';
import '../viewer/document_viewer_screen.dart';

class MainShell extends ConsumerStatefulWidget {
  const MainShell({super.key});

  @override
  ConsumerState<MainShell> createState() => _MainShellState();
}

class _MainShellState extends ConsumerState<MainShell>
    with SingleTickerProviderStateMixin {
  int _selectedIndex = 0;
  bool _initializing = true;
  String? _initializationError;
  late final AnimationController _tabFadeController = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 140),
    value: 1.0,
  );
  late final Animation<double> _tabFadeAnimation = Tween<double>(
    begin: 0.90,
    end: 1.0,
  ).animate(
    CurvedAnimation(parent: _tabFadeController, curve: Curves.easeOutCubic),
  );

  static const _destinations = [
    (Icons.home_outlined, Icons.home_rounded, 'Home'),
    (Icons.description_outlined, Icons.description_rounded, 'Documents'),
    (Icons.photo_library_outlined, Icons.photo_library_rounded, 'Images'),
    (Icons.lock_person_outlined, Icons.lock_person_rounded, 'AppLock'),
    (Icons.settings_outlined, Icons.settings_rounded, 'Settings'),
  ];

  void _switchTab(int index) {
    if (index == _selectedIndex || index < 0 || index >= _destinations.length) {
      return;
    }
    HapticFeedback.selectionClick();
    setState(() => _selectedIndex = index);
    _tabFadeController.forward(from: 0.0);
  }

  @override
  void initState() {
    super.initState();
    _initializeVaultAndAutoScan();
  }

  @override
  void dispose() {
    _tabFadeController.dispose();
    super.dispose();
  }

  Future<void> _initializeVaultAndAutoScan() async {
    try {
      final db = ref.read(databaseProvider);
      await db.initialize();
      await db.ensureDefaults();
      final security = ref.read(vaultSecurityProvider);

      if (!await security.hasPin()) {
        await security.createPin('123456');
      } else if (!security.isUnlocked) {
        await security.unlockWithDeviceKey();
      }
    } catch (error) {
      if (mounted) setState(() => _initializationError = '$error');
    } finally {
      if (mounted) setState(() => _initializing = false);
    }

    // Trigger non-blocking background auto-scan of accessible device files
    _backgroundAutoScan();
  }

  Future<void> _backgroundAutoScan() async {
    try {
      final bridge = ref.read(nativeBridgeProvider);
      final perms = await bridge.getStoragePermissionsStatus();
      if (perms.canAutoScanMedia || perms.allFilesGranted) {
        final added = await bridge.scanAndSyncDeviceDocuments(
          ref.read(databaseProvider),
        );
        if (added > 0 && mounted) {
          ref.read(vaultRevisionProvider.notifier).update((v) => v + 1);
          ref
              .read(storageRefreshRevisionProvider.notifier)
              .update((v) => v + 1);
        }
      }
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    if (_initializing) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (_initializationError != null) {
      return Scaffold(
        body: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'Could not initialize vault data: $_initializationError',
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: () {
                      setState(() {
                        _initializing = true;
                        _initializationError = null;
                      });
                      _initializeVaultAndAutoScan();
                    },
                    child: const Text('Retry'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    final pages = [
      HomeDashboardView(onSelectTab: _switchTab),
      const DocumentsBrowserView(imagesOnly: false),
      const DocumentsBrowserView(imagesOnly: true),
      const AppLockScreen(),
      const SettingsScreen(),
    ];

    final animatedBody = FadeTransition(
      opacity: _tabFadeAnimation,
      child: IndexedStack(index: _selectedIndex, children: pages),
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final isWide = constraints.maxWidth >= 700;
        if (isWide) {
          return Scaffold(
            body: SafeArea(
              child: Row(
                children: [
                  NavigationRail(
                    selectedIndex: _selectedIndex,
                    onDestinationSelected: _switchTab,
                    labelType: NavigationRailLabelType.all,
                    destinations: _destinations
                        .map(
                          (d) => NavigationRailDestination(
                            icon: Icon(d.$1),
                            selectedIcon: Icon(d.$2),
                            label: Text(d.$3),
                          ),
                        )
                        .toList(),
                  ),
                  const VerticalDivider(width: 1),
                  Expanded(child: animatedBody),
                ],
              ),
            ),
          );
        }

        return Scaffold(
          extendBody: true,
          body: animatedBody,
          bottomNavigationBar: _IosLiquidGlassNavBar(
            selectedIndex: _selectedIndex,
            destinations: _destinations,
            onSelected: _switchTab,
          ),
        );
      },
    );
  }
}

class _IosLiquidGlassNavBar extends StatelessWidget {
  const _IosLiquidGlassNavBar({
    required this.selectedIndex,
    required this.destinations,
    required this.onSelected,
  });

  final int selectedIndex;
  final List<(IconData, IconData, String)> destinations;
  final ValueChanged<int> onSelected;

  void _handleDragScrub(Offset localPosition, double totalWidth) {
    if (totalWidth <= 0) return;
    final clampedX = localPosition.dx.clamp(0.0, totalWidth - 0.01);
    final slotWidth = totalWidth / destinations.length;
    final targetIndex = (clampedX ~/ slotWidth).clamp(
      0,
      destinations.length - 1,
    );
    if (targetIndex != selectedIndex) {
      onSelected(targetIndex);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final count = destinations.length;
    final alignX = count <= 1
        ? 0.0
        : -1.0 + (2.0 * selectedIndex / (count - 1));

    return RepaintBoundary(
      child: SafeArea(
        top: false,
        minimum: const EdgeInsets.fromLTRB(14, 0, 14, 12),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final barWidth = constraints.maxWidth;
            return GestureDetector(
              behavior: HitTestBehavior.translucent,
              onHorizontalDragUpdate: (details) =>
                  _handleDragScrub(details.localPosition, barWidth),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(34),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(
                        alpha: isDark ? 0.42 : 0.14,
                      ),
                      blurRadius: 28,
                      spreadRadius: 1,
                      offset: const Offset(0, 10),
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(34),
                  child: BackdropFilter(
                    filter: ImageFilter.blur(sigmaX: 26, sigmaY: 26),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: isDark
                              ? [
                                  const Color(
                                    0xFF162442,
                                  ).withValues(alpha: 0.78),
                                  const Color(
                                    0xFF0B1428,
                                  ).withValues(alpha: 0.86),
                                ]
                              : [
                                  Colors.white.withValues(alpha: 0.88),
                                  const Color(
                                    0xFFF1F6FF,
                                  ).withValues(alpha: 0.82),
                                ],
                        ),
                        borderRadius: BorderRadius.circular(34),
                        border: Border.all(
                          width: 1.1,
                          color: isDark
                              ? Colors.white.withValues(alpha: 0.15)
                              : Colors.white.withValues(alpha: 0.90),
                        ),
                      ),
                      child: SizedBox(
                        height: 64,
                        child: Padding(
                          padding: const EdgeInsets.all(5),
                          child: Stack(
                            alignment: Alignment.center,
                            children: [
                              // Smooth iOS sliding glass capsule indicator
                              AnimatedAlign(
                                alignment: Alignment(alignX, 0),
                                duration: const Duration(milliseconds: 210),
                                curve: Curves.easeOutCubic,
                                child: FractionallySizedBox(
                                  widthFactor: 1 / count,
                                  heightFactor: 1.0,
                                  child: DecoratedBox(
                                    decoration: BoxDecoration(
                                      gradient: LinearGradient(
                                        begin: Alignment.topLeft,
                                        end: Alignment.bottomRight,
                                        colors: isDark
                                            ? [
                                                scheme.primary.withValues(
                                                  alpha: 0.36,
                                                ),
                                                scheme.primaryContainer
                                                    .withValues(alpha: 0.26),
                                              ]
                                            : [
                                                scheme.primary.withValues(
                                                  alpha: 0.18,
                                                ),
                                                scheme.primaryContainer
                                                    .withValues(alpha: 0.45),
                                              ],
                                      ),
                                      borderRadius: BorderRadius.circular(28),
                                      border: Border.all(
                                        color: scheme.primary.withValues(
                                          alpha: isDark ? 0.45 : 0.28,
                                        ),
                                      ),
                                      boxShadow: [
                                        BoxShadow(
                                          color: scheme.primary.withValues(
                                            alpha: isDark ? 0.22 : 0.12,
                                          ),
                                          blurRadius: 12,
                                          offset: const Offset(0, 2),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                              // Tab items row
                              Row(
                                children: [
                                  for (var i = 0; i < count; i++)
                                    Expanded(
                                      child: _IosNavTabItem(
                                        outlineIcon: destinations[i].$1,
                                        filledIcon: destinations[i].$2,
                                        label: destinations[i].$3,
                                        selected: i == selectedIndex,
                                        onTap: () => onSelected(i),
                                      ),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _IosNavTabItem extends StatelessWidget {
  const _IosNavTabItem({
    required this.outlineIcon,
    required this.filledIcon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final IconData outlineIcon;
  final IconData filledIcon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final activeColor = isDark ? const Color(0xFF7CB4FF) : scheme.primary;
    final inactiveColor = isDark
        ? const Color(0xFF96A7C6)
        : scheme.onSurfaceVariant;
    final color = selected ? activeColor : inactiveColor;

    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 3),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedScale(
                scale: selected ? 1.12 : 1.0,
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOutBack,
                child: Icon(
                  selected ? filledIcon : outlineIcon,
                  size: 22,
                  color: color,
                ),
              ),
              const SizedBox(height: 2),
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: AnimatedDefaultTextStyle(
                    duration: const Duration(milliseconds: 160),
                    curve: Curves.easeOut,
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                      color: color,
                      letterSpacing: -0.1,
                    ),
                    child: Text(label, maxLines: 1),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class HomeDashboardView extends ConsumerStatefulWidget {
  const HomeDashboardView({super.key, required this.onSelectTab});

  final ValueChanged<int> onSelectTab;

  @override
  ConsumerState<HomeDashboardView> createState() => _HomeDashboardViewState();
}

class _HomeDashboardViewState extends ConsumerState<HomeDashboardView> {
  bool _scanning = false;

  Future<void> _runDeviceScan() async {
    if (_scanning) return;
    setState(() => _scanning = true);
    try {
      final bridge = ref.read(nativeBridgeProvider);
      await bridge.requestStoragePermissions();
      final added = await bridge.scanAndSyncDeviceDocuments(
        ref.read(databaseProvider),
      );
      ref.read(vaultRevisionProvider.notifier).update((v) => v + 1);
      ref.read(storageRefreshRevisionProvider.notifier).update((v) => v + 1);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              added > 0
                  ? 'Auto-scan added $added file(s) from device storage'
                  : 'Device storage scanned — all documents are up to date',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  Future<void> _confirmClearRecent(AppDatabase db) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Clear Recent Files?'),
        content: const Text(
          'This clears your recent history list only. Your original documents and images remain untouched.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Clear Recent'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await db.clearRecentFiles();
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Recent history cleared')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(vaultRevisionProvider);
    final user = ref.watch(currentUserProvider);
    final appLockCfg = ref.watch(appLockConfigProvider);
    final db = ref.watch(databaseProvider);
    final dark = Theme.of(context).brightness == Brightness.dark;

    return DecoratedBox(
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
          builder: (context, docSnap) {
            final all = docSnap.data ?? const <DocumentRow>[];
            final docCount = all.where((d) => !d.isImage).length;
            final imageCount = all.where((d) => d.isImage).length;

            return RefreshIndicator(
              onRefresh: _runDeviceScan,
              child: CustomScrollView(
                slivers: [
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(20, 16, 16, 8),
                    sliver: SliverToBoxAdapter(
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  user != null
                                      ? 'Hello, ${user.fullName.split(" ").first}'
                                      : 'TrackPro Vault',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context)
                                      .textTheme
                                      .headlineSmall
                                      ?.copyWith(fontWeight: FontWeight.w800),
                                ),
                                Text(
                                  'Smart Document Manager, Backup & AppLock',
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                              ],
                            ),
                          ),
                          if (user != null)
                            IconButton(
                              tooltip: 'Account & Profile',
                              onPressed: () => Navigator.of(context).push(
                                MaterialPageRoute<void>(
                                  builder: (_) => const ProfileScreen(),
                                ),
                              ),
                              icon: CircleAvatar(
                                radius: 18,
                                backgroundColor: Color(user.avatarColor),
                                child: Text(
                                  user.fullName.isNotEmpty
                                      ? user.fullName[0].toUpperCase()
                                      : user.username[0].toUpperCase(),
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  if (_scanning)
                    const SliverToBoxAdapter(
                      child: LinearProgressIndicator(minHeight: 2),
                    ),
                  SliverPadding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 6,
                    ),
                    sliver: SliverLayoutBuilder(
                      builder: (context, constraints) {
                        final cols = constraints.crossAxisExtent >= 620 ? 4 : 2;
                        return SliverGrid(
                          delegate: SliverChildListDelegate([
                            _StatCard(
                              icon: Icons.description_rounded,
                              label: 'Documents',
                              value: '$docCount',
                              color: const Color(0xFF3D6CB9),
                              onTap: () => widget.onSelectTab(1),
                            ),
                            _StatCard(
                              icon: Icons.photo_library_rounded,
                              label: 'Images',
                              value: '$imageCount',
                              color: const Color(0xFF2B8A6E),
                              onTap: () => widget.onSelectTab(2),
                            ),
                            _StatCard(
                              icon: Icons.lock_person_rounded,
                              label: 'Locked Apps',
                              value: '${appLockCfg.lockedPackages.length}',
                              color: const Color(0xFF7B5EA7),
                              onTap: () => widget.onSelectTab(3),
                            ),
                            _StatCard(
                              icon: Icons.folder_rounded,
                              label: 'Folders',
                              value: 'Manage',
                              color: const Color(0xFFB56A3B),
                              onTap: () => Navigator.of(context).push(
                                MaterialPageRoute<void>(
                                  builder: (_) => const FoldersManagerScreen(),
                                ),
                              ),
                            ),
                          ]),
                          gridDelegate:
                              SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: cols,
                                mainAxisSpacing: 10,
                                crossAxisSpacing: 10,
                                childAspectRatio: 1.65,
                              ),
                        );
                      },
                    ),
                  ),
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                    sliver: SliverToBoxAdapter(
                      child: Text(
                        'Quick Actions',
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w800),
                      ),
                    ),
                  ),
                  SliverPadding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    sliver: SliverToBoxAdapter(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            _ActionChipCard(
                              icon: Icons.radar_rounded,
                              label: 'Scan Device',
                              onTap: _runDeviceScan,
                            ),
                            const SizedBox(width: 10),
                            _ActionChipCard(
                              icon: Icons.upload_file_rounded,
                              label: 'Import Files',
                              onTap: () => importFilesWithDialog(context, ref),
                            ),
                            const SizedBox(width: 10),
                            _ActionChipCard(
                              icon: Icons.document_scanner_rounded,
                              label: 'Camera Scan',
                              onTap: () => Navigator.of(context).push(
                                MaterialPageRoute<void>(
                                  builder: (_) => const ScannerScreen(),
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            _ActionChipCard(
                              icon: Icons.backup_outlined,
                              label: 'Backup',
                              onTap: () => Navigator.of(context).push(
                                MaterialPageRoute<void>(
                                  builder: (_) => const BackupScreen(),
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            _ActionChipCard(
                              icon: Icons.key_rounded,
                              label: 'Passwords',
                              onTap: () => Navigator.of(context).push(
                                MaterialPageRoute<void>(
                                  builder: (_) => const PasswordsVaultScreen(),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  // Section 9: Recent Files
                  SliverToBoxAdapter(
                    child: StreamBuilder<List<RecentFileRow>>(
                      stream: db.watchRecentFiles(limit: 15),
                      builder: (context, recentSnap) {
                        final recent =
                            recentSnap.data ?? const <RecentFileRow>[];
                        return Padding(
                          padding: const EdgeInsets.fromLTRB(16, 20, 16, 0),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      'Recent Files',
                                      style: Theme.of(context)
                                          .textTheme
                                          .titleMedium
                                          ?.copyWith(
                                            fontWeight: FontWeight.w800,
                                          ),
                                    ),
                                  ),
                                  if (recent.isNotEmpty)
                                    TextButton.icon(
                                      onPressed: () => _confirmClearRecent(db),
                                      icon: const Icon(
                                        Icons.clear_all_rounded,
                                        size: 18,
                                      ),
                                      label: const Text('Clear Recent'),
                                    ),
                                ],
                              ),
                              if (recent.isEmpty)
                                const Padding(
                                  padding: EdgeInsets.symmetric(vertical: 12),
                                  child: LiquidGlassCard(
                                    child: Row(
                                      children: [
                                        Icon(Icons.history_rounded),
                                        SizedBox(width: 12),
                                        Expanded(
                                          child: Text(
                                            'Documents and images you open will appear here for quick access.',
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                )
                              else
                                SizedBox(
                                  height: 174,
                                  child: ListView.separated(
                                    scrollDirection: Axis.horizontal,
                                    itemCount: recent.length,
                                    separatorBuilder: (_, _) =>
                                        const SizedBox(width: 12),
                                    itemBuilder: (context, i) {
                                      final item = recent[i];
                                      final doc = item.document;
                                      return SizedBox(
                                        width: 154,
                                        child: LiquidGlassCard(
                                          padding: const EdgeInsets.all(8),
                                          borderRadius: 18,
                                          onTap: () => openDocumentInViewer(
                                            context,
                                            ref,
                                            doc,
                                          ),
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.stretch,
                                            children: [
                                              Expanded(
                                                child: Stack(
                                                  fit: StackFit.expand,
                                                  children: [
                                                    DocumentThumbnail(
                                                      document: doc,
                                                      borderRadius: 12,
                                                    ),
                                                    Positioned(
                                                      top: 4,
                                                      right: 4,
                                                      child: Material(
                                                        color: Colors.black54,
                                                        shape:
                                                            const CircleBorder(),
                                                        child: InkWell(
                                                          customBorder:
                                                              const CircleBorder(),
                                                          onTap: () => db
                                                              .removeRecentFile(
                                                                doc.id,
                                                              ),
                                                          child: const Padding(
                                                            padding:
                                                                EdgeInsets.all(
                                                                  4,
                                                                ),
                                                            child: Icon(
                                                              Icons.close,
                                                              size: 14,
                                                              color:
                                                                  Colors.white,
                                                            ),
                                                          ),
                                                        ),
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                              const SizedBox(height: 6),
                                              Text(
                                                doc.name,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                  fontWeight: FontWeight.w700,
                                                  fontSize: 12.5,
                                                ),
                                              ),
                                              Text(
                                                'Opened ${formatDateTimeShort(item.lastOpenedAt)}',
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: Theme.of(
                                                  context,
                                                ).textTheme.labelSmall,
                                              ),
                                            ],
                                          ),
                                        ),
                                      );
                                    },
                                  ),
                                ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
                    sliver: SliverToBoxAdapter(
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              'Latest Files',
                              style: Theme.of(context).textTheme.titleMedium
                                  ?.copyWith(fontWeight: FontWeight.w800),
                            ),
                          ),
                          if (all.isNotEmpty)
                            TextButton(
                              onPressed: () => widget.onSelectTab(1),
                              child: const Text('View All'),
                            ),
                        ],
                      ),
                    ),
                  ),
                  if (all.isEmpty)
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
                      sliver: SliverToBoxAdapter(
                        child: LiquidGlassCard(
                          child: Column(
                            children: [
                              const Icon(Icons.cloud_upload_outlined, size: 42),
                              const SizedBox(height: 8),
                              const Text(
                                'No files indexed yet. Tap "Scan Device" to find documents & images automatically, or tap "Import Files".',
                                textAlign: TextAlign.center,
                              ),
                              const SizedBox(height: 12),
                              FilledButton.icon(
                                onPressed: _runDeviceScan,
                                icon: const Icon(Icons.radar_rounded),
                                label: const Text('Scan Device Storage'),
                              ),
                            ],
                          ),
                        ),
                      ),
                    )
                  else
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 90),
                      sliver: SliverList.separated(
                        itemCount: all.length > 8 ? 8 : all.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 6),
                        itemBuilder: (context, index) {
                          final doc = all[index];
                          return Card(
                            elevation: 0,
                            margin: EdgeInsets.zero,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(16),
                              side: BorderSide(
                                color: Theme.of(context)
                                    .colorScheme
                                    .outlineVariant
                                    .withValues(alpha: 0.45),
                              ),
                            ),
                            child: ListTile(
                              onTap: () =>
                                  openDocumentInViewer(context, ref, doc),
                              leading: DocumentThumbnail(
                                document: doc,
                                width: 46,
                                height: 46,
                                borderRadius: 10,
                                showFormatBadge: false,
                              ),
                              title: Text(
                                doc.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              subtitle: Text(
                                '${doc.formatLabel} • ${formatBytes(doc.sizeBytes)} • ${formatShortDate(doc.createdAt)}',
                              ),
                              trailing: IconButton(
                                tooltip: 'Download',
                                onPressed: () => downloadDocumentsToDevice(
                                  context,
                                  ref,
                                  [doc],
                                ),
                                icon: const Icon(Icons.download_rounded),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

class _StatCard extends StatelessWidget {
  const _StatCard({
    required this.icon,
    required this.label,
    required this.value,
    required this.color,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final String value;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return LiquidGlassCard(
      padding: const EdgeInsets.all(14),
      borderRadius: 22,
      onTap: onTap,
      child: Row(
        children: [
          CircleAvatar(
            backgroundColor: color.withValues(alpha: 0.14),
            foregroundColor: color,
            child: Icon(icon),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(
                    context,
                  ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
                ),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ActionChipCard extends StatelessWidget {
  const _ActionChipCard({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return LiquidGlassCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      borderRadius: 18,
      onTap: onTap,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 19, color: Theme.of(context).colorScheme.primary),
          const SizedBox(width: 8),
          Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }
}

class FoldersManagerScreen extends ConsumerWidget {
  const FoldersManagerScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final db = ref.watch(databaseProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Folders'),
        actions: [
          IconButton(
            tooltip: 'Create folder',
            onPressed: () => showCreateFolderDialog(context, ref),
            icon: const Icon(Icons.create_new_folder_outlined),
          ),
        ],
      ),
      body: StreamBuilder<List<FolderRow>>(
        stream: db.watchFolders(),
        builder: (_, snapshot) {
          final folders = snapshot.data ?? const <FolderRow>[];
          if (folders.isEmpty) {
            return const Center(child: Text('No folders created yet.'));
          }
          return ListView.separated(
            padding: const EdgeInsets.all(12),
            itemCount: folders.length,
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (_, index) {
              final folder = folders[index];
              return FutureBuilder<int>(
                future: db
                    .customSelect(
                      'SELECT COUNT(*) AS c FROM documents WHERE folder_id = ?',
                      variables: [Variable.withInt(folder.id)],
                    )
                    .getSingle()
                    .then((r) => r.read<int>('c')),
                builder: (_, countSnap) => ListTile(
                  leading: const Icon(Icons.folder_rounded),
                  title: Text(folder.name),
                  subtitle: Text('${countSnap.data ?? 0} item(s)'),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => DocumentsBrowserView(
                        imagesOnly: false,
                        showBackAppBar: true,
                        initialFolderId: folder.id,
                      ),
                    ),
                  ),
                  trailing: IconButton(
                    icon: const Icon(Icons.delete_outline_rounded),
                    onPressed: () async {
                      await db.deleteFolder(folder.id);
                      ref
                          .read(vaultRevisionProvider.notifier)
                          .update((v) => v + 1);
                    },
                  ),
                ),
              );
            },
          );
        },
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: () => showCreateFolderDialog(context, ref),
        child: const Icon(Icons.create_new_folder_rounded),
      ),
    );
  }
}

class PasswordsVaultScreen extends ConsumerStatefulWidget {
  const PasswordsVaultScreen({super.key});

  @override
  ConsumerState<PasswordsVaultScreen> createState() =>
      _PasswordsVaultScreenState();
}

class _PasswordsVaultScreenState extends ConsumerState<PasswordsVaultScreen> {
  String _search = '';

  Future<void> _addOrEditDialog({PasswordRow? entry}) async {
    final security = ref.read(vaultSecurityProvider);
    final titleCtrl = TextEditingController(text: entry?.title ?? '');
    final userCtrl = TextEditingController(
      text: entry == null ? '' : await security.decryptSensitive(entry.username),
    );
    final passCtrl = TextEditingController(
      text: entry == null
          ? ''
          : await security.decryptText(entry.encryptedPassword),
    );
    final urlCtrl = TextEditingController(
      text: entry == null ? '' : await security.decryptSensitive(entry.url),
    );
    if (!mounted) return;
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(entry == null ? 'Add Password' : 'Edit Password'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: titleCtrl,
              decoration: const InputDecoration(labelText: 'Service / Title'),
            ),
            TextField(
              controller: userCtrl,
              decoration: const InputDecoration(labelText: 'Username / Email'),
            ),
            TextField(
              controller: passCtrl,
              obscureText: true,
              decoration: const InputDecoration(labelText: 'Password'),
            ),
            TextField(
              controller: urlCtrl,
              decoration: const InputDecoration(labelText: 'Website URL'),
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
    if (saved == true &&
        titleCtrl.text.trim().isNotEmpty &&
        passCtrl.text.isNotEmpty) {
      final db = ref.read(databaseProvider);
      final encUser = await security.encryptSensitive(userCtrl.text.trim());
      final encPass = await security.encryptText(passCtrl.text);
      final encUrl = await security.encryptSensitive(urlCtrl.text.trim());
      if (entry == null) {
        await db.addPassword(
          title: titleCtrl.text.trim(),
          username: encUser,
          email: '',
          encryptedPassword: encPass,
          url: encUrl,
          category: 'General',
          encryptedNotes: await security.encryptText(''),
        );
      } else {
        await db.updatePassword(
          id: entry.id,
          title: titleCtrl.text.trim(),
          username: encUser,
          email: '',
          encryptedPassword: encPass,
          url: encUrl,
          category: entry.category,
          encryptedNotes: entry.encryptedNotes,
        );
      }
    }
    titleCtrl.dispose();
    userCtrl.dispose();
    passCtrl.dispose();
    urlCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final db = ref.watch(databaseProvider);
    final security = ref.watch(vaultSecurityProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Password Vault')),
      floatingActionButton: FloatingActionButton(
        onPressed: () => _addOrEditDialog(),
        child: const Icon(Icons.add_rounded),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: LiquidGlassSearchBar(
              hintText: 'Search saved credentials...',
              onChanged: (v) => setState(() => _search = v.toLowerCase()),
            ),
          ),
          Expanded(
            child: StreamBuilder<List<PasswordRow>>(
              stream: db.watchPasswords(),
              builder: (_, snap) {
                final items = (snap.data ?? const <PasswordRow>[])
                    .where(
                      (e) =>
                          _search.isEmpty ||
                          e.title.toLowerCase().contains(_search),
                    )
                    .toList();
                if (items.isEmpty) {
                  return const Center(child: Text('No saved passwords yet.'));
                }
                return ListView.separated(
                  itemCount: items.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (_, i) {
                    final item = items[i];
                    return ListTile(
                      leading: const CircleAvatar(child: Icon(Icons.key)),
                      title: Text(item.title),
                      onTap: () => _addOrEditDialog(entry: item),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: 'Copy password',
                            icon: const Icon(Icons.copy_rounded),
                            onPressed: () async {
                              final plain = await security.decryptText(
                                item.encryptedPassword,
                              );
                              await Clipboard.setData(
                                ClipboardData(text: plain),
                              );
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                    content: Text('Password copied'),
                                  ),
                                );
                              }
                            },
                          ),
                          IconButton(
                            icon: const Icon(Icons.delete_outline_rounded),
                            onPressed: () => db.deletePassword(item.id),
                          ),
                        ],
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
