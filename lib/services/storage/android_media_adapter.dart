// Android Photos & Videos adapter backed by photo_manager.
//
// Requests image + video access and lists the device's root "Recent" album.
// This path is intentionally OCR-free and separate from AndroidGalleryAdapter
// so the Screenshots tab keeps its image-only permission and OCR pipeline.

import 'dart:io';
import 'dart:typed_data';

import 'package:photo_manager/photo_manager.dart';

import 'media_storage.dart';
import 'screenshot_storage.dart';

class AndroidMediaAdapter implements MediaStorage {
  static const int _pageSize = 200;

  static const PermissionRequestOption _requestOption = PermissionRequestOption(
    androidPermission: AndroidPermission(
      type: RequestType.common,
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
  Future<List<StorageMedia>> listMedia() async {
    final albums = await PhotoManager.getAssetPathList(
      type: RequestType.common,
      onlyAll: true,
      // Explicit ordering keeps paged reads reliable on Android 10.
      filterOption: FilterOptionGroup(
        orders: const [
          OrderOption(type: OrderOptionType.createDate, asc: false),
        ],
      ),
    );
    if (albums.isEmpty) return const [];

    final album = albums.first;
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

    final results = <StorageMedia>[];
    for (final asset in assets) {
      var fileSize = 0;
      try {
        fileSize = await asset.fileSize;
      } catch (_) {
        // Some providers do not expose a size; the row stays usable.
      }
      final isVideo = asset.type == AssetType.video;
      results.add(
        StorageMedia(
          id: asset.id,
          // Android paths are resolved on demand via the MediaStore ID.
          filePath: '',
          isVideo: isVideo,
          createdAt: asset.createDateTime,
          fileSize: fileSize,
          width: asset.width,
          height: asset.height,
          durationMs: isVideo ? asset.duration * 1000 : 0,
          mimeType: asset.mimeType ??
              (isVideo ? 'video/mp4' : 'image/jpeg'),
        ),
      );
    }
    return results;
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
  Future<bool> delete(String id) async {
    try {
      final deleted = await PhotoManager.editor.deleteWithIds([id]);
      if (deleted.contains(id)) {
        _assetCache.remove(id);
        _thumbnailCache.removeWhere((key, _) => key.startsWith('$id:'));
        return true;
      }
      return false;
    } catch (_) {
      // The OS may cancel the scoped-storage delete confirmation.
      return false;
    }
  }

  @override
  Future<StorageMedia?> importMedia(
    Uint8List bytes, {
    required String fileName,
    String? title,
    bool isVideo = false,
  }) async {
    try {
      AssetEntity asset;
      if (isVideo) {
        // photo_manager's Android editor saves videos from a File on disk,
        // so stream the received bytes into a temp file first.
        final tempDir = await Directory.systemTemp.createTemp('snapsort_video');
        final tempFile = File('${tempDir.path}/$fileName');
        await tempFile.writeAsBytes(bytes);
        asset = await PhotoManager.editor.saveVideo(
          tempFile,
          relativePath: 'Movies/SnapSort',
        );
        await tempDir.delete(recursive: true);
      } else {
        asset = await PhotoManager.editor.saveImage(
          bytes,
          filename: fileName,
          title: title,
          relativePath: 'Pictures/SnapSort',
        );
      }
      _assetCache[asset.id] = asset;
      return StorageMedia(
        id: asset.id,
        filePath: '',
        isVideo: isVideo,
        createdAt: asset.createDateTime,
        fileSize: bytes.length,
        width: asset.width,
        height: asset.height,
        durationMs: isVideo ? asset.duration * 1000 : 0,
        mimeType: asset.mimeType ?? (isVideo ? 'video/mp4' : 'image/jpeg'),
      );
    } catch (_) {
      // Scoped storage can reject writes when the gallery is unavailable.
      return null;
    }
  }

  @override
  Future<StorageMedia?> importMediaFromFile(
    File sourceFile, {
    required String fileName,
    String? title,
    bool isVideo = false,
  }) async {
    try {
      AssetEntity asset;
      if (isVideo) {
        // Use saveVideo with the existing file directly (no copy needed).
        asset = await PhotoManager.editor.saveVideo(
          sourceFile,
          relativePath: 'Movies/SnapSort',
        );
      } else {
        // Use saveImageWithPath with the existing file directly.
        asset = await PhotoManager.editor.saveImageWithPath(
          sourceFile.path,
          title: title,
          relativePath: 'Pictures/SnapSort',
        );
      }
      _assetCache[asset.id] = asset;
      final stat = await sourceFile.stat();
      return StorageMedia(
        id: asset.id,
        filePath: '',
        isVideo: isVideo,
        createdAt: asset.createDateTime,
        fileSize: stat.size,
        width: asset.width,
        height: asset.height,
        durationMs: isVideo ? asset.duration * 1000 : 0,
        mimeType: asset.mimeType ?? (isVideo ? 'video/mp4' : 'image/jpeg'),
      );
    } catch (_) {
      // Scoped storage can reject writes when the gallery is unavailable.
      return null;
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

  static StoragePermissionStatus _mapPermission(PermissionState state) {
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
        return StoragePermissionStatus.granted;
    }
  }
}
