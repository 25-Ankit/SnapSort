// Home screen: Search bar, filter chips, indexing banner, 3-col grid.

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:snap_index/core/constants.dart';
import 'package:snap_index/services/storage/screenshot_storage.dart';
import 'package:snap_index/state/screenshot_provider.dart';
import 'package:snap_index/ui/screens/viewer_screen.dart';
import 'package:snap_index/ui/widgets/empty_state.dart';
import 'package:snap_index/ui/widgets/permission_view.dart';
import 'package:snap_index/ui/widgets/screenshot_tile.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _searchController = TextEditingController();
  Timer? _debounceTimer;

  StoragePermissionStatus? _permissionState;
  bool _permissionLoading = true;
  bool _indexingKickedOff = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _initialize());
  }

  @override
  void dispose() {
    _debounceTimer?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _initialize() async {
    final provider = context.read<ScreenshotProvider>();
    try {
      await provider.initialize();
      final state = await provider.checkPermission();
      if (!mounted) return;
      setState(() {
        _permissionState = state;
        _permissionLoading = false;
      });
      _maybeStartIndexing();
    } catch (e) {
      if (!mounted) return;
      provider.reportError('Initialization failed: $e');
      setState(() {
        // Keep the permission screen usable if the check itself failed.
        _permissionState = StoragePermissionStatus.denied;
        _permissionLoading = false;
      });
    }
  }

  bool get _hasAccess => _permissionState?.hasAccess ?? false;

  void _maybeStartIndexing() {
    if (_hasAccess && !_indexingKickedOff) {
      _indexingKickedOff = true;
      context.read<ScreenshotProvider>().startInitialIndexing();
    }
  }

  /// Used by PermissionView: request on first prompt, re-check after Settings.
  Future<void> _handlePermissionAction() async {
    final provider = context.read<ScreenshotProvider>();
    try {
      final state =
          _permissionState == StoragePermissionStatus.notDetermined
              ? await provider.requestPermission()
              : await provider.checkPermission();
      if (!mounted) return;
      setState(() => _permissionState = state);
      provider.clearError();
      _maybeStartIndexing();
    } catch (e) {
      if (!mounted) return;
      provider.reportError('Permission check failed: $e');
    }
  }

  void _onSearchChanged(String query) {
    _debounceTimer?.cancel();
    _debounceTimer = Timer(
      const Duration(milliseconds: AppConstants.searchDebounceMs),
      () {
        if (!mounted) return;
        context.read<ScreenshotProvider>().setSearchQuery(query);
      },
    );
  }

  void _clearSearch() {
    _searchController.clear();
    context.read<ScreenshotProvider>().setSearchQuery('');
  }

  Future<void> _onRefresh() async {
    await context.read<ScreenshotProvider>().refresh();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Consumer<ScreenshotProvider>(
        builder: (context, provider, _) {
          return Column(
            children: [
              if (provider.errorMessage != null)
                _buildErrorBanner(provider),
              Expanded(child: _buildBody(provider)),
            ],
          );
        },
      ),
    );
  }

  Widget _buildBody(ScreenshotProvider provider) {
    if (_permissionLoading || _permissionState == null) {
      return const Center(child: CircularProgressIndicator());
    }

    if (!_hasAccess) {
      return PermissionView(
        state: _permissionState!,
        onRetry: _handlePermissionAction,
        onOpenSettings: provider.openSettings,
      );
    }

    return _buildContent(context, provider);
  }

  Widget _buildErrorBanner(ScreenshotProvider provider) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.errorContainer,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Icon(Icons.error_outline, color: colors.onErrorContainer),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  provider.errorMessage ?? '',
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: colors.onErrorContainer),
                ),
              ),
              IconButton(
                icon: const Icon(Icons.refresh),
                tooltip: 'Retry',
                color: colors.onErrorContainer,
                onPressed: _onRefresh,
              ),
              IconButton(
                icon: const Icon(Icons.close),
                tooltip: 'Dismiss',
                color: colors.onErrorContainer,
                onPressed: provider.clearError,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildContent(BuildContext context, ScreenshotProvider provider) {
    return RefreshIndicator(
      onRefresh: _onRefresh,
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          // Pinned app bar with branding + search + filters.
          SliverAppBar(
            pinned: true,
            floating: true,
            snap: true,
            title: const Text('SnapSort'),
            bottom: PreferredSize(
              preferredSize: const Size.fromHeight(120),
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                    child: _buildSearchBar(provider),
                  ),
                  _buildFilterChips(provider),
                ],
              ),
            ),
          ),

          // Indexing progress banner
          if (provider.showIndexingBanner)
            SliverToBoxAdapter(child: _buildIndexingBanner(provider)),

          // Grid or empty state
          if (provider.items.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: _buildEmptyState(provider),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.all(12),
              sliver: SliverGrid(
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: AppConstants.gridCrossAxisCount,
                  crossAxisSpacing: 8,
                  mainAxisSpacing: 8,
                  childAspectRatio: 1,
                ),
                delegate: SliverChildBuilderDelegate(
                  (context, index) {
                    final item = provider.items[index];
                    return ScreenshotTile(
                      item: item,
                      hasLinks: item.hasLinks,
                      onTap: () => _openViewer(provider, index),
                    );
                  },
                  childCount: provider.items.length,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildSearchBar(ScreenshotProvider provider) {
    return TextField(
      controller: _searchController,
      decoration: InputDecoration(
        hintText: 'Search screenshots...',
        prefixIcon: const Icon(Icons.search),
        suffixIcon: provider.searchQuery.isNotEmpty
            ? IconButton(icon: const Icon(Icons.clear), onPressed: _clearSearch)
            : null,
      ),
      onChanged: _onSearchChanged,
      textInputAction: TextInputAction.search,
    );
  }

  Widget _buildFilterChips(ScreenshotProvider provider) {
    return SizedBox(
      height: 56,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: AppConstants.filterOptions.map((filter) {
              return Padding(
                padding: const EdgeInsets.only(right: 8),
                child: FilterChip(
                  label: Text(filter),
                  selected: provider.activeFilter == filter,
                  onSelected: (_) => provider.setFilter(filter),
                  showCheckmark: false,
                ),
              );
            }).toList(),
          ),
        ),
      ),
    );
  }

  Widget _buildIndexingBanner(ScreenshotProvider provider) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      color: Theme.of(context).colorScheme.primaryContainer,
      child: Row(
        children: [
          SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              valueColor: AlwaysStoppedAnimation(
                Theme.of(context).colorScheme.onPrimaryContainer,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              'Indexing ${provider.indexingProcessed} / ${provider.indexingTotal} screenshots...',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: Theme.of(context).colorScheme.onPrimaryContainer,
                    fontWeight: FontWeight.w500,
                  ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState(ScreenshotProvider provider) {
    if (provider.searchQuery.isNotEmpty) {
      return EmptyState(
        type: EmptyStateType.noSearchResults,
        searchQuery: provider.searchQuery,
        onRefresh: _onRefresh,
      );
    }

    if (!provider.isIndexing && provider.items.isEmpty) {
      return EmptyState(
        type: EmptyStateType.noScreenshots,
        onRefresh: _onRefresh,
      );
    }

    return const Center(child: CircularProgressIndicator());
  }

  void _openViewer(ScreenshotProvider provider, int index) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ViewerScreen(
          initialIndex: index,
          items: provider.items,
        ),
      ),
    );
  }
}
