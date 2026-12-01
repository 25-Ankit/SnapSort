// ChangeNotifier holding grid items, search query, active filter, indexing progress.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:snap_index/core/constants.dart';
import 'package:snap_index/data/database_service.dart';
import 'package:snap_index/data/models/screenshot_item.dart';
import 'package:snap_index/services/indexing_service.dart';
import 'package:snap_index/services/storage/screenshot_storage.dart';
import 'package:snap_index/services/storage/storage_factory.dart';

class ScreenshotProvider extends ChangeNotifier {
  ScreenshotProvider({ScreenshotStorage? storage})
      : _storage = storage ?? createScreenshotStorage() {
    _indexing = IndexingService(_storage);
    // Windows folder watcher events (debounced by the adapter) trigger a
    // re-index so newly saved screenshots appear without a manual refresh.
    _storageSubscription = _storage.changes.listen((_) {
      if (_isInitialized && !_isIndexing) {
        runIndexing();
      }
    });
  }

  final DatabaseService _db = DatabaseService.instance;
  final ScreenshotStorage _storage;
  late final IndexingService _indexing;
  StreamSubscription<void>? _storageSubscription;

  List<ScreenshotItem> _items = [];
  String _searchQuery = '';
  String _activeFilter = AppConstants.filterAll;
  int _indexingProcessed = 0;
  int _indexingTotal = 0;
  bool _isIndexing = false;
  bool _isInitialized = false;
  bool _indexingStarted = false;
  bool _disposed = false;
  String? _errorMessage;

  List<ScreenshotItem> get items => _items;
  String get searchQuery => _searchQuery;
  String get activeFilter => _activeFilter;
  int get indexingProcessed => _indexingProcessed;
  int get indexingTotal => _indexingTotal;
  bool get isIndexing => _isIndexing;
  bool get isInitialized => _isInitialized;
  String? get errorMessage => _errorMessage;

  /// Platform storage used by tiles/viewer for thumbnails, files, and deletes.
  ScreenshotStorage get storage => _storage;

  /// Show indexing progress banner
  bool get showIndexingBanner => _isIndexing && _indexingTotal > 0;

  /// Current storage permission without prompting.
  Future<StoragePermissionStatus> checkPermission() =>
      _storage.checkPermission();

  /// Request storage permission, prompting when the OS allows it.
  Future<StoragePermissionStatus> requestPermission() =>
      _storage.requestPermission();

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
      await _db.init();
      await _loadItems();
      _isInitialized = true;
      _errorMessage = null;
    } catch (e) {
      _errorMessage = 'Initialization failed: ${_describe(e)}';
    }
    if (!_disposed) notifyListeners();
  }

  /// Load items based on current filter (no search query)
  Future<void> _loadItems() async {
    switch (_activeFilter) {
      case AppConstants.filterHasLinks:
        _items = await _db.getScreenshotsByHasLinks(true);
        break;
      case AppConstants.filterRecent:
        _items = await _db.getRecentScreenshots();
        break;
      default:
        _items = await _db.getAllScreenshots();
        break;
    }
  }

  /// Run indexing pipeline
  Future<void> runIndexing() async {
    try {
      await _indexing.runIndexing();
      await _loadItems();
      _errorMessage = null;
    } catch (e) {
      _errorMessage = 'Indexing failed: ${_describe(e)}';
    }
    if (!_disposed) notifyListeners();
  }

  /// Kick off indexing once on app launch (after permission is granted).
  Future<void> startInitialIndexing() async {
    if (_indexingStarted) return;
    _indexingStarted = true;
    await runIndexing();
  }

  /// Indexing progress callback
  void _onIndexingProgress(int processed, int total, bool isIndexing) {
    _indexingProcessed = processed;
    _indexingTotal = total;
    _isIndexing = isIndexing;
    if (!_disposed) notifyListeners();
  }

  /// Update search query with debounce
  void setSearchQuery(String query) {
    _searchQuery = query;
    _performSearch();
  }

  /// Set active filter chip
  Future<void> setFilter(String filter) async {
    _activeFilter = filter;
    try {
      if (_searchQuery.isEmpty) {
        await _loadItems();
      } else {
        await _performSearch();
      }
      _errorMessage = null;
    } catch (e) {
      _errorMessage = 'Could not apply filter: ${_describe(e)}';
    }
    if (!_disposed) notifyListeners();
  }

  /// Perform search with current filter
  Future<void> _performSearch() async {
    try {
      _items = await _db.searchScreenshotsWithFilter(
        _searchQuery,
        _activeFilter,
      );
      _errorMessage = null;
    } catch (e) {
      _errorMessage = 'Search failed: ${_describe(e)}';
    }
    if (!_disposed) notifyListeners();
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
