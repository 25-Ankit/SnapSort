// Home screen: Responsive layout with Smart Folders sidebar/drawer,
// search bar, filter chips, indexing banner, adaptive multi-column grid.

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:snap_index/core/constants.dart';
import 'package:snap_index/data/models/screenshot_item.dart';
import 'package:snap_index/data/models/smart_filter.dart';
import 'package:snap_index/services/desktop/clipboard_service.dart';
import 'package:snap_index/services/storage/screenshot_storage.dart';
import 'package:snap_index/services/voice/voice_input_service.dart';
import 'package:snap_index/state/screenshot_provider.dart';
import 'package:snap_index/state/settings_provider.dart';
import 'package:snap_index/ui/screens/settings_screen.dart';
import 'package:snap_index/ui/screens/sync_screen.dart';
import 'package:snap_index/ui/screens/viewer_screen.dart';
import 'package:snap_index/ui/widgets/empty_state.dart';
import 'package:snap_index/ui/widgets/permission_view.dart';
import 'package:snap_index/ui/widgets/screenshot_tile.dart';
import 'package:snap_index/ui/widgets/smart_sidebar.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    this.clipboardService,
    this.voiceInputService,
  });

  /// Injectable desktop image clipboard used by Ctrl+C and hover actions.
  final ClipboardService? clipboardService;

  /// Injectable speech service. Falls back to the global Android service.
  final VoiceInputService? voiceInputService;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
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

  /// Raw pointer tracking for two-finger pinch detection. A Listener does not
  /// enter the gesture arena, so GridView scrolling and drawer swipes keep
  /// working on real Android devices while pinch still changes density.
  final Map<int, Offset> _activePointers = <int, Offset>{};
  double? _pinchStartDistance;

  /// Ensures a single pinch only advances one column step.
  bool _steppedThisPinch = false;

  /// Remembers that a multi-touch gesture happened so its trailing drag-end
  /// event can never open the Smart Folders drawer.
  bool _multiPointerGesture = false;

  /// Index of the screenshot that keyboard navigation currently targets.
  int _focusedIndex = 0;

  /// Set from the actual layout constraints during build.
  bool _layoutIsWide = false;

  bool get _isWide => _layoutIsWide;
  int get _minColumns => _isWide ? 3 : 2;
  int get _maxColumns => _isWide ? 6 : 4;

  int get _wideColumns => _gridColumns.clamp(3, 6);
  int get _compactColumns => _gridColumns.clamp(2, 4);

  SettingsProvider? get _settings {
    try {
      return context.read<SettingsProvider>();
    } catch (_) {
      return null;
    }
  }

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
      final wide = MediaQuery.of(context).size.width >= 800;
      final preferred =
          _settings?.defaultGridColumns ?? (wide ? 3 : 2);
      _gridColumns = preferred.clamp(wide ? 3 : 2, wide ? 6 : 4).toInt();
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
    } catch (e) {
      if (!mounted) return;
      provider.reportError('Initialization failed: $e');
      setState(() {
        _permissionState = StoragePermissionStatus.denied;
        _permissionLoading = false;
      });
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
    if (_isWide || _multiPointerGesture || _activePointers.length >= 2) return;
    final velocity = details.primaryVelocity ?? 0;
    if (velocity <= 300) return;
    final scaffold = _scaffoldKey.currentState;
    if (scaffold != null && !scaffold.isDrawerOpen) {
      scaffold.openDrawer();
    }
  }

  double? _currentPinchDistance() {
    if (_activePointers.length != 2) return null;
    final points = _activePointers.values.toList(growable: false);
    return (points[0] - points[1]).distance;
  }

  void _handlePointerDown(PointerDownEvent event) {
    if (_activePointers.isEmpty) {
      _multiPointerGesture = false;
    }
    _activePointers[event.pointer] = event.position;
    if (_activePointers.length == 2) {
      _pinchStartDistance = _currentPinchDistance();
      _steppedThisPinch = false;
      _multiPointerGesture = true;
    } else if (_activePointers.length > 2) {
      _pinchStartDistance = null;
    }
  }

  void _handlePointerMove(PointerMoveEvent event) {
    if (!_activePointers.containsKey(event.pointer)) return;
    _activePointers[event.pointer] = event.position;
    if (!(_settings?.pinchToZoomEnabled ?? true)) return;
    if (_activePointers.length != 2 ||
        _pinchStartDistance == null ||
        _steppedThisPinch) {
      return;
    }

    final current = _currentPinchDistance();
    final start = _pinchStartDistance;
    if (current == null || start == null || start <= 0) return;
    final scale = current / start;

    int? next;
    if (scale < 0.80) {
      next = (_gridColumns + 1).clamp(_minColumns, _maxColumns);
    } else if (scale > 1.25) {
      next = (_gridColumns - 1).clamp(_minColumns, _maxColumns);
    }
    if (next == null) return;

    _steppedThisPinch = true;
    if (next == _gridColumns) return;

    HapticFeedback.selectionClick();
    setState(() => _gridColumns = next!);
  }

  void _handlePointerEnd(PointerEvent event) {
    _activePointers.remove(event.pointer);
    if (_activePointers.length < 2) {
      _pinchStartDistance = null;
      _steppedThisPinch = false;
    } else if (_activePointers.length == 2) {
      // A third finger lifted: rebaseline so the remaining pair stays stable.
      _pinchStartDistance = _currentPinchDistance();
      _steppedThisPinch = false;
    }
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
                child: Listener(
                  key: const Key('gallery-pinch-detector'),
                  behavior: HitTestBehavior.translucent,
                  onPointerDown: _handlePointerDown,
                  onPointerMove: _handlePointerMove,
                  onPointerUp: _handlePointerEnd,
                  onPointerCancel: _handlePointerEnd,
                  child: Column(
                    children: [
                      if (provider.errorMessage != null)
                        _buildErrorBanner(provider),
                      Expanded(child: _buildBody(provider)),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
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
              child: CustomScrollView(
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
                      preferredSize: const Size.fromHeight(120),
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
                    SliverPadding(
                      padding: const EdgeInsets.all(12),
                      sliver: SliverGrid(
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: _wideColumns,
                          crossAxisSpacing: 12,
                          mainAxisSpacing: 12,
                          childAspectRatio: 0.85,
                        ),
                        delegate: SliverChildBuilderDelegate(
                          (context, index) {
                            final item = provider.items[index];
                            return ScreenshotTile(
                              key: ValueKey('screenshot-tile-$index'),
                              item: item,
                              hasLinks: item.hasLinks,
                              focused: index ==
                                  _focusedIndex.clamp(
                                      0, provider.items.length - 1),
                              showHoverActions: _layoutIsWide,
                              onCopy: () => _copyImage(provider, item),
                              onDelete: () => _confirmDelete(provider, item),
                              onTap: () {
                                setState(() => _focusedIndex = index);
                                _openViewer(provider, index);
                              },
                            );
                          },
                          childCount: provider.items.length,
                        ),
                      ),
                    ),
                  const SliverToBoxAdapter(
                    child: SizedBox(height: 24),
                  ),
                ],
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
        child: CustomScrollView(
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
                preferredSize: const Size.fromHeight(120),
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
              SliverPadding(
                padding: const EdgeInsets.all(12),
                sliver: SliverGrid(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: _compactColumns,
                    crossAxisSpacing: 8,
                    mainAxisSpacing: 8,
                    childAspectRatio: 0.85,
                  ),
                  delegate: SliverChildBuilderDelegate(
                    (context, index) {
                      final item = provider.items[index];
                      return ScreenshotTile(
                        key: ValueKey('screenshot-tile-$index'),
                        item: item,
                        hasLinks: item.hasLinks,
                        focused: index ==
                            _focusedIndex.clamp(0, provider.items.length - 1),
                        showHoverActions: _layoutIsWide,
                        onCopy: () => _copyImage(provider, item),
                        onDelete: () => _confirmDelete(provider, item),
                        onTap: () {
                          setState(() => _focusedIndex = index);
                          _openViewer(provider, index);
                        },
                      );
                    },
                    childCount: provider.items.length,
                  ),
                ),
              ),
            const SliverToBoxAdapter(
              child: SizedBox(height: 24),
            ),
          ],
        ),
      ),
    );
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
            color: _voiceListening
                ? Theme.of(context).colorScheme.primary
                : null,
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
    return SizedBox(
      height: 48,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: FilterChip(
                  label: const Text(AppConstants.filterAll),
                  selected: !filter.hasActiveFilters,
                  onSelected: (_) => provider.clearFilters(),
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
            ],
          ),
        ),
      ),
    );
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
