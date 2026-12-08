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
      if (_initialized && !_loading) {
        unawaited(refresh());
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
  bool get isIndexing => _loading;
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

  Future<void> initialize() async {
    if (_initialized) return;
    _permissionLoading = true;
    _loading = true;
    _notify();
    try {
      await _db.init();
      _permissionState = await _storage.checkPermission();
      _hasPermission = _permissionState!.hasAccess;
      _initialized = true;
      if (_hasPermission) {
        await _syncAndLoad();
      }
      _errorMessage = null;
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
    if (_loading) return;
    if (!_hasPermission) {
      final status = await checkPermission();
      if (!status.hasAccess) return;
    }
    _loading = true;
    _notify();
    try {
      await _syncAndLoad();
      _errorMessage = null;
    } catch (error) {
      _errorMessage = 'Could not load photos and videos: ${_describe(error)}';
    } finally {
      _loading = false;
      _notify();
    }
  }

  Future<void> _syncAndLoad() async {
    final storageItems = await _storage.listMedia();
    final deviceIds = storageItems.map((item) => item.id).toSet();
    final cachedIds = await _db.getAllMediaIds();

    final orphaned = cachedIds.difference(deviceIds);
    if (orphaned.isNotEmpty) {
      await _db.deleteMediaItems(orphaned.toList());
    }

    if (storageItems.isNotEmpty) {
      final rows = storageItems.map(_toMediaItem).toList(growable: false);
      await _db.upsertMediaItems(rows);
    }

    await _loadItems();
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
    final normalized = (value == null || value.trim().isEmpty)
        ? null
        : value.trim();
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
