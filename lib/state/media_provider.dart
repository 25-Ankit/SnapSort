// State for the Photos & Videos tab: camera-roll metadata, lightweight
// filters, and local playback access. No OCR is ever started from this file.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:snap_index/data/database_service.dart';
import 'package:snap_index/data/models/media_item.dart';
import 'package:snap_index/services/storage/media_storage.dart';
import 'package:snap_index/services/storage/screenshot_storage.dart';
import 'package:snap_index/services/storage/storage_factory.dart';

class MediaProvider extends ChangeNotifier {
  MediaProvider({MediaStorage? storage})
      : _storage = storage ?? createMediaStorage() {
    _changesSubscription = _storage.changes.listen((_) {
      if (_initialized && !_loading && !_syncing) {
        unawaited(_backgroundSync());
      }
    });
  }

  final MediaStorage _storage;
  DatabaseService _db = DatabaseService.instance;
  StreamSubscription<void>? _changesSubscription;

  List<MediaItem> _items = const [];
  List<String> _cameraModels = const [];
  StoragePermissionStatus? _permissionState;
  bool _permissionLoading = true;
  bool _hasPermission = false;
  bool _initialized = false;
  bool _loading = false;
  bool _syncing = false;
  bool _disposed = false;
  String? _errorMessage;

  bool _videosOnly = false;
  bool _highResOnly = false;
  bool _largeFilesOnly = false;
  String? _cameraModel;

  List<MediaItem> get items => _items;
  List<String> get cameraModels => _cameraModels;
  StoragePermissionStatus? get permissionState => _permissionState;
  bool get permissionLoading => _permissionLoading;
  bool get hasPermission => _hasPermission;
  bool get isInitialized => _initialized;
  bool get isLoading => _loading;
  bool get isSyncing => _syncing;
  bool get isIndexing => _loading || _syncing;
  bool get hasCachedItems => _items.isNotEmpty;
  String? get errorMessage => _errorMessage;

  bool get videosOnly => _videosOnly;
  bool get highResOnly => _highResOnly;
  bool get largeFilesOnly => _largeFilesOnly;
  String? get cameraModel => _cameraModel;

  bool get hasActiveFilters =>
      _videosOnly ||
      _highResOnly ||
      _largeFilesOnly ||
      (_cameraModel != null && _cameraModel!.isNotEmpty);

  MediaStorage get storage => _storage;

  void useDatabaseForTesting(DatabaseService db) {
    _db = db;
  }

  /// Initializes the Photos & Videos tab.
  ///
  /// Cached `media_items` rows are loaded from SQLite before any device scan,
  /// so the grid can paint immediately on the first frame. When
  /// [backgroundSync] is true (the UI path) the incremental scan runs
  /// asynchronously and only notifies listeners when metadata actually
  /// changed. Tests and explicit callers can leave it false to await the scan.
  Future<void> initialize({bool backgroundSync = false}) async {
    if (_initialized) return;
    _permissionLoading = true;
    _loading = true;
    _notify();
    try {
      await _db.init();
      // Cached metadata first: this is a cheap indexed query and never touches
      // MediaStore or the filesystem.
      await _loadItems();
      _permissionState = await _storage.checkPermission();
      _hasPermission = _permissionState!.hasAccess;
      _initialized = true;
      _errorMessage = null;
      // Publish the cached grid as soon as permission is known, before the
      // potentially slow full-device scan starts.
      _permissionLoading = false;
      _loading = false;
      _notify();

      if (_hasPermission) {
        if (backgroundSync) {
          unawaited(_backgroundSync());
        } else {
          await _syncAndLoad(reloadAlways: true);
          _notify();
        }
      }
    } catch (error) {
      _errorMessage = 'Photos & Videos unavailable: ${_describe(error)}';
    } finally {
      _permissionLoading = false;
      _loading = false;
      _notify();
    }
  }

  Future<StoragePermissionStatus> checkPermission() async {
    final status = await _storage.checkPermission();
    _permissionState = status;
    _hasPermission = status.hasAccess;
    _notify();
    return status;
  }

  Future<StoragePermissionStatus> requestPermission() async {
    final status = await _storage.requestPermission();
    _permissionState = status;
    _hasPermission = status.hasAccess;
    _notify();
    if (_hasPermission) {
      await refresh();
    }
    return status;
  }

  Future<bool> openSettings() => _storage.openSettings();

  /// Re-scan the device roll and refresh the filtered grid.
  Future<void> refresh() async {
    if (_loading || _syncing) return;
    if (!_hasPermission) {
      final status = await checkPermission();
      if (!status.hasAccess) return;
    }
    _loading = true;
    _notify();
    try {
      await _syncAndLoad(reloadAlways: true);
      _errorMessage = null;
    } catch (error) {
      _errorMessage = 'Could not load photos and videos: ${_describe(error)}';
    } finally {
      _loading = false;
      _notify();
    }
  }

  /// Incremental scan used after the cached grid is already visible.
  Future<void> _backgroundSync() async {
    if (_syncing || _disposed) return;
    _syncing = true;
    try {
      final changed = await _syncAndLoad();
      if (changed && !_disposed) {
        _errorMessage = null;
        _notify();
      }
    } catch (error) {
      if (!_disposed) {
        _errorMessage =
            'Could not refresh photos and videos: ${_describe(error)}';
        _notify();
      }
    } finally {
      _syncing = false;
    }
  }

  /// Diffs the device roll against the SQLite cache and persists only new or
  /// changed rows. Returns true when the visible cache needs a reload.
  Future<bool> _syncAndLoad({bool reloadAlways = false}) async {
    final storageItems = await _storage.listMedia();
    final deviceItems = <String, MediaItem>{
      for (final item in storageItems) item.id: _toMediaItem(item),
    };
    final deviceIds = deviceItems.keys.toSet();
    final cached = await _db.getAllMediaItems();
    final cachedById = <String, MediaItem>{
      for (final item in cached) item.id: item,
    };

    final orphaned = cachedById.keys.toSet().difference(deviceIds);
    if (orphaned.isNotEmpty) {
      await _db.deleteMediaItems(orphaned.toList());
    }

    final changed = <MediaItem>[];
    for (final entry in deviceItems.entries) {
      final previous = cachedById[entry.key];
      if (previous == null) {
        changed.add(entry.value);
      } else if (_metadataChanged(previous, entry.value)) {
        // Preserve an already-computed checksum; it is unrelated to the
        // particular metadata field that changed.
        changed.add(entry.value.copyWith(sha256: previous.sha256));
      }
    }
    if (changed.isNotEmpty) {
      await _db.upsertMediaItems(changed);
    }

    final didChange = orphaned.isNotEmpty || changed.isNotEmpty;
    if (didChange || reloadAlways) {
      await _loadItems();
    }
    return didChange;
  }

  static bool _metadataChanged(MediaItem a, MediaItem b) {
    return a.path != b.path ||
        a.mediaType != b.mediaType ||
        a.createdAt != b.createdAt ||
        a.fileSize != b.fileSize ||
        a.width != b.width ||
        a.height != b.height ||
        a.durationMs != b.durationMs ||
        a.cameraModel != b.cameraModel ||
        a.mimeType != b.mimeType;
  }

  MediaItem _toMediaItem(StorageMedia media) {
    return MediaItem(
      id: media.id,
      path: media.filePath,
      mediaType: media.isVideo ? MediaType.video : MediaType.image,
      createdAt: media.createdAt.millisecondsSinceEpoch,
      fileSize: media.fileSize,
      width: media.width,
      height: media.height,
      durationMs: media.durationMs,
      cameraModel: media.cameraModel,
      mimeType: media.mimeType,
    );
  }

  Future<void> _loadItems() async {
    _items = await _db.searchMediaItems(
      videosOnly: _videosOnly,
      highResOnly: _highResOnly,
      largeFilesOnly: _largeFilesOnly,
      cameraModel: _cameraModel,
    );
    _cameraModels = await _db.getMediaCameraModels();
  }

  Future<void> setVideosOnly(bool value) async {
    if (_videosOnly == value) return;
    _videosOnly = value;
    await _reloadFilters();
  }

  Future<void> setHighResOnly(bool value) async {
    if (_highResOnly == value) return;
    _highResOnly = value;
    await _reloadFilters();
  }

  Future<void> setLargeFilesOnly(bool value) async {
    if (_largeFilesOnly == value) return;
    _largeFilesOnly = value;
    await _reloadFilters();
  }

  Future<void> setCameraModel(String? value) async {
    final normalized =
        (value == null || value.trim().isEmpty) ? null : value.trim();
    if (_cameraModel == normalized) return;
    _cameraModel = normalized;
    await _reloadFilters();
  }

  Future<void> clearFilters() async {
    if (!hasActiveFilters) return;
    _videosOnly = false;
    _highResOnly = false;
    _largeFilesOnly = false;
    _cameraModel = null;
    await _reloadFilters();
  }

  Future<void> _reloadFilters() async {
    try {
      await _loadItems();
      _errorMessage = null;
    } catch (error) {
      _errorMessage = 'Could not filter media: ${_describe(error)}';
    }
    _notify();
  }

  /// Deletes the underlying asset and its cached metadata row.
  Future<bool> deleteMedia(String id) async {
    try {
      final deleted = await _storage.delete(id);
      if (!deleted) {
        _errorMessage = 'Could not delete this item.';
        _notify();
        return false;
      }
      await _db.deleteMediaItems([id]);
      _items.removeWhere((item) => item.id == id);
      _errorMessage = null;
      _notify();
      return true;
    } catch (error) {
      _errorMessage = 'Could not delete this item: ${_describe(error)}';
      _notify();
      return false;
    }
  }

  void clearError() {
    if (_errorMessage == null) return;
    _errorMessage = null;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  static String _describe(Object error) =>
      error is String ? error : error.toString();

  @override
  void dispose() {
    _disposed = true;
    _changesSubscription?.cancel();
    _storage.dispose();
    super.dispose();
  }
}
