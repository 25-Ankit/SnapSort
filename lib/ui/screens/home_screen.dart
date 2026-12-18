// Home screen: Responsive layout with Smart Folders sidebar/drawer,
// search bar, filter chips, indexing banner, adaptive multi-column grid.

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:snap_index/core/constants.dart';
import 'package:snap_index/core/date_grouping.dart';
import 'package:snap_index/data/database_service.dart';
import 'package:snap_index/data/models/screenshot_item.dart';
import 'package:snap_index/data/models/smart_filter.dart';
import 'package:snap_index/services/desktop/clipboard_service.dart';
import 'package:snap_index/services/storage/screenshot_storage.dart';
import 'package:snap_index/services/voice/voice_input_service.dart';
import 'package:snap_index/services/notifications/progress_notification_service.dart';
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
    this.currentTabIndex = 0,
    this.registerDrawerOpener,
  });

  /// Injectable desktop image clipboard used by Ctrl+C and hover actions.
  final ClipboardService? clipboardService;

  /// Injectable speech service. Falls back to the global Android service.
  final VoiceInputService? voiceInputService;

  /// Shared lock that disables the outer tab PageView while a two-finger
  /// pinch-to-resize gesture is active on the gallery.
  final ValueNotifier<bool>? tabSwipeLock;

  /// Index of this page within the shell's tab PageView (0 = Screenshots).
  /// Drawer drag-to-open is only enabled on Tab 0.
  final int currentTabIndex;

  /// Registers this screen's Smart Folders drawer opener with the shell, so
  /// the shell's edge-drag listener can open it programmatically on Tab 0.
  final void Function(VoidCallback)? registerDrawerOpener;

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
  /// Once-per-launch guard so the first-launch permission prompt never loops
  /// endlessly when the user denies.
  bool _firstLaunchPermissionHandled = false;
  /// Shown when Android 14+ limited access is granted; offers full access.
  bool _showLimitedBanner = false;

  /// Grid density controlled by pinch gestures on the gallery.
  int _gridColumns = 2;
  bool _columnsInitialized = false;

  /// True while two or more fingers are on the grid; used to suppress the
  /// one-finger Smart Folders drawer swipe that follows a pinch.
  bool _pinchActive = false;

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
      _filterUntagged;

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
    // Register this screen's drawer opener with the shell so the shell's
    // edge-drag NotificationListener can open the Smart Folders drawer on Tab 0.
    widget.registerDrawerOpener?.call(() => _scaffoldKey.currentState?.openDrawer());
    // First-launch permission flow (Android only): request permissions
    // automatically on startup so users never have to hunt through Settings.
    WidgetsBinding.instance.addPostFrameCallback((_) => _requestFirstLaunchPermissions());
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

  /// First-launch permission flow (Android only).
  ///
  /// Automatically requests storage + notification permissions on startup so
  /// users never have to hunt through Settings. Guarded by
  /// [_firstLaunchPermissionHandled] so it never loops endlessly when the
  /// user denies. On grant (or limited access) indexing starts immediately
  /// without requiring an app restart.
  Future<void> _requestFirstLaunchPermissions() async {
    if (!Platform.isAndroid) return;
    if (_firstLaunchPermissionHandled) return;
    _firstLaunchPermissionHandled = true;
    if (!mounted) return;

    // Android 13+: request POST_NOTIFICATIONS so indexing and transfer
    // progress notifications work immediately.
    unawaited(ProgressNotificationService.requestNotificationPermission());

    final provider = context.read<ScreenshotProvider>();
    final state = await provider.checkPermission();
    if (!mounted) return;
    setState(() => _permissionState = state);

    if (state.hasAccess) {
      // Granted or limited: start indexing / load media immediately.
      _maybeStartIndexing();
      if (state == StoragePermissionStatus.limited && !_showLimitedBanner) {
        setState(() => _showLimitedBanner = true);
      }
      return;
    }

    // Not yet granted: request it directly.
    final next = await provider.requestPermission();
    if (!mounted) return;
    setState(() => _permissionState = next);
    if (next == StoragePermissionStatus.limited && !_showLimitedBanner) {
      setState(() => _showLimitedBanner = true);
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
    if (_pinchActive == active) return;
    _pinchActive = active;
    widget.tabSwipeLock?.value = active;
  }

  void _onGridGestureStart() {
    // Retained as the PinchToResizeGrid onGestureStart hook; no-op now that
    // drawer drag-to-open is disabled.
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
    // Drawer drag-to-open is enabled only when the user has the "Swipe to
    // open Smart Folders" setting on AND we are on Tab 0 (Screenshots), so
    // Tabs 1 and 2 still swipe cleanly between tabs via the outer PageView.
    final drawerDragEnabled =
        _settings?.swipeDrawerEnabled == true && widget.currentTabIndex == 0;
    return Scaffold(
      key: _scaffoldKey,
      // Drawer for compact screens (< 800px).
      drawer: isCompact ? const SmartSidebar() : null,
      drawerEnableOpenDragGesture: drawerDragEnabled,
      // Always expose a 64px edge-drag zone so the Smart Folders drawer opens
      // reliably even past Android's system Back-gesture edge, on both compact
      // and wide screens (drawer only exists on compact, but the width is
      // harmless when there is no drawer).
      drawerEdgeDragWidth: 64.0,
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
                // Drawer drag-to-open respects
                // drawerEnableOpenDragGesture (above): on Tab 0 with the
                // "Swipe to open Smart Folders" setting on, a left-edge swipe
                // opens Smart Folders; otherwise horizontal swipes drive the
                // tab PageView. Smart Folders also open via the top-left menu.
                onHorizontalDragEnd: null,
                child: NotificationListener<OverscrollNotification>(
                  onNotification: (notification) {
                    // Programmatic fallback for the left-edge "Swipe to open
                    // Smart Folders" gesture on Tab 0. The native drawer edge
                    // drag (drawerEnableOpenDragGesture / drawerEdgeDragWidth)
                    // handles the drag itself; this listener guarantees the
                    // drawer opens when the user drags right at the left
                    // boundary (overscroll < -8 on the start side).
                    if (widget.currentTabIndex == 0 &&
                        _settings?.swipeDrawerEnabled == true &&
                        notification.overscroll < -8.0) {
                      _scaffoldKey.currentState?.openDrawer();
                      return true;
                    }
                    return false;
                  },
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

    return LayoutBuilder(
      builder: (context, constraints) {
        // Use the real layout width rather than the logical MediaQuery size so
        // embedded/test surfaces still pick the right responsive layout.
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
            bottom: false,
            child: RefreshIndicator(
              onRefresh: _onRefresh,
              child: _wrapPinch(
                CustomScrollView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  primary: true,
                  // Keep a few extra rows alive so filter changes and tests
                  // see the full first page even when tiles are tall.
                  cacheExtent: 1200,
                  slivers: [
                    // Top title bar (SnapSort logo, sync, settings). Floats
                    // away as soon as the user scrolls down.
                    SliverAppBar(
                      primary: true,
                      pinned: false,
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
                    ),

                    // Pinned search bar + compact filter chips.
                    SliverPersistentHeader(
                      pinned: true,
                      delegate: _SearchBarHeader(state: this, provider: provider),
                    ),

                    // Active filter chips directly under the search/filter bar.
                    if (provider.smartFilter.hasActiveFilters)
                      SliverToBoxAdapter(
                          child: _buildActiveFilterChips(provider)),

                    // Android 14+ limited access banner.
                    if (_showLimitedBanner)
                      SliverToBoxAdapter(child: _buildLimitedBanner(provider)),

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
      bottom: false,
      child: RefreshIndicator(
        onRefresh: _onRefresh,
        child: _wrapPinch(
          CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            primary: true,
            cacheExtent: 1200,
            slivers: [
              // Top title bar (menu, SnapSort logo, sync, settings). Floats
              // away as soon as the user scrolls down and respects the status
              // bar at rest.
              SliverAppBar(
                primary: true,
                pinned: false,
                floating: true,
                snap: true,
                automaticallyImplyLeading: false,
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
              ),

              // Pinned search bar + compact filter chips. Glues to the top
              // under the status bar once the title bar scrolls away, with no
              // empty gap above it.
              SliverPersistentHeader(
                pinned: true,
                delegate: _SearchBarHeader(state: this, provider: provider),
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

  /// Single, compact horizontal filter bar consolidating the quick filters
  /// (All, Has Links, Recent, Has Note, Has QR, This Week, Untagged) plus the
  /// Pin Search action. The removed color/dark-theme filter row is gone.
  Widget _buildQuickFilterChips(ScreenshotProvider provider) {
    final filter = provider.smartFilter;
    final anyQuickActive = _hasActiveQuickFilters || filter.recentOnly;
    return SizedBox(
      height: 40,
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
                  selected: !filter.hasActiveFilters && !anyQuickActive,
                  onSelected: (_) {
                    provider.clearFilters();
                    _clearQuickFilters();
                  },
                  showCheckmark: false,
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: FilterChip(
                  label: const Text(AppConstants.filterHasLinks),
                  selected: _filterHasLink,
                  onSelected: (selected) {
                    setState(() => _filterHasLink = selected);
                    unawaited(provider.setHasLinks(selected));
                  },
                  showCheckmark: false,
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: FilterChip(
                  label: const Text(AppConstants.filterRecent),
                  selected: filter.recentOnly,
                  onSelected: (selected) => provider.setRecentOnly(selected),
                  showCheckmark: false,
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: FilterChip(
                  label: const Text('Has Note'),
                  selected: _filterHasNote,
                  onSelected: (selected) {
                    setState(() => _filterHasNote = selected);
                    _applyQuickFilters(provider);
                  },
                  showCheckmark: false,
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: FilterChip(
                  label: const Text('Has QR'),
                  selected: _filterHasQr,
                  onSelected: (selected) {
                    setState(() => _filterHasQr = selected);
                    _applyQuickFilters(provider);
                  },
                  showCheckmark: false,
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: FilterChip(
                  label: const Text('This Week'),
                  selected: _filterThisWeek,
                  onSelected: (selected) {
                    setState(() => _filterThisWeek = selected);
                    _applyQuickFilters(provider);
                  },
                  showCheckmark: false,
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: FilterChip(
                  label: const Text('Untagged'),
                  selected: _filterUntagged,
                  onSelected: (selected) {
                    setState(() => _filterUntagged = selected);
                    _applyQuickFilters(provider);
                  },
                  showCheckmark: false,
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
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
    );
  }

  void _clearQuickFilters() {
    setState(() {
      _filterHasLink = false;
      _filterHasNote = false;
      _filterHasQr = false;
      _filterThisWeek = false;
      _filterUntagged = false;
    });
  }

  void _applyQuickFilters(ScreenshotProvider provider) {
    provider.searchWithFilters(
      hasLink: _filterHasLink,
      hasNote: _filterHasNote,
      hasQr: _filterHasQr,
      thisWeek: _filterThisWeek,
      untagged: _filterUntagged,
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

  /// Compact banner shown when Android 14+ limited access is granted. Loads the
  /// granted media and offers a path to full access.
  Widget _buildLimitedBanner(ScreenshotProvider provider) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      color: Theme.of(context).colorScheme.tertiaryContainer,
      child: Row(
        children: [
          Icon(
            Icons.warning_amber_rounded,
            color: Theme.of(context).colorScheme.onTertiaryContainer,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Limited photo access',
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: Theme.of(context).colorScheme.onTertiaryContainer,
                        fontWeight: FontWeight.w600,
                      ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Only granted media is indexed. Grant full access to index '
                  'everything.',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.onTertiaryContainer,
                      ),
                ),
              ],
            ),
          ),
          TextButton(
            onPressed: () async {
              await provider.openSettings();
              if (!mounted) return;
              final state = await provider.checkPermission();
              if (!mounted) return;
              setState(() {
                _permissionState = state;
                if (state == StoragePermissionStatus.limited) {
                  _showLimitedBanner = true;
                } else {
                  _showLimitedBanner = false;
                  _maybeStartIndexing();
                }
              });
            },
            child: const Text('Grant full access'),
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
      PageRouteBuilder<void>(
        opaque: false,
        pageBuilder: (context, animation, secondaryAnimation) =>
            ViewerScreen(
          initialIndex: index,
          items: provider.items,
          clipboardService: _clipboard,
          voiceInputService: _voice,
        ),
      ),
    );
  }
}

/// Pinned header holding the search bar and compact filter chips.
///
/// Stays glued to the top once the floating title bar scrolls away. When it is
/// collapsed/pinned at the very top ([overlapsContent]) it takes status-bar top
/// padding so it sits right under the status bar with no empty gap above it.
class _SearchBarHeader extends SliverPersistentHeaderDelegate {
  const _SearchBarHeader({required this.state, required this.provider});

  /// The home-screen state that owns the search bar / filter-chip widgets and
  /// their mutable filter state.
  final _HomeScreenState state;
  final ScreenshotProvider provider;

  /// Search bar (~56) + chips row (~40) + gap, with room for the status bar
  /// once the header is pinned at the top. The header is a fixed height so its
  /// painted extent always matches its layout extent (avoiding
  /// "layoutExtent exceeds paintExtent" when the viewport is small).
  static const double _kExtent = 152.0;

  @override
  double get minExtent => _kExtent;

  @override
  double get maxExtent => _kExtent;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) {
    final topPadding = overlapsContent ? MediaQuery.of(context).padding.top : 0.0;
    return SizedBox(
      height: maxExtent,
      child: Padding(
        padding: EdgeInsets.only(top: topPadding),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: state._buildSearchBar(provider),
            ),
            state._buildQuickFilterChips(provider),
          ],
        ),
      ),
    );
  }

  @override
  bool shouldRebuild(covariant _SearchBarHeader old) {
    // A new delegate is created on every HomeScreen build; always rebuild so
    // the chip selected states (read from [_HomeScreenState]) stay in sync
    // with the current filter state. The search field keeps its focus via its
    // stable key.
    return true;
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
