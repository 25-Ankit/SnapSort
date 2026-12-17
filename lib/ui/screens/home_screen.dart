// Home screen: Responsive layout with Smart Folders sidebar/drawer,
// search bar, filter chips, indexing banner, adaptive multi-column grid.

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:snap_index/core/constants.dart';
import 'package:snap_index/core/date_grouping.dart';
import 'package:snap_index/data/database_service.dart';
import 'package:snap_index/data/models/screenshot_item.dart';
import 'package:snap_index/data/models/smart_filter.dart';
import 'package:snap_index/services/image_analysis/image_analyzer.dart';
import 'package:snap_index/services/desktop/clipboard_service.dart';
import 'package:snap_index/services/storage/screenshot_storage.dart';
import 'package:snap_index/services/voice/voice_input_service.dart';
import 'package:snap_index/state/screenshot_provider.dart';
import 'package:snap_index/state/settings_provider.dart';
import 'package:snap_index/ui/screens/settings_screen.dart';
import 'package:snap_index/ui/screens/sync_screen.dart';
import 'package:snap_index/ui/screens/viewer_screen.dart';
import 'package:snap_index/ui/widgets/empty_state.dart';
import 'package:snap_index/ui/widgets/date_header.dart';
import 'package:snap_index/ui/widgets/permission_view.dart';
import 'package:snap_index/ui/widgets/pinch_to_resize_grid.dart';
import 'package:snap_index/ui/widgets/screenshot_tile.dart';
import 'package:snap_index/ui/widgets/smart_sidebar.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    this.clipboardService,
    this.voiceInputService,
    this.tabSwipeLock,
  });

  /// Injectable desktop image clipboard used by Ctrl+C and hover actions.
  final ClipboardService? clipboardService;

  /// Injectable speech service. Falls back to the global Android service.
  final VoiceInputService? voiceInputService;

  /// Shared lock that disables the outer tab PageView while a two-finger
  /// pinch-to-resize gesture is active on the gallery.
  final ValueNotifier<bool>? tabSwipeLock;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen>
    with WidgetsBindingObserver, AutomaticKeepAliveClientMixin<HomeScreen> {
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  final _searchController = TextEditingController();
  final _searchFocusNode = FocusNode();
  final _shortcutFocusNode = FocusNode(debugLabel: 'home-shortcuts');
  Timer? _debounceTimer;
  late final ClipboardService _clipboard;
  late final VoiceInputService _voice;
  bool _voiceListening = false;

  StoragePermissionStatus? _permissionState;
  bool _permissionLoading = true;
  bool _indexingKickedOff = false;

  /// Grid density controlled by pinch gestures on the gallery.
  int _gridColumns = 2;
  bool _columnsInitialized = false;

  /// True while two or more fingers are on the grid; used to suppress the
  /// one-finger Smart Folders drawer swipe that follows a pinch.
  bool _pinchActive = false;

  /// Set after a pinch until the next fresh touch, so the trailing one-finger
  /// drag-end event cannot open the Smart Folders drawer.
  bool _pinchOccurred = false;

  /// Index of the screenshot that keyboard navigation currently targets.
  int _focusedIndex = 0;

  /// Set from the actual layout constraints during build.
  bool _layoutIsWide = false;

  // Quick filter state
  bool _filterHasLink = false;
  bool _filterHasNote = false;
  bool _filterHasQr = false;
  bool _filterThisWeek = false;
  bool _filterUntagged = false;
  String? _filterDominantColor;
  bool? _filterIsDarkTheme;

  // Saved searches
  List<SavedSearch> _savedSearches = [];
  bool _savedSearchesLoading = false;

  bool get _isWide => _layoutIsWide;
  int get _minColumns => 2;
  int get _maxColumns => 5;

  int get _wideColumns => _gridColumns.clamp(_minColumns, _maxColumns);
  int get _compactColumns => _gridColumns.clamp(_minColumns, _maxColumns);

  SettingsProvider? get _settings {
    try {
      return context.read<SettingsProvider>();
    } catch (_) {
      return null;
    }
  }

  /// Whether any quick/visual filter is active (shows "Pin Search" button).
  bool get _hasActiveQuickFilters =>
      _filterHasLink ||
      _filterHasNote ||
      _filterHasQr ||
      _filterThisWeek ||
      _filterUntagged ||
      _filterDominantColor != null ||
      _filterIsDarkTheme != null;

  /// Whether the "Pin Search" button should be shown.
  bool get _showPinSearchButton =>
      _hasActiveQuickFilters ||
      context.read<ScreenshotProvider>().searchQuery.isNotEmpty ||
      context.read<ScreenshotProvider>().smartFilter.hasActiveFilters;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _clipboard = widget.clipboardService ?? DesktopClipboardService();
    _voice = widget.voiceInputService ?? VoiceInputService.instance;
    // Rebuild the shortcut map when the search field gains/loses focus so
    // Delete/Arrow keys stay available to text editing while typing.
    _searchFocusNode.addListener(_onSearchFocusChanged);
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => _initialize());
  }

  void _onSearchFocusChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_columnsInitialized) {
      _columnsInitialized = true;
      final preferred = _settings?.defaultGridColumns ?? 2;
      _gridColumns = preferred.clamp(_minColumns, _maxColumns).toInt();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _debounceTimer?.cancel();
    _searchFocusNode
      ..removeListener(_onSearchFocusChanged)
      ..dispose();
    _shortcutFocusNode.dispose();
    _searchController.dispose();
    unawaited(_voice.cancel());
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Returning from Android's permission dialog or the OS settings page
    // resumes the app; re-check access and open the gallery as soon as the
    // user has granted it.
    if (state == AppLifecycleState.resumed) {
      unawaited(_refreshPermissionOnResume());
    }
  }

  Future<void> _refreshPermissionOnResume() async {
    if (!mounted) return;
    final provider = context.read<ScreenshotProvider>();
    if (provider.hasPermission) return;
    try {
      final state = await provider.checkPermission();
      if (!mounted) return;
      setState(() => _permissionState = state);
      if (state.hasAccess) {
        provider.startInitialIndexing();
      }
    } catch (e) {
      if (!mounted) return;
      provider.reportError('Permission check failed: $e');
    }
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
      unawaited(_loadSavedSearches());
    } catch (e) {
      if (!mounted) return;
      provider.reportError('Initialization failed: $e');
      setState(() {
        _permissionState = StoragePermissionStatus.denied;
        _permissionLoading = false;
      });
    }
  }

  Future<void> _loadSavedSearches() async {
    if (!mounted) return;
    setState(() => _savedSearchesLoading = true);
    try {
      final searches = await context.read<ScreenshotProvider>().getSavedSearches();
      if (!mounted) return;
      setState(() {
        _savedSearches = searches;
        _savedSearchesLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _savedSearchesLoading = false);
    }
  }

  bool get _hasAccess => _permissionState?.hasAccess ?? false;

  void _maybeStartIndexing() {
    final provider = context.read<ScreenshotProvider>();
    if ((provider.hasPermission || _hasAccess) && !_indexingKickedOff) {
      _indexingKickedOff = true;
      provider.startInitialIndexing();
    }
  }

  /// Used by PermissionView: request on first prompt, re-check after Settings.
  Future<void> _handlePermissionAction() async {
    final provider = context.read<ScreenshotProvider>();
    try {
      final state = _permissionState == StoragePermissionStatus.notDetermined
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

  /// Toggles on-device voice search and streams partial words into the field.
  Future<void> _toggleVoiceSearch() async {
    if (!_voice.isSupported) return;
    if (_voiceListening || _voice.isListening) {
      await _voice.stopListening();
      if (mounted) setState(() => _voiceListening = false);
      return;
    }

    final result = await _voice.startListening(
      localeId: _settings?.voiceLocaleId,
      mode: VoiceInputMode.search,
      onResult: (text, isFinal) {
        if (!mounted) return;
        setState(() {
          _searchController.text = text;
          _searchController.selection =
              TextSelection.collapsed(offset: text.length);
          if (isFinal) _voiceListening = false;
        });
        // Live search as each partial transcript arrives.
        _onSearchChanged(text);
        if (isFinal) _searchFocusNode.requestFocus();
      },
      onError: (message) {
        if (!mounted) return;
        setState(() => _voiceListening = false);
        _showMessage(message);
      },
      onDone: () {
        if (mounted) setState(() => _voiceListening = false);
      },
    );

    if (!mounted) return;
    if (!result.started) {
      setState(() => _voiceListening = false);
      _showMessage(result.message ?? 'Voice input is unavailable.');
      return;
    }
    setState(() => _voiceListening = true);
    _searchFocusNode.requestFocus();
  }

  void _openSettings() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const SettingsScreen()),
    );
  }

  Future<void> _onRefresh() async {
    await context.read<ScreenshotProvider>().refresh();
  }

  /// Left-to-right swipe opens Smart Folders on compact screens. A 64px edge
  /// drag area keeps this from fighting Android's system back gesture.
  void _handleDrawerSwipe(DragEndDetails details) {
    if (!(_settings?.swipeDrawerEnabled ?? true)) return;
    if (_isWide || _pinchActive || _pinchOccurred) return;
    final velocity = details.primaryVelocity ?? 0;
    if (velocity <= 300) return;
    final scaffold = _scaffoldKey.currentState;
    if (scaffold != null && !scaffold.isDrawerOpen) {
      scaffold.openDrawer();
    }
  }

  void _onGridColumnsChanged(int next) {
    final clamped = next.clamp(_minColumns, _maxColumns).toInt();
    if (clamped == _gridColumns) return;
    setState(() => _gridColumns = clamped);
    final settings = _settings;
    if (settings != null) {
      unawaited(settings.setDefaultGridColumns(clamped));
    }
  }

  void _onPinchActiveChanged(bool active) {
    if (active) _pinchOccurred = true;
    if (_pinchActive == active) return;
    _pinchActive = active;
    widget.tabSwipeLock?.value = active;
  }

  void _onGridGestureStart() {
    _pinchOccurred = false;
  }

  Widget _wrapPinch(Widget child) {
    return PinchToResizeGrid(
      detectorKey: const Key('gallery-pinch-detector'),
      columns: _gridColumns.clamp(_minColumns, _maxColumns).toInt(),
      minColumns: _minColumns,
      maxColumns: _maxColumns,
      enabled: _settings?.pinchToZoomEnabled ?? true,
      onColumnsChanged: _onGridColumnsChanged,
      onPinchActiveChanged: _onPinchActiveChanged,
      onGestureStart: _onGridGestureStart,
      child: child,
    );
  }

  void _focusSearch() {
    _searchFocusNode.requestFocus();
    final text = _searchController.text;
    _searchController.selection = TextSelection(
      baseOffset: 0,
      extentOffset: text.length,
    );
  }

  void _handleEscape() {
    if (_searchController.text.isNotEmpty ||
        context.read<ScreenshotProvider>().searchQuery.isNotEmpty) {
      _clearSearch();
    }
    _searchFocusNode.unfocus();
  }

  int get _effectiveColumns => _isWide ? _wideColumns : _compactColumns;

  void _moveFocus(ScreenshotProvider provider, int delta) {
    if (provider.items.isEmpty) return;
    final next = (_focusedIndex + delta).clamp(0, provider.items.length - 1);
    if (next == _focusedIndex) return;
    setState(() => _focusedIndex = next);
  }

  void _openFocused(ScreenshotProvider provider) {
    if (provider.items.isEmpty) return;
    final index = _focusedIndex.clamp(0, provider.items.length - 1);
    _openViewer(provider, index);
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _copyImage(
    ScreenshotProvider provider,
    ScreenshotItem item,
  ) async {
    final bytes = await provider.storage.loadFileBytes(item.assetId);
    if (bytes == null || bytes.isEmpty) {
      _showMessage('Screenshot image is unavailable.');
      return;
    }
    final copied = await _clipboard.copyImage(
      bytes,
      mimeType: imageMimeTypeForBytes(bytes),
    );
    _showMessage(
      copied
          ? 'Screenshot image copied to clipboard'
          : 'Image clipboard is available on Windows desktop.',
    );
  }

  Future<void> _copyFocusedImage(ScreenshotProvider provider) async {
    if (provider.items.isEmpty) return;
    final index = _focusedIndex.clamp(0, provider.items.length - 1);
    await _copyImage(provider, provider.items[index]);
  }

  Future<void> _confirmDelete(
    ScreenshotProvider provider,
    ScreenshotItem item,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        key: const Key('delete-screenshot-dialog'),
        title: const Text('Delete Screenshot?'),
        content: const Text(
          'This will permanently delete the screenshot from your device.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('confirm-delete-screenshot'),
            onPressed: () => Navigator.pop(context, true),
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
            ),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final deleted = await provider.deleteScreenshot(item.assetId);
    if (!mounted) return;
    if (deleted) {
      if (_focusedIndex >= provider.items.length && _focusedIndex > 0) {
        setState(() => _focusedIndex = provider.items.length - 1);
      }
      _showMessage('Screenshot deleted.');
    } else {
      _showMessage(provider.errorMessage ?? 'Failed to delete screenshot.');
    }
  }

  Map<ShortcutActivator, VoidCallback> _shortcutBindings(
    ScreenshotProvider provider,
  ) {
    if (_searchFocusNode.hasFocus) {
      // Let the text field own editing keys; only app-level shortcuts remain.
      return {
        const SingleActivator(LogicalKeyboardKey.keyF, control: true):
            _focusSearch,
        const SingleActivator(LogicalKeyboardKey.escape): _handleEscape,
      };
    }
    return {
      const SingleActivator(LogicalKeyboardKey.keyF, control: true):
          _focusSearch,
      const SingleActivator(LogicalKeyboardKey.keyC, control: true): () {
        unawaited(_copyFocusedImage(provider));
      },
      const SingleActivator(LogicalKeyboardKey.delete): () {
        if (provider.items.isEmpty) return;
        final index = _focusedIndex.clamp(0, provider.items.length - 1);
        unawaited(_confirmDelete(provider, provider.items[index]));
      },
      const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
          _moveFocus(provider, -1),
      const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
          _moveFocus(provider, 1),
      const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
          _moveFocus(provider, -_effectiveColumns),
      const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
          _moveFocus(provider, _effectiveColumns),
      const SingleActivator(LogicalKeyboardKey.enter): () =>
          _openFocused(provider),
      const SingleActivator(LogicalKeyboardKey.escape): _handleEscape,
    };
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final isCompact = MediaQuery.of(context).size.width < 800;
    return Scaffold(
      key: _scaffoldKey,
      // Drawer for compact screens (< 800px)
      drawer: isCompact ? const SmartSidebar() : null,
      drawerEdgeDragWidth: isCompact ? 64 : null,
      body: Consumer<ScreenshotProvider>(
        builder: (context, provider, _) {
          return CallbackShortcuts(
            bindings: _shortcutBindings(provider),
            child: Focus(
              key: const Key('home-shortcut-focus'),
              focusNode: _shortcutFocusNode,
              autofocus: true,
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onHorizontalDragEnd: isCompact ? _handleDrawerSwipe : null,
                child: Column(
                  children: [
                    if (provider.errorMessage != null)
                      _buildErrorBanner(provider),
                    // Expired screenshots cleanup banner
                    if (provider.expiredCount > 0) _buildExpiredBanner(provider),
                    // Saved searches cards (only on Home, not when searching/filtering)
                    if (_savedSearches.isNotEmpty &&
                        !provider.searchQuery.isNotEmpty &&
                        !provider.smartFilter.hasActiveFilters &&
                        !_hasActiveQuickFilters)
                      _buildSavedSearchesSection(),
                    Expanded(child: _buildBody(provider)),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildExpiredBanner(ScreenshotProvider provider) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      color: Theme.of(context).colorScheme.tertiaryContainer,
      child: Row(
        children: [
          Icon(
            Icons.cleaning_services_outlined,
            color: Theme.of(context).colorScheme.onTertiaryContainer,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              'Clean Up Expired (${provider.expiredCount})',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: Theme.of(context).colorScheme.onTertiaryContainer,
                    fontWeight: FontWeight.w500,
                  ),
            ),
          ),
          TextButton(
            key: const Key('cleanup-expired-button'),
            onPressed: () async {
              final deleted = await provider.deleteExpiredScreenshots();
              if (!mounted) return;
              _showMessage('Deleted $deleted expired screenshot(s)');
            },
            child: Text(
              'Review & Delete',
              style: TextStyle(
                color: Theme.of(context).colorScheme.onTertiaryContainer,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSavedSearchesSection() {
    if (_savedSearchesLoading) {
      return const Padding(
        padding: EdgeInsets.all(16),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
            child: Text(
              'Pinned Searches',
              style: Theme.of(context).textTheme.labelLarge?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
            ),
          ),
          SizedBox(
            height: 90,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: _savedSearches.length,
              separatorBuilder: (_, __) => const SizedBox(width: 12),
              itemBuilder: (context, index) {
                final search = _savedSearches[index];
                return _SavedSearchCard(
                  key: ValueKey('saved-search-${search.id}'),
                  search: search,
                  onTap: () => _applySavedSearch(search),
                  onLongPress: () => _showSavedSearchOptions(search),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  void _applySavedSearch(SavedSearch search) {
    final provider = context.read<ScreenshotProvider>();
    _searchController.text = search.query;
    provider.setSearchQuery(search.query);

    // Apply filters from saved search
    final filters = search.filters;
    if (filters['hasLink'] == true) _filterHasLink = true;
    if (filters['hasNote'] == true) _filterHasNote = true;
    if (filters['hasQr'] == true) _filterHasQr = true;
    if (filters['thisWeek'] == true) _filterThisWeek = true;
    if (filters['untagged'] == true) _filterUntagged = true;
    if (filters['dominantColor'] != null) _filterDominantColor = filters['dominantColor'];
    if (filters['isDarkTheme'] != null) _filterIsDarkTheme = filters['isDarkTheme'];

    _applyQuickFilters(provider);
    setState(() {});
  }

  Future<void> _showSavedSearchOptions(SavedSearch search) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.edit),
              title: const Text('Rename'),
              onTap: () => Navigator.pop(context, 'rename'),
            ),
            ListTile(
              leading: Icon(Icons.delete, color: Theme.of(context).colorScheme.error),
              title: Text('Delete',
                  style: TextStyle(color: Theme.of(context).colorScheme.error)),
              onTap: () => Navigator.pop(context, 'delete'),
            ),
          ],
        ),
      ),
    );

    if (action == 'rename') {
      final newName = await _showRenameDialog(search.name);
      if (newName != null && mounted) {
        await context.read<ScreenshotProvider>().renameSavedSearch(search.id, newName);
        unawaited(_loadSavedSearches());
      }
    } else if (action == 'delete') {
      if (!mounted) return;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Delete Pinned Search?'),
          content: Text('Remove "${search.name}" from pinned searches?'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              style: FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error),
              child: const Text('Delete'),
            ),
          ],
        ),
      );
      if (!mounted) return;
      if (confirmed == true) {
        await context.read<ScreenshotProvider>().deleteSavedSearch(search.id);
        if (!mounted) return;
        unawaited(_loadSavedSearches());
      }
    }
  }

  Future<String?> _showRenameDialog(String currentName) async {
    final controller = TextEditingController(text: currentName);
    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Rename Pinned Search'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Name'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, controller.text.trim()), child: const Text('Save')),
        ],
      ),
    );
  }

  Widget _buildBody(ScreenshotProvider provider) {
    if (_permissionLoading || _permissionState == null) {
      return const Center(child: CircularProgressIndicator());
    }

    // Prefer the provider's flag so a grant notification switches the screen
    // to the gallery immediately, even before this widget's local state catches
    // up.
    final hasAccess = provider.hasPermission || _hasAccess;
    if (!hasAccess) {
      return PermissionView(
        state: _permissionState ?? StoragePermissionStatus.notDetermined,
        onRetry: _handlePermissionAction,
        onOpenSettings: provider.openSettings,
      );
    }

    // Use the real layout width rather than the logical MediaQuery size so
    // embedded/test surfaces still pick the right responsive layout.
    return LayoutBuilder(
      builder: (context, constraints) {
        _layoutIsWide = constraints.maxWidth >= 800;
        if (_layoutIsWide) {
          return _buildWideLayout(context, provider);
        }
        return _buildCompactLayout(context, provider);
      },
    );
  }

  /// Wide screens (>= 800px): Persistent left sidebar + search bar + grid
  Widget _buildWideLayout(BuildContext context, ScreenshotProvider provider) {
    return Row(
      children: [
        // Persistent sidebar
        const SmartSidebar(),
        // Main content area
        Expanded(
          child: SafeArea(
            bottom: true,
            child: RefreshIndicator(
              onRefresh: _onRefresh,
              child: _wrapPinch(
                CustomScrollView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  // Keep a few extra rows alive so filter changes and tests
                  // see the full first page even when tiles are tall.
                  cacheExtent: 1200,
                  slivers: [
                    // Pinned search bar
                    SliverAppBar(
                      pinned: true,
                      floating: true,
                      snap: true,
                      automaticallyImplyLeading: false,
                      title: const Text('SnapSort'),
                      actions: [
                        IconButton(
                          icon: const Icon(Icons.sync_alt),
                          tooltip: 'Sync Devices',
                          onPressed: _openSync,
                        ),
                        IconButton(
                          key: const Key('settings-button'),
                          icon: const Icon(Icons.settings_outlined),
                          tooltip: 'Settings',
                          onPressed: _openSettings,
                        ),
                      ],
                      bottom: PreferredSize(
                        preferredSize: const Size.fromHeight(160),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Padding(
                              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                              child: _buildSearchBar(provider),
                            ),
                            _buildQuickFilterChips(provider),
                          ],
                        ),
                      ),
                    ),

                    // Active filter chips directly under the search/filter bar.
                    if (provider.smartFilter.hasActiveFilters)
                      SliverToBoxAdapter(
                          child: _buildActiveFilterChips(provider)),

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
                      ..._buildGallerySlivers(
                        provider,
                        columns: _wideColumns,
                        spacing: 12,
                      ),
                    const SliverToBoxAdapter(
                      child: SizedBox(height: 24),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// Compact screens (< 800px): Search bar + filter chips + drawer + grid
  Widget _buildCompactLayout(
      BuildContext context, ScreenshotProvider provider) {
    return SafeArea(
      bottom: true,
      child: RefreshIndicator(
        onRefresh: _onRefresh,
        child: _wrapPinch(
          CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            cacheExtent: 1200,
            slivers: [
              // Pinned app bar with branding + search
              SliverAppBar(
                pinned: true,
                floating: true,
                snap: true,
                title: const Text('SnapSort'),
                leading: const SmartFoldersDrawerButton(),
                actions: [
                  IconButton(
                    icon: const Icon(Icons.sync_alt),
                    tooltip: 'Sync Devices',
                    onPressed: _openSync,
                  ),
                  IconButton(
                    key: const Key('settings-button'),
                    icon: const Icon(Icons.settings_outlined),
                    tooltip: 'Settings',
                    onPressed: _openSettings,
                  ),
                ],
                bottom: PreferredSize(
                  preferredSize: const Size.fromHeight(160),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                        child: _buildSearchBar(provider),
                      ),
                      _buildQuickFilterChips(provider),
                    ],
                  ),
                ),
              ),

              // Active filter chips directly under the search/filter bar.
              if (provider.smartFilter.hasActiveFilters)
                SliverToBoxAdapter(child: _buildActiveFilterChips(provider)),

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
                ..._buildGallerySlivers(
                  provider,
                  columns: _compactColumns,
                  spacing: 8,
                ),
              const SliverToBoxAdapter(
                child: SizedBox(height: 24),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Emits one date header + grid per chronological bucket. Entries retain
  /// their index in the provider list so viewer navigation stays continuous.
  List<Widget> _buildGallerySlivers(
    ScreenshotProvider provider, {
    required int columns,
    required double spacing,
  }) {
    final buckets = groupScreenshotsByDate(provider.items);
    final slivers = <Widget>[];

    for (final bucket in buckets) {
      slivers.add(
        SliverToBoxAdapter(
          child: DateHeader(
            key: ValueKey('date-header-${bucket.key}'),
            label: bucket.label,
          ),
        ),
      );
      slivers.add(
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          sliver: SliverGrid(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              crossAxisSpacing: spacing,
              mainAxisSpacing: spacing,
              childAspectRatio: 0.85,
            ),
            delegate: SliverChildBuilderDelegate(
              (context, index) {
                final entry = bucket.entries[index];
                final item = entry.item;
                return ScreenshotTile(
                  key: ValueKey('screenshot-tile-${entry.index}'),
                  item: item,
                  hasLinks: item.hasLinks,
                  focused: entry.index ==
                      _focusedIndex.clamp(0, provider.items.length - 1),
                  showHoverActions: _layoutIsWide,
                  onCopy: () => _copyImage(provider, item),
                  onDelete: () => _confirmDelete(provider, item),
                  onTap: () {
                    setState(() => _focusedIndex = entry.index);
                    _openViewer(provider, entry.index);
                  },
                  searchQuery: provider.searchQuery.isNotEmpty
                      ? provider.searchQuery
                      : null,
                );
              },
              childCount: bucket.entries.length,
            ),
          ),
        ),
      );
    }
    return slivers;
  }

  Widget _buildSearchBar(ScreenshotProvider provider) {
    return TextField(
      key: const Key('search-field'),
      controller: _searchController,
      focusNode: _searchFocusNode,
      decoration: InputDecoration(
        hintText: 'Search screenshots...',
        prefixIcon: const Icon(Icons.search),
        suffixIcon: _buildSearchSuffix(provider),
      ),
      onChanged: _onSearchChanged,
      textInputAction: TextInputAction.search,
    );
  }

  Widget? _buildSearchSuffix(ScreenshotProvider provider) {
    final actions = <Widget>[];
    if (_voice.isSupported) {
      actions.add(
        IconButton(
          key: const Key('home-voice-button'),
          tooltip: _voiceListening ? 'Stop voice search' : 'Voice search',
          icon: Icon(
            _voiceListening ? Icons.mic : Icons.mic_none,
            color:
                _voiceListening ? Theme.of(context).colorScheme.primary : null,
          ),
          onPressed: _toggleVoiceSearch,
        ),
      );
    }
    if (provider.searchQuery.isNotEmpty) {
      actions.add(
        IconButton(
          icon: const Icon(Icons.clear),
          tooltip: 'Clear search',
          onPressed: _clearSearch,
        ),
      );
    }
    if (actions.isEmpty) return null;
    return Row(mainAxisSize: MainAxisSize.min, children: actions);
  }

  /// Quick filter chips (All, Has Links, Recent) that toggle the smart filter.
  Widget _buildQuickFilterChips(ScreenshotProvider provider) {
    final filter = provider.smartFilter;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Row 1: Primary filter chips
        SizedBox(
          height: 44,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: FilterChip(
                      label: const Text(AppConstants.filterAll),
                      selected: !filter.hasActiveFilters &&
                          !_hasActiveQuickFilters,
                      onSelected: (_) {
                        provider.clearFilters();
                        _clearQuickFilters();
                      },
                      showCheckmark: false,
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: FilterChip(
                      label: const Text(AppConstants.filterHasLinks),
                      selected: filter.hasLinks,
                      onSelected: (selected) => provider.setHasLinks(selected),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: FilterChip(
                      label: const Text(AppConstants.filterRecent),
                      selected: filter.recentOnly,
                      onSelected: (selected) => provider.setRecentOnly(selected),
                    ),
                  ),
                  // Pin Search button when query or filter is active
                  if (_showPinSearchButton)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ActionChip(
                        key: const Key('pin-search-button'),
                        avatar: const Icon(Icons.push_pin, size: 16),
                        label: const Text('Pin Search'),
                        onPressed: _showSaveSearchDialog,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        // Row 2: Quick filters (Has Link, Has Note, Has QR, This Week, Untagged)
        SizedBox(
          height: 40,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  _buildQuickFilterChip(
                    label: 'Has Link',
                    selected: _filterHasLink,
                    onSelected: (v) => setState(() => _filterHasLink = v),
                    onChanged: () => _applyQuickFilters(provider),
                  ),
                  _buildQuickFilterChip(
                    label: 'Has Note',
                    selected: _filterHasNote,
                    onSelected: (v) => setState(() => _filterHasNote = v),
                    onChanged: () => _applyQuickFilters(provider),
                  ),
                  _buildQuickFilterChip(
                    label: 'Has QR',
                    selected: _filterHasQr,
                    onSelected: (v) => setState(() => _filterHasQr = v),
                    onChanged: () => _applyQuickFilters(provider),
                  ),
                  _buildQuickFilterChip(
                    label: 'This Week',
                    selected: _filterThisWeek,
                    onSelected: (v) => setState(() => _filterThisWeek = v),
                    onChanged: () => _applyQuickFilters(provider),
                  ),
                  _buildQuickFilterChip(
                    label: 'Untagged',
                    selected: _filterUntagged,
                    onSelected: (v) => setState(() => _filterUntagged = v),
                    onChanged: () => _applyQuickFilters(provider),
                  ),
                ],
              ),
            ),
          ),
        ),
        // Row 3: Dominant Color swatches + Light/Dark toggle
        SizedBox(
          height: 40,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  Text('Color: ',
                      style: Theme.of(context).textTheme.labelSmall),
                  ...ColorBucket.all.map((bucket) => _buildColorSwatch(bucket)),
                  const SizedBox(width: 16),
                  Text('Theme: ',
                      style: Theme.of(context).textTheme.labelSmall),
                  _buildThemeToggleChip(
                    label: 'Light',
                    selected: _filterIsDarkTheme == false,
                    onSelected: (v) => setState(() {
                      _filterIsDarkTheme = v ? false : null;
                      _applyQuickFilters(provider);
                    }),
                  ),
                  _buildThemeToggleChip(
                    label: 'Dark',
                    selected: _filterIsDarkTheme == true,
                    onSelected: (v) => setState(() {
                      _filterIsDarkTheme = v ? true : null;
                      _applyQuickFilters(provider);
                    }),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildQuickFilterChip({
    required String label,
    required bool selected,
    required ValueChanged<bool> onSelected,
    required VoidCallback onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: FilterChip(
        label: Text(label, style: const TextStyle(fontSize: 12)),
        selected: selected,
        onSelected: (v) {
          onSelected(v);
          onChanged();
        },
        showCheckmark: false,
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.symmetric(horizontal: 8),
      ),
    );
  }

  Widget _buildColorSwatch(ColorBucket bucket) {
    final isSelected = _filterDominantColor == bucket.name;
    final color = Color(bucket.swatch);
    final luminance = color.computeLuminance();
    final textColor = luminance > 0.5 ? Colors.black : Colors.white;

    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: InkWell(
        onTap: () {
          setState(() {
            _filterDominantColor = isSelected ? null : bucket.name;
            _applyQuickFilters(context.read<ScreenshotProvider>());
          });
        },
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(16),
            border: isSelected
                ? Border.all(color: Theme.of(context).colorScheme.primary, width: 2)
                : Border.all(color: Colors.transparent),
          ),
          child: Text(
            bucket.label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w500,
              color: textColor,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildThemeToggleChip({
    required String label,
    required bool selected,
    required ValueChanged<bool> onSelected,
  }) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: FilterChip(
        label: Text(label, style: const TextStyle(fontSize: 12)),
        selected: selected,
        onSelected: onSelected,
        showCheckmark: false,
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.symmetric(horizontal: 8),
      ),
    );
  }

  void _clearQuickFilters() {
    setState(() {
      _filterHasLink = false;
      _filterHasNote = false;
      _filterHasQr = false;
      _filterThisWeek = false;
      _filterUntagged = false;
      _filterDominantColor = null;
      _filterIsDarkTheme = null;
    });
  }

  void _applyQuickFilters(ScreenshotProvider provider) {
    provider.searchWithFilters(
      hasLink: _filterHasLink,
      hasNote: _filterHasNote,
      hasQr: _filterHasQr,
      thisWeek: _filterThisWeek,
      untagged: _filterUntagged,
      dominantColor: _filterDominantColor,
      isDarkTheme: _filterIsDarkTheme,
    );
  }

  Future<void> _showSaveSearchDialog() async {
    final provider = context.read<ScreenshotProvider>();
    final nameController = TextEditingController();
    final formKey = GlobalKey<FormState>();

    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Pin Search'),
        content: Form(
          key: formKey,
          child: TextFormField(
            controller: nameController,
            autofocus: true,
            decoration: const InputDecoration(
              labelText: 'Search Name',
              hintText: 'e.g., Receipts this week',
            ),
            validator: (value) {
              if (value == null || value.trim().isEmpty) {
                return 'Please enter a name';
              }
              return null;
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              if (formKey.currentState?.validate() == true) {
                Navigator.pop(context, nameController.text.trim());
              }
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );

    if (result != null && mounted) {
      try {
        await provider.saveSearch(
          name: result,
          sortOrder: 'date_desc',
          gridColumns: _gridColumns,
        );
        unawaited(_loadSavedSearches());
        _showMessage('Search pinned: $result');
      } catch (e) {
        _showMessage('Failed to pin search: $e');
      }
    }
  }

  /// Active smart filter chips (shown when filters are applied)
  Widget _buildActiveFilterChips(ScreenshotProvider provider) {
    final filter = provider.smartFilter;
    final chips = <Widget>[];

    if (filter.smartCategory != SmartCategory.all) {
      chips.add(_ActiveFilterChip(
        label: filter.smartCategory.label,
        onDeleted: () => provider.setSmartCategory(SmartCategory.all),
      ));
    }
    if (filter.deviceType != DeviceType.all) {
      chips.add(_ActiveFilterChip(
        label: filter.deviceType.label,
        onDeleted: () => provider.setDeviceType(DeviceType.all),
      ));
    }
    if (!filter.sourceApp.isAll) {
      chips.add(_ActiveFilterChip(
        label: filter.sourceApp.shortLabel,
        onDeleted: () => provider.setSourceApp(SourceAppFilter.all),
      ));
    }
    if (filter.hasLinks) {
      chips.add(_ActiveFilterChip(
        label: AppConstants.filterHasLinks,
        onDeleted: () => provider.setHasLinks(false),
      ));
    }
    if (filter.recentOnly) {
      chips.add(_ActiveFilterChip(
        label: AppConstants.filterRecent,
        onDeleted: () => provider.setRecentOnly(false),
      ));
    }

    if (chips.isEmpty) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          TextButton.icon(
            onPressed: provider.clearFilters,
            icon: const Icon(Icons.clear_all, size: 16),
            label: const Text('Clear all'),
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
            ),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              children: chips,
            ),
          ),
        ],
      ),
    );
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
    final hasFilters = provider.smartFilter.hasActiveFilters;
    if (provider.searchQuery.isNotEmpty || hasFilters) {
      return EmptyState(
        type: EmptyStateType.noSearchResults,
        searchQuery: provider.searchQuery,
        didYouMean: provider.searchSuggestion,
        onDidYouMean: provider.searchSuggestion != null
            ? () => provider.setSearchQuery(provider.searchSuggestion!)
            : null,
        onRefresh: _onRefresh,
        onClearFilters: hasFilters ? provider.clearFilters : null,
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

  void _openSync() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const SyncScreen()),
    );
  }

  void _openViewer(ScreenshotProvider provider, int index) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ViewerScreen(
          initialIndex: index,
          items: provider.items,
          clipboardService: _clipboard,
          voiceInputService: _voice,
        ),
      ),
    );
  }
}

class _ActiveFilterChip extends StatelessWidget {
  const _ActiveFilterChip({required this.label, required this.onDeleted});
  final String label;
  final VoidCallback onDeleted;

  @override
  Widget build(BuildContext context) {
    return InputChip(
      label: Text(label),
      onDeleted: onDeleted,
      deleteIcon: const Icon(Icons.close, size: 16),
      visualDensity: VisualDensity.compact,
      backgroundColor: Theme.of(context).colorScheme.primaryContainer,
      labelStyle: TextStyle(
        color: Theme.of(context).colorScheme.onPrimaryContainer,
        fontWeight: FontWeight.w500,
      ),
    );
  }
}

class _SavedSearchCard extends StatelessWidget {
  const _SavedSearchCard({
    required this.search,
    required this.onTap,
    required this.onLongPress,
    super.key,
  });

  final SavedSearch search;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 200,
      child: Card(
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          onLongPress: onLongPress,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.push_pin, size: 16),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        search.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                if (search.query.isNotEmpty)
                  Text(
                    'Query: ${search.query}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                  ),
                const Spacer(),
                Row(
                  children: [
                    Icon(
                      Icons.filter_list,
                      size: 14,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      '${search.matchCount} matches',
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                            color: Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
