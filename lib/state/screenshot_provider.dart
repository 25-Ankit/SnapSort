// ChangeNotifier holding grid items, search query, smart filter, indexing progress.

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:snap_index/data/database_service.dart';
import 'package:snap_index/data/models/screenshot_item.dart';
import 'package:snap_index/data/models/smart_filter.dart';
import 'package:snap_index/services/desktop/watched_folders_service.dart';
import 'package:snap_index/services/indexing_service.dart';
import 'package:snap_index/services/notifications/progress_notification_service.dart';
import 'package:snap_index/services/storage/screenshot_storage.dart';
import 'package:snap_index/services/storage/storage_factory.dart';
import 'package:snap_index/services/storage/windows_folder_adapter.dart';
import 'package:snap_index/state/settings_provider.dart';

/// Snapshot of how many screenshots are indexed vs. still waiting for OCR.
class IndexStats {
  const IndexStats({required this.indexed, required this.pending});

  final int indexed;
  final int pending;

  int get total => indexed + pending;
}

class ScreenshotProvider extends ChangeNotifier {
  ScreenshotProvider({
    ScreenshotStorage? storage,
    WatchedFoldersService? watchedFoldersService,
    SettingsProvider? settings,
  })  : _storage = storage ?? createScreenshotStorage(),
        _watchedFoldersService =
            watchedFoldersService ?? WatchedFoldersService(),
        _settings = settings {
    _indexing = IndexingService(_storage, settings: settings);
    // Windows folder watcher events (debounced by the adapter) trigger a
    // re-index so newly saved screenshots appear without a manual refresh.
    // Respect the user's background OCR preference.
    _storageSubscription = _storage.changes.listen((_) {
      if (_isInitialized && !_isIndexing && _autoIndexEnabled) {
        runIndexing();
      }
    });
  }

  DatabaseService _db = DatabaseService.instance;
  final ScreenshotStorage _storage;
  final WatchedFoldersService _watchedFoldersService;
  final SettingsProvider? _settings;
  late final IndexingService _indexing;
  StreamSubscription<void>? _storageSubscription;
  List<String> _watchedFolders = const [];

  /// Inject a database service for testing (replaces the singleton).
  void useDatabaseForTesting(DatabaseService db) {
    _db = db;
  }

  List<ScreenshotItem> _items = [];
  SmartFilter _smartFilter = const SmartFilter();
  int _indexingProcessed = 0;
  int _indexingTotal = 0;
  bool _isIndexing = false;
  bool _isInitialized = false;
  bool _indexingStarted = false;
  bool _hasPermission = false;
  bool _disposed = false;
  String? _errorMessage;
  String? _searchSuggestion;

  // Live counts for sidebar badges
  List<SourceAppCount> _sourceAppCounts = [];
  Map<String, int> _smartCategoryCounts = {};
  Map<String, int> _deviceTypeCounts = {};
  Map<String, ScreenshotItem> _categoryCovers = const {};
  int _expiredCount = 0;

  List<ScreenshotItem> get items => _items;
  SmartFilter get smartFilter => _smartFilter;
  String get searchQuery => _smartFilter.query;
  int get indexingProcessed => _indexingProcessed;
  int get indexingTotal => _indexingTotal;
  bool get isIndexing => _isIndexing;
  bool get isInitialized => _isInitialized;
  bool get hasPermission => _hasPermission;
  String? get errorMessage => _errorMessage;

  /// Count of expired screenshots (expires_at < now). Updated during load/refresh.
  int get expiredCount => _expiredCount;

  /// "Did you mean?" correction for a zero-result query, if any.
  String? get searchSuggestion => _searchSuggestion;

  /// Platform storage used by tiles/viewer for thumbnails, files, and deletes.
  ScreenshotStorage get storage => _storage;

  /// Extra Windows folders persisted beyond Pictures\Screenshots.
  List<String> get watchedFolders => List.unmodifiable(_watchedFolders);

  /// Show indexing progress banner
  bool get showIndexingBanner => _isIndexing && _indexingTotal > 0;

  /// Background OCR for newly discovered screenshots (Settings toggle).
  bool get _autoIndexEnabled => _settings?.autoIndexNewScreenshots ?? true;

  /// Source apps with counts for the sidebar/drawer.
  List<SourceAppCount> get sourceAppCounts => _sourceAppCounts;

  /// Smart category counts for sidebar badges.
  Map<String, int> get smartCategoryCounts => _smartCategoryCounts;

  /// Newest cover screenshot per category (plus `All`) for category cards.
  Map<String, ScreenshotItem> get categoryCovers => _categoryCovers;

  /// Device type counts for sidebar badges.
  Map<String, int> get deviceTypeCounts => _deviceTypeCounts;

  /// Current storage permission without prompting.
  Future<StoragePermissionStatus> checkPermission() async {
    final status = await _storage.checkPermission();
    _hasPermission = status.hasAccess;
    if (!_disposed) notifyListeners();
    return status;
  }

  /// Request storage permission, prompting when the OS allows it.
  ///
  /// When access is granted the provider switches to the gallery immediately:
  /// the permission flag is published first, then the local screenshot list is
  /// loaded and indexing is kicked off without waiting for an app restart.
  Future<StoragePermissionStatus> requestPermission() async {
    final status = await _storage.requestPermission();
    _hasPermission = status.hasAccess;
    if (!_disposed) notifyListeners();

    if (_hasPermission) {
      await _loadItems();
      await _loadSidebarCounts();
      if (!_disposed) notifyListeners();
      unawaited(startInitialIndexing());
    }
    return status;
  }

  /// Open the OS settings page for manual permission grant.
  Future<bool> openSettings() => _storage.openSettings();

  /// Report an error from outside the provider (e.g. permission checks).
  void reportError(String message) {
    _errorMessage = message;
    if (!_disposed) notifyListeners();
  }

  /// Dismiss the error banner.
  void clearError() {
    if (_errorMessage == null) return;
    _errorMessage = null;
    if (!_disposed) notifyListeners();
  }

  static String _describe(Object error) =>
      error is String ? error : error.toString();

  /// Initialize provider - call once on app start
  Future<void> initialize() async {
    if (_isInitialized) return;
    try {
      _indexing.setProgressCallback(_onIndexingProgress);
      unawaited(ProgressNotificationService.instance.init());
      await _db.init();
      if (Platform.isWindows) {
        await loadWatchedFolders();
      }
      await _loadItems();
      await _loadSidebarCounts();
      _isInitialized = true;
      _errorMessage = null;
      // Load expired count asynchronously to avoid blocking initialization
      // and to prevent fake async timer issues in tests.
      unawaited(_loadExpiredCountAsync());
    } catch (e) {
      _errorMessage = 'Initialization failed: ${_describe(e)}';
    }
    if (!_disposed) notifyListeners();
  }

  /// Load items based on current smart filter
  Future<void> _loadItems() async {
    _items = await _db.searchScreenshotsWithSmartFilter(
      _smartFilter.query,
      _smartFilter.smartCategory.dbValue,
      _smartFilter.deviceType.dbValue,
      _smartFilter.sourceApp.value,
      _smartFilter.hasLinks,
      recentOnly: _smartFilter.recentOnly,
    );
    await _refreshSearchSuggestion();
  }

  /// Computes a byte-size-independent typo suggestion only when a real query
  /// returned zero rows.
  Future<void> _refreshSearchSuggestion() async {
    final query = _smartFilter.query.trim();
    if (query.isEmpty || _items.isNotEmpty) {
      _searchSuggestion = null;
      return;
    }
    try {
      _searchSuggestion = await _db.suggestSearchCorrection(query);
    } catch (_) {
      _searchSuggestion = null;
    }
  }

  /// Load live counts for sidebar badges
  Future<void> _loadSidebarCounts() async {
    _sourceAppCounts = await _db.getSourceAppCounts();
    _smartCategoryCounts = await _db.getSmartCategoryCounts();
    _deviceTypeCounts = await _db.getDeviceTypeCounts();
    _categoryCovers = await _db.getLatestScreenshotPerCategory();
  }

  /// Load expired count asynchronously (non-blocking).
  Future<void> _loadExpiredCountAsync() async {
    try {
      _expiredCount = await _db.getExpiredCount();
      if (!_disposed) notifyListeners();
    } catch (_) {
      // Ignore
    }
  }

  /// Run indexing pipeline
  Future<void> runIndexing() async {
    try {
      await _indexing.runIndexing();
      await _loadItems();
      await _loadSidebarCounts();
      await _loadExpiredCountAsync();
      _errorMessage = null;
    } catch (e) {
      _errorMessage = 'Indexing failed: ${_describe(e)}';
    }
    if (!_disposed) notifyListeners();
  }

  /// Kick off indexing once on app launch (after permission is granted).
  ///
  /// When "Auto-Index New Screenshots" is disabled the automatic pass is
  /// skipped; pull-to-refresh and the Settings re-index button still work.
  Future<void> startInitialIndexing() async {
    if (_indexingStarted) return;
    _indexingStarted = true;
    if (!_autoIndexEnabled) return;
    await runIndexing();
  }

  /// Indexing progress callback
  void _onIndexingProgress(int processed, int total, bool isIndexing) {
    _indexingProcessed = processed;
    _indexingTotal = total;
    _isIndexing = isIndexing;
    unawaited(
      ProgressNotificationService.instance.updateIndexing(
        processed: processed,
        total: total,
        isIndexing: isIndexing,
      ),
    );
    if (!_disposed) notifyListeners();
  }

  /// Update search query with debounce (called from HomeScreen debounced timer)
  void setSearchQuery(String query) {
    _smartFilter = _smartFilter.copyWith(query: query);
    _performSearch();
  }

  /// Update smart category filter
  Future<void> setSmartCategory(SmartCategory category) async {
    _smartFilter = _smartFilter.copyWith(smartCategory: category);
    await _performSearch();
  }

  /// Update device type filter
  Future<void> setDeviceType(DeviceType deviceType) async {
    _smartFilter = _smartFilter.copyWith(deviceType: deviceType);
    await _performSearch();
  }

  /// Update source app filter
  Future<void> setSourceApp(SourceAppFilter sourceApp) async {
    _smartFilter = _smartFilter.copyWith(sourceApp: sourceApp);
    await _performSearch();
  }

  /// Toggle hasLinks filter
  Future<void> setHasLinks(bool hasLinks) async {
    _smartFilter = _smartFilter.copyWith(hasLinks: hasLinks);
    await _performSearch();
  }

  /// Toggle the last-7-days filter
  Future<void> setRecentOnly(bool recentOnly) async {
    _smartFilter = _smartFilter.copyWith(recentOnly: recentOnly);
    await _performSearch();
  }

  /// Clear all filters except search query
  Future<void> clearFilters() async {
    _smartFilter = _smartFilter.copyWith(
      smartCategory: SmartCategory.all,
      deviceType: DeviceType.all,
      sourceApp: SourceAppFilter.all,
      hasLinks: false,
      recentOnly: false,
    );
    await _performSearch();
  }

  /// Perform search with current smart filter
  Future<void> _performSearch() async {
    try {
      _items = await _db.searchScreenshotsWithSmartFilter(
        _smartFilter.query,
        _smartFilter.smartCategory.dbValue,
        _smartFilter.deviceType.dbValue,
        _smartFilter.sourceApp.value,
        _smartFilter.hasLinks,
        recentOnly: _smartFilter.recentOnly,
      );
      _errorMessage = null;
    } catch (e) {
      _errorMessage = 'Search failed: ${_describe(e)}';
    }
    await _refreshSearchSuggestion();
    if (!_disposed) notifyListeners();
  }

  /// Update tags and note for a screenshot, persisting to SQLite and FTS4.
  Future<void> updateTagsAndNote(
    String assetId,
    List<String> tags,
    String note,
  ) async {
    try {
      // Normalize tags: lowercase, trim, deduplicate
      final normalizedTags = tags
          .map((t) => t.trim().toLowerCase())
          .where((t) => t.isNotEmpty)
          .toSet()
          .toList();
      await _db.updateTagsAndNote(assetId, normalizedTags, note);

      // Update local item immediately for instant UI feedback
      final index = _items.indexWhere((item) => item.assetId == assetId);
      if (index != -1) {
        _items[index] = _items[index].copyWith(
          tags: normalizedTags,
          note: note,
        );
      }
      _errorMessage = null;
      if (!_disposed) notifyListeners();
    } catch (e) {
      _errorMessage = 'Could not update tags/note: ${_describe(e)}';
      if (!_disposed) notifyListeners();
    }
  }

  /// Delete a screenshot from platform storage and the local database.
  /// Returns true when the underlying file/asset was actually removed.
  Future<bool> deleteScreenshot(String assetId) async {
    try {
      final deleted = await _storage.delete(assetId);
      if (!deleted) {
        _errorMessage = 'Could not delete screenshot.';
        if (!_disposed) notifyListeners();
        return false;
      }
      await _db.deleteScreenshot(assetId);
      _items.removeWhere((item) => item.assetId == assetId);
      await _loadSidebarCounts();
      _errorMessage = null;
      if (!_disposed) notifyListeners();
      return true;
    } catch (e) {
      _errorMessage = 'Could not delete screenshot: ${_describe(e)}';
      if (!_disposed) notifyListeners();
      return false;
    }
  }

  /// Refresh all data (pull-to-refresh)
  Future<void> refresh() async {
    await runIndexing();
  }

  /// Most recent screenshot per category for the visual category cards.
  Future<Map<String, ScreenshotItem>> loadCategoryCovers() {
    return _db.getLatestScreenshotPerCategory();
  }

  /// Counts indexed rows and screenshots still waiting for OCR.
  Future<IndexStats> loadIndexStats() async {
    final indexed = await _db.getCount();
    var pending = 0;
    try {
      final device = await _storage.listScreenshots();
      final indexedIds = await _db.getAllAssetIds();
      pending = device.where((item) => !indexedIds.contains(item.id)).length;
    } catch (_) {
      // Storage can be unavailable while permission is being granted.
    }
    return IndexStats(indexed: indexed, pending: pending);
  }

  /// Re-runs RuleEngine classification across every stored screenshot.
  ///
  /// Returns the number of rows that changed. This is intentionally explicit
  /// (Settings button) so legacy hex-hash source-app rows are repaired
  /// immediately instead of waiting for the next full indexing pass.
  Future<int> reindexSmartFolders() async {
    _isIndexing = true;
    _indexingProcessed = 0;
    _indexingTotal = 0;
    if (!_disposed) notifyListeners();
    try {
      final updated = await _indexing.reindexSmartFolders();
      await _loadItems();
      await _loadSidebarCounts();
      _errorMessage = null;
      return updated;
    } catch (e) {
      _errorMessage = 'Re-index failed: ${_describe(e)}';
      return 0;
    } finally {
      _isIndexing = false;
      if (!_disposed) notifyListeners();
    }
  }

  /// Clears decoded thumbnail caches (Windows adapter + Flutter image cache).
  Future<void> clearThumbnailCache() async {
    final storage = _storage;
    if (storage is WindowsFolderAdapter) {
      storage.clearThumbnailCache();
    }
    PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
    if (!_disposed) notifyListeners();
  }

  /// Copies the SQLite database to [destinationPath] or Downloads.
  Future<String?> exportDatabaseBackup({String? destinationPath}) {
    return _db.exportBackup(destinationPath: destinationPath);
  }

  /// Loads the persisted extra-folder list and applies it to the adapter.
  Future<void> loadWatchedFolders() async {
    _watchedFolders = await _watchedFoldersService.load();
    await _applyWatchedFolders();
    if (!_disposed) notifyListeners();
  }

  /// Adds a folder chosen via file_selector and persists it locally.
  Future<void> addWatchedFolder(String folder) async {
    _watchedFolders = await _watchedFoldersService.add(folder);
    await _applyWatchedFolders();
    if (!_disposed) notifyListeners();
    unawaited(runIndexing());
  }

  /// Removes an extra folder and persists the updated list.
  Future<void> removeWatchedFolder(String folder) async {
    _watchedFolders = await _watchedFoldersService.remove(folder);
    await _applyWatchedFolders();
    if (!_disposed) notifyListeners();
    unawaited(runIndexing());
  }

  Future<void> _applyWatchedFolders() async {
    final storage = _storage;
    if (storage is WindowsFolderAdapter) {
      await storage.setExtraFolders(_watchedFolders);
    }
  }

  // ===== Saved Searches =====

  /// Save the current query/filters as a named search.
  Future<int> saveSearch({
    required String name,
    required String sortOrder,
    required int gridColumns,
  }) async {
    // Build filters map from current smart filter
    final filters = <String, dynamic>{};
    if (_smartFilter.hasLinks) filters['hasLink'] = true;
    if (_smartFilter.recentOnly) filters['thisWeek'] = true;
    if (_smartFilter.smartCategory != SmartCategory.all) {
      filters['smartCategory'] = _smartFilter.smartCategory.dbValue;
    }
    if (_smartFilter.deviceType != DeviceType.all) {
      filters['deviceType'] = _smartFilter.deviceType.dbValue;
    }
    if (!_smartFilter.sourceApp.isAll) {
      filters['sourceApp'] = _smartFilter.sourceApp.value;
    }
    // Note: hasNote, hasQr, untagged, dominantColor, isDarkTheme are not in SmartFilter yet
    // They will be added via the quick filter chips UI

    return await _db.insertSavedSearch(
      name: name,
      query: _smartFilter.query,
      filters: filters,
      sortOrder: sortOrder,
      gridColumns: gridColumns,
    );
  }

  /// Get all saved searches with live match counts.
  Future<List<SavedSearch>> getSavedSearches() async {
    return await _db.getSavedSearches();
  }

  /// Rename a saved search.
  Future<void> renameSavedSearch(int id, String newName) async {
    await _db.renameSavedSearch(id, newName);
  }

  /// Delete a saved search.
  Future<void> deleteSavedSearch(int id) async {
    await _db.deleteSavedSearch(id);
  }

  // ===== Expiry / Temporary Screenshots =====

  /// Update expiry for a screenshot (24h, 7d, 30d, or null to clear).
  Future<void> updateExpiry(String assetId, int? expiresAt) async {
    await _db.updateExpiry(assetId, expiresAt);
    // Update local item
    final index = _items.indexWhere((item) => item.assetId == assetId);
    if (index != -1) {
      _items[index] = _items[index].copyWith(expiresAt: expiresAt);
    }
    // Refresh expired count
    _expiredCount = await _db.getExpiredCount();
    if (!_disposed) notifyListeners();
  }

  /// Get all expired screenshots.
  Future<List<ScreenshotItem>> getExpiredScreenshots() async {
    return await _db.getExpiredScreenshots();
  }

  /// Delete all expired screenshots (files + DB rows).
  Future<int> deleteExpiredScreenshots() async {
    final deleted = await _db.deleteExpiredScreenshots();
    if (deleted > 0) {
      await _loadItems();
      await _loadSidebarCounts();
      await _loadExpiredCountAsync();
    }
    return deleted;
  }

  // ===== Quick Filters + Visual Filters Search =====

  /// Search with quick filters (hasLink, hasNote, hasQr, thisWeek, untagged)
  /// and visual filters (dominantColor, isDarkTheme) combined with FTS.
  Future<void> searchWithFilters({
    String? query,
    bool? hasLink,
    bool? hasNote,
    bool? hasQr,
    bool? thisWeek,
    bool? untagged,
    String? dominantColor,
    bool? isDarkTheme,
    String? smartCategory,
    String? deviceType,
    String? sourceApp,
    bool? hasLinks,
    bool? recentOnly,
  }) async {
    _smartFilter = _smartFilter.copyWith(
      query: query ?? _smartFilter.query,
      hasLinks: hasLinks ?? _smartFilter.hasLinks,
      recentOnly: recentOnly ?? _smartFilter.recentOnly,
      smartCategory: smartCategory != null
          ? SmartCategory.fromDbValue(smartCategory)
          : _smartFilter.smartCategory,
      deviceType: deviceType != null
          ? DeviceType.fromDbValue(deviceType)
          : _smartFilter.deviceType,
      sourceApp: sourceApp != null && sourceApp != 'All'
          ? SourceAppFilter.app(sourceApp, 0)
          : sourceApp == 'All'
              ? SourceAppFilter.all
              : _smartFilter.sourceApp,
    );

    try {
      _items = await _db.searchScreenshotsWithFilters(
        query: _smartFilter.query,
        hasLink: hasLink ?? false,
        hasNote: hasNote ?? false,
        hasQr: hasQr ?? false,
        thisWeek: thisWeek ?? false,
        untagged: untagged ?? false,
        dominantColor: dominantColor,
        isDarkTheme: isDarkTheme,
        smartCategory: smartCategory,
        deviceType: deviceType,
        sourceApp: sourceApp,
        hasLinks: _smartFilter.hasLinks,
        recentOnly: _smartFilter.recentOnly,
      );
      _errorMessage = null;
    } catch (e) {
      _errorMessage = 'Search failed: ${_describe(e)}';
    }
    await _refreshSearchSuggestion();
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _storageSubscription?.cancel();
    _indexing.dispose();
    _storage.dispose();
    _db.close();
    super.dispose();
  }
}
