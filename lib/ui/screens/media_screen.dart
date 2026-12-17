// Photos & Videos tab: full camera roll metadata, lightweight filter chips,
// and local image/video viewing. This screen never starts OCR.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:snap_index/data/models/media_item.dart';
import 'package:snap_index/services/storage/screenshot_storage.dart';
import 'package:snap_index/state/media_provider.dart';
import 'package:snap_index/state/settings_provider.dart';
import 'package:snap_index/ui/screens/media_viewer_screen.dart';
import 'package:snap_index/ui/widgets/media_tile.dart';
import 'package:snap_index/ui/widgets/permission_view.dart';
import 'package:snap_index/ui/widgets/pinch_to_resize_grid.dart';

class MediaScreen extends StatefulWidget {
  const MediaScreen({super.key, this.tabSwipeLock});

  /// Shared lock that disables the outer tab PageView while a two-finger
  /// pinch-to-resize gesture is active on the media grid.
  final ValueNotifier<bool>? tabSwipeLock;

  @override
  State<MediaScreen> createState() => _MediaScreenState();
}

class _MediaScreenState extends State<MediaScreen>
    with WidgetsBindingObserver, AutomaticKeepAliveClientMixin<MediaScreen> {
  bool _initialized = false;
  int _gridColumns = 2;
  bool _columnsInitialized = false;
  bool _pinchActive = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => _initialize());
  }

  SettingsProvider? get _settings {
    try {
      return context.read<SettingsProvider>();
    } catch (_) {
      return null;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_columnsInitialized) {
      _columnsInitialized = true;
      _gridColumns = (_settings?.defaultGridColumns ?? 2).clamp(2, 5).toInt();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refreshPermissionOnResume();
    }
  }

  Future<void> _initialize() async {
    if (!mounted || _initialized) return;
    _initialized = true;
    // Cached rows paint first; the device scan continues in the background.
    await context.read<MediaProvider>().initialize(backgroundSync: true);
  }

  void _onGridColumnsChanged(int next) {
    final clamped = next.clamp(2, 5).toInt();
    if (clamped == _gridColumns) return;
    setState(() => _gridColumns = clamped);
    final settings = _settings;
    if (settings != null) {
      unawaited(settings.setDefaultGridColumns(clamped));
    }
  }

  void _onPinchActiveChanged(bool active) {
    if (_pinchActive == active) return;
    _pinchActive = active;
    widget.tabSwipeLock?.value = active;
  }

  Widget _wrapPinch(Widget child) {
    return PinchToResizeGrid(
      detectorKey: const Key('media-gallery-pinch-detector'),
      columns: _gridColumns.clamp(2, 5).toInt(),
      minColumns: 2,
      maxColumns: 5,
      enabled: _settings?.pinchToZoomEnabled ?? true,
      onColumnsChanged: _onGridColumnsChanged,
      onPinchActiveChanged: _onPinchActiveChanged,
      child: child,
    );
  }

  Future<void> _refreshPermissionOnResume() async {
    if (!mounted) return;
    final provider = context.read<MediaProvider>();
    if (provider.hasPermission || provider.permissionLoading) return;
    try {
      final status = await provider.checkPermission();
      if (status.hasAccess) {
        await provider.refresh();
      }
    } catch (_) {
      // The existing error banner surfaces actionable failures.
    }
  }

  Future<void> _handlePermissionAction() async {
    if (!mounted) return;
    final provider = context.read<MediaProvider>();
    try {
      final state =
          provider.permissionState == StoragePermissionStatus.notDetermined
              ? await provider.requestPermission()
              : await provider.checkPermission();
      if (state.hasAccess) {
        await provider.refresh();
      }
    } catch (_) {
      // The existing error banner surfaces actionable failures.
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Consumer<MediaProvider>(
      builder: (context, provider, _) {
        return Scaffold(
          appBar: AppBar(
            title: const Text('Photos & Videos'),
            actions: [
              IconButton(
                key: const Key('media-refresh-button'),
                tooltip: 'Refresh media',
                onPressed: provider.isIndexing ? null : provider.refresh,
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
          body: _buildBody(provider),
        );
      },
    );
  }

  Widget _buildBody(MediaProvider provider) {
    if (provider.permissionLoading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (!provider.hasPermission) {
      return PermissionView(
        state:
            provider.permissionState ?? StoragePermissionStatus.notDetermined,
        title: 'Photos & Videos Access',
        message:
            'SnapSort needs access to your photos and videos to show them here. '
            'This tab never runs OCR.',
        onRetry: _handlePermissionAction,
        onOpenSettings: provider.openSettings,
      );
    }

    return RefreshIndicator(
      onRefresh: provider.refresh,
      child: _wrapPinch(
        CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          cacheExtent: 1200,
          slivers: [
            if (provider.errorMessage != null)
              SliverToBoxAdapter(
                child: _buildErrorBanner(provider),
              ),
            SliverToBoxAdapter(child: _buildFilterBar(provider)),
            if (provider.isLoading && provider.items.isEmpty)
              const SliverFillRemaining(
                hasScrollBody: false,
                child: Center(child: CircularProgressIndicator()),
              )
            else if (provider.items.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: _buildEmptyState(provider),
              )
            else
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
                sliver: SliverGrid(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: _gridColumns.clamp(2, 5).toInt(),
                    crossAxisSpacing: 8,
                    mainAxisSpacing: 8,
                    childAspectRatio: 0.82,
                  ),
                  delegate: SliverChildBuilderDelegate(
                    (context, index) {
                      final item = provider.items[index];
                      return MediaTile(
                        key: ValueKey('media-tile-${item.id}'),
                        item: item,
                        onTap: () => _openViewer(provider, index),
                      );
                    },
                    childCount: provider.items.length,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildFilterBar(MediaProvider provider) {
    final colorScheme = Theme.of(context).colorScheme;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      child: Row(
        children: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: FilterChip(
              key: const Key('media-filter-videos'),
              label: const Text('Videos Only'),
              selected: provider.videosOnly,
              onSelected: provider.setVideosOnly,
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: FilterChip(
              key: const Key('media-filter-highres'),
              label: const Text('4K / High-Res'),
              selected: provider.highResOnly,
              onSelected: provider.setHighResOnly,
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: FilterChip(
              key: const Key('media-filter-large'),
              label: const Text('Large Files > 50 MB'),
              selected: provider.largeFilesOnly,
              onSelected: provider.setLargeFilesOnly,
            ),
          ),
          PopupMenuButton<String>(
            key: const Key('media-filter-camera'),
            tooltip: 'Filter by camera model',
            onSelected: (value) => provider.setCameraModel(value),
            itemBuilder: (context) {
              return [
                const PopupMenuItem(
                  value: '',
                  child: Text('All cameras'),
                ),
                if (provider.cameraModels.isEmpty)
                  const PopupMenuItem(
                    value: '__none__',
                    enabled: false,
                    child: Text('No camera metadata'),
                  )
                else
                  ...provider.cameraModels.map(
                    (model) => PopupMenuItem(
                      value: model,
                      child: Text(model),
                    ),
                  ),
              ];
            },
            child: Chip(
              avatar: const Icon(Icons.photo_camera_outlined, size: 16),
              label: Text(provider.cameraModel ?? 'Camera Model'),
              backgroundColor: provider.cameraModel == null
                  ? null
                  : colorScheme.secondaryContainer,
            ),
          ),
          if (provider.hasActiveFilters) ...[
            const SizedBox(width: 8),
            TextButton.icon(
              onPressed: provider.clearFilters,
              icon: const Icon(Icons.clear_all, size: 18),
              label: const Text('Clear'),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildErrorBanner(MediaProvider provider) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.errorContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
        child: Row(
          children: [
            Icon(Icons.error_outline, color: colors.onErrorContainer),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                provider.errorMessage ?? '',
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: colors.onErrorContainer),
              ),
            ),
            IconButton(
              tooltip: 'Dismiss',
              icon: const Icon(Icons.close),
              color: colors.onErrorContainer,
              onPressed: provider.clearError,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyState(MediaProvider provider) {
    final filtered = provider.hasActiveFilters;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              filtered
                  ? Icons.filter_alt_off_outlined
                  : Icons.photo_library_outlined,
              size: 64,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: 16),
            Text(
              filtered ? 'No matching media' : 'No Photos or Videos Found',
              style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              filtered
                  ? 'Try a different metadata filter or clear the current ones.'
                  : 'Add photos or videos to your device, then refresh.',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 20),
            if (filtered)
              FilledButton.icon(
                onPressed: provider.clearFilters,
                icon: const Icon(Icons.clear_all),
                label: const Text('Clear Filters'),
              )
            else
              OutlinedButton.icon(
                onPressed: provider.refresh,
                icon: const Icon(Icons.refresh),
                label: const Text('Refresh'),
              ),
          ],
        ),
      ),
    );
  }

  void _openViewer(MediaProvider provider, int index) {
    final items = List<MediaItem>.unmodifiable(provider.items);
    Navigator.of(context).push(
      PageRouteBuilder<void>(
        opaque: false,
        pageBuilder: (context, animation, secondaryAnimation) =>
            MediaViewerScreen(
          items: items,
          initialIndex: index,
        ),
      ),
    );
  }
}
