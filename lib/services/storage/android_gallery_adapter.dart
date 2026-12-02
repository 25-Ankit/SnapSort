// Android ScreenshotStorage implementation backed by photo_manager.
//
// All photo_manager calls stay inside this adapter. Android 10–16 safety
// requirements are preserved: explicit createDate ordering, 200-item paging,
// and `ps.hasAccess` handling (full + limited/selected media access).

import 'dart:typed_data';

import 'package:photo_manager/photo_manager.dart';

import 'screenshot_storage.dart';

class AndroidGalleryAdapter implements ScreenshotStorage {
  static const int _pageSize = 200;

  /// Images-only request option; no video and no media-location permission.
  static const PermissionRequestOption _requestOption = PermissionRequestOption(
    androidPermission: AndroidPermission(
      type: RequestType.image,
      mediaLocation: false,
    ),
  );

  final Map<String, AssetEntity> _assetCache = {};
  final Map<String, Uint8List> _thumbnailCache = {};
  static const int _thumbnailCacheLimit = 300;

  @override
  Stream<void> get changes => const Stream<void>.empty();

  @override
  Future<StoragePermissionStatus> checkPermission() async {
    // Use the same option for checking and requesting so Android reports the
    // exact permission bucket (images, no media location) in both paths.
    final state = await PhotoManager.getPermissionState(
      requestOption: _requestOption,
    );
    return _mapPermission(state);
  }

  @override
  Future<StoragePermissionStatus> requestPermission() async {
    final state = await PhotoManager.requestPermissionExtend(
      requestOption: _requestOption,
    );
    return _mapPermission(state);
  }

  @override
  Future<bool> openSettings() async {
    await PhotoManager.openSetting();
    return true;
  }

  @override
  Future<List<StorageScreenshot>> listScreenshots() async {
    final album = await _findScreenshotsAlbum();
    if (album == null) return const [];

    final assets = <AssetEntity>[];
    var page = 0;
    while (true) {
      final pageAssets = await album.getAssetListPaged(
        page: page,
        size: _pageSize,
      );
      assets.addAll(pageAssets);
      if (pageAssets.length < _pageSize) break;
      page++;
    }

    for (final asset in assets) {
      _assetCache[asset.id] = asset;
    }
    assets.sort((a, b) => b.createDateTime.compareTo(a.createDateTime));

    return assets
        .map(
          (asset) => StorageScreenshot(
            id: asset.id,
            // Android paths are resolved on demand via the MediaStore ID.
            filePath: '',
            createdAt: asset.createDateTime,
            width: asset.width,
            height: asset.height,
          ),
        )
        .toList();
  }

  @override
  Future<Uint8List?> loadThumbnail(String id, {int size = 300}) async {
    final cacheKey = '$id:$size';
    final cached = _thumbnailCache[cacheKey];
    if (cached != null) return cached;

    final asset = await _assetFor(id);
    if (asset == null) return null;
    final bytes = await asset.thumbnailDataWithSize(ThumbnailSize.square(size));
    if (bytes != null) _cacheThumbnail(cacheKey, bytes);
    return bytes;
  }

  @override
  Future<Uint8List?> loadFileBytes(String id) async {
    final asset = await _assetFor(id);
    if (asset == null) return null;
    final file = await asset.file;
    if (file == null) return null;
    return file.readAsBytes();
  }

  @override
  Future<String?> getFilePath(String id) async {
    final asset = await _assetFor(id);
    if (asset == null) return null;
    final file = await asset.file;
    return file?.path;
  }

  @override
  Future<StorageScreenshot?> importImage(
    Uint8List bytes, {
    required String fileName,
    String? title,
  }) async {
    try {
      final asset = await PhotoManager.editor.saveImage(
        bytes,
        filename: fileName,
        title: title,
        relativePath: 'Pictures/Screenshots',
      );
      _assetCache[asset.id] = asset;
      return StorageScreenshot(
        id: asset.id,
        filePath: '',
        createdAt: asset.createDateTime,
        width: asset.width,
        height: asset.height,
      );
    } catch (_) {
      // Scoped storage can reject writes when the gallery is unavailable.
      return null;
    }
  }

  @override
  Future<bool> delete(String id) async {
    try {
      final deleted = await PhotoManager.editor.deleteWithIds([id]);
      if (deleted.contains(id)) {
        _assetCache.remove(id);
        return true;
      }
      return false;
    } catch (_) {
      // The OS may cancel the scoped-storage delete confirmation.
      return false;
    }
  }

  @override
  Future<void> dispose() async {
    _assetCache.clear();
    _thumbnailCache.clear();
  }

  void _cacheThumbnail(String key, Uint8List bytes) {
    if (_thumbnailCache.length >= _thumbnailCacheLimit) {
      _thumbnailCache.remove(_thumbnailCache.keys.first);
    }
    _thumbnailCache[key] = bytes;
  }

  Future<AssetEntity?> _assetFor(String id) async {
    final cached = _assetCache[id];
    if (cached != null) return cached;
    final asset = await AssetEntity.fromId(id);
    if (asset != null) _assetCache[id] = asset;
    return asset;
  }

  Future<AssetPathEntity?> _findScreenshotsAlbum() async {
    final albums = await PhotoManager.getAssetPathList(
      type: RequestType.image,
      // Explicit ordering prevents Android 10 from producing an empty
      // `ORDER BY ... LIMIT` clause for paged reads.
      filterOption: FilterOptionGroup(
        orders: const [
          OrderOption(type: OrderOptionType.createDate, asc: false),
        ],
      ),
    );

    for (final album in albums) {
      if (album.name == 'Screenshots') return album;
    }

    const keywords = [
      'screenshot',
      'screen shot',
      'captures',
      'capture',
    ];
    for (final album in albums) {
      final lowerName = album.name.toLowerCase();
      for (final keyword in keywords) {
        if (lowerName.contains(keyword)) return album;
      }
    }

    return albums.isEmpty ? null : albums.first;
  }

  static StoragePermissionStatus _mapPermission(PermissionState state) {
    // `hasAccess` covers both full and limited (selected media) access, which
    // is the same predicate the provider uses before opening the gallery.
    if (state.hasAccess) {
      return state == PermissionState.limited
          ? StoragePermissionStatus.limited
          : StoragePermissionStatus.granted;
    }
    switch (state) {
      case PermissionState.denied:
        return StoragePermissionStatus.denied;
      case PermissionState.restricted:
        return StoragePermissionStatus.restricted;
      case PermissionState.notDetermined:
        return StoragePermissionStatus.notDetermined;
      case PermissionState.authorized:
      case PermissionState.limited:
        // Already handled by the hasAccess check above.
        return StoragePermissionStatus.granted;
    }
  }
}
