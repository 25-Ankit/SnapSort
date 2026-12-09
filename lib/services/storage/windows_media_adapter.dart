// Windows Photos & Videos adapter using dart:io + the pure-Dart image package.
//
// Recursively scans Pictures and Videos for common camera-roll formats. Image
// dimensions and JPEG camera make/model are read from file headers; MP4/MOV
// durations are probed directly so the grid can show a duration badge.

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import 'media_metadata.dart';
import 'media_storage.dart';
import 'screenshot_storage.dart';

class WindowsMediaAdapter implements MediaStorage {
  WindowsMediaAdapter({List<String>? roots})
      : _roots = List<String>.of(roots ?? _defaultRoots());

  final List<String> _roots;
  final Map<String, Uint8List> _thumbnailCache = {};
  static const int _thumbnailCacheLimit = 300;

  static const Set<String> _imageExtensions = {
    '.png',
    '.jpg',
    '.jpeg',
    '.webp',
    '.bmp',
    '.gif',
    '.tif',
    '.tiff',
  };

  static const Set<String> _videoExtensions = {
    '.mp4',
    '.mov',
    '.m4v',
    '.3gp',
    '.avi',
    '.mkv',
    '.webm',
    '.wmv',
  };

  static List<String> _defaultRoots() {
    final home =
        Platform.environment['USERPROFILE'] ?? Platform.environment['HOME'] ?? '';
    if (home.isEmpty) return const [];
    return [p.join(home, 'Pictures'), p.join(home, 'Videos')];
  }

  List<String> get roots => List.unmodifiable(_roots);

  @override
  Stream<void> get changes => const Stream<void>.empty();

  @override
  Future<StoragePermissionStatus> checkPermission() async =>
      StoragePermissionStatus.granted;

  @override
  Future<StoragePermissionStatus> requestPermission() async =>
      StoragePermissionStatus.granted;

  @override
  Future<bool> openSettings() async => false;

  @override
  Future<List<StorageMedia>> listMedia() async {
    final seen = <String>{};
    final results = <StorageMedia>[];

    for (final root in _roots) {
      final directory = Directory(root);
      if (!await directory.exists()) continue;

      await for (final entity in directory.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is! File) continue;
        final path = p.normalize(entity.absolute.path);
        if (!seen.add(path)) continue;

        final extension = p.extension(path).toLowerCase();
        final isVideo = _videoExtensions.contains(extension);
        final isImage = _imageExtensions.contains(extension);
        if (!isVideo && !isImage) continue;

        try {
          final stat = await entity.stat();
          if (isVideo) {
            results.add(
              StorageMedia(
                id: path,
                filePath: path,
                isVideo: true,
                createdAt: stat.modified,
                fileSize: stat.size,
                durationMs: await readMp4DurationMs(entity),
                mimeType: _videoMime(extension),
              ),
            );
          } else {
            final metadata = await _readImageMetadata(entity);
            results.add(
              StorageMedia(
                id: path,
                filePath: path,
                isVideo: false,
                createdAt: stat.modified,
                fileSize: stat.size,
                width: metadata.$1,
                height: metadata.$2,
                cameraModel: metadata.$3,
                mimeType: _imageMime(extension),
              ),
            );
          }
        } catch (_) {
          // A single unreadable file must not block the rest of the roll.
        }
      }
    }

    results.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return results;
  }

  @override
  Future<Uint8List?> loadThumbnail(String id, {int size = 300}) async {
    final cacheKey = '$id:$size';
    final cached = _thumbnailCache[cacheKey];
    if (cached != null) return cached;

    final extension = p.extension(id).toLowerCase();
    if (_videoExtensions.contains(extension)) return null;

    final bytes = await loadFileBytes(id);
    if (bytes == null || bytes.isEmpty) return null;

    try {
      final decoded = img.decodeImage(bytes);
      if (decoded == null) return null;
      final thumbnail = img.copyResizeCropSquare(decoded, size: size);
      final encoded = img.encodeJpg(thumbnail, quality: 82);
      _cacheThumbnail(cacheKey, encoded);
      return encoded;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<Uint8List?> loadFileBytes(String id) async {
    final file = File(id);
    if (!await file.exists()) return null;
    try {
      return await file.readAsBytes();
    } catch (_) {
      return null;
    }
  }

  @override
  Future<String?> getFilePath(String id) async {
    final file = File(id);
    return await file.exists() ? file.path : null;
  }

  @override
  Future<bool> delete(String id) async {
    final file = File(id);
    if (!await file.exists()) return false;
    try {
      await file.delete();
      _thumbnailCache.removeWhere((key, _) => key.startsWith('$id:'));
      return true;
    } catch (_) {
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
    final targetDir = isVideo
        ? Directory(p.join(_roots.firstWhere((r) => r.contains('Videos'), orElse: () => _roots.first), 'SnapSort'))
        : Directory(p.join(_roots.firstWhere((r) => r.contains('Pictures'), orElse: () => _roots.first), 'SnapSort'));
    await targetDir.create(recursive: true);
    final file = File(p.join(targetDir.path, fileName));
    try {
      await file.writeAsBytes(bytes);
      final stat = await file.stat();
      int width = 0, height = 0, durationMs = 0;
      if (!isVideo) {
        final metadata = await _readImageMetadata(file);
        width = metadata.$1;
        height = metadata.$2;
      } else {
        durationMs = await readMp4DurationMs(file);
      }
      return StorageMedia(
        id: file.path,
        filePath: file.path,
        isVideo: isVideo,
        createdAt: stat.modified,
        fileSize: bytes.length,
        width: width,
        height: height,
        durationMs: durationMs,
        mimeType: isVideo ? _videoMime(p.extension(fileName)) : _imageMime(p.extension(fileName)),
      );
    } catch (_) {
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
    final targetDir = isVideo
        ? Directory(p.join(_roots.firstWhere((r) => r.contains('Videos'), orElse: () => _roots.first), 'SnapSort'))
        : Directory(p.join(_roots.firstWhere((r) => r.contains('Pictures'), orElse: () => _roots.first), 'SnapSort'));
    await targetDir.create(recursive: true);
    final targetFile = File(p.join(targetDir.path, fileName));
    try {
      // Copy the file (sourceFile may be a temp file we own).
      await sourceFile.copy(targetFile.path);
      final stat = await targetFile.stat();
      int width = 0, height = 0, durationMs = 0;
      if (!isVideo) {
        final metadata = await _readImageMetadata(targetFile);
        width = metadata.$1;
        height = metadata.$2;
      } else {
        durationMs = await readMp4DurationMs(targetFile);
      }
      return StorageMedia(
        id: targetFile.path,
        filePath: targetFile.path,
        isVideo: isVideo,
        createdAt: stat.modified,
        fileSize: stat.size,
        width: width,
        height: height,
        durationMs: durationMs,
        mimeType: isVideo ? _videoMime(p.extension(fileName)) : _imageMime(p.extension(fileName)),
      );
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> dispose() async {
    _thumbnailCache.clear();
  }

  void clearThumbnailCache() => _thumbnailCache.clear();

  void _cacheThumbnail(String key, Uint8List bytes) {
    if (_thumbnailCache.length >= _thumbnailCacheLimit) {
      _thumbnailCache.remove(_thumbnailCache.keys.first);
    }
    _thumbnailCache[key] = bytes;
  }

  Future<(int, int, String)> _readImageMetadata(File file) async {
    try {
      final bytes = await file.readAsBytes();
      final decoder = img.findDecoderForData(bytes);
      final info = decoder?.startDecode(bytes);
      final extension = p.extension(file.path).toLowerCase();
      var cameraModel = '';
      if (extension == '.jpg' || extension == '.jpeg') {
        cameraModel = _cameraModel(img.decodeJpgExif(bytes));
      }
      return (info?.width ?? 0, info?.height ?? 0, cameraModel);
    } catch (_) {
      return (0, 0, '');
    }
  }

  static String _cameraModel(img.ExifData? exif) {
    if (exif == null) return '';
    try {
      final make = exif.imageIfd['Make']?.toString().trim() ?? '';
      final model = exif.imageIfd['Model']?.toString().trim() ?? '';
      if (model.isEmpty) return make;
      if (make.isEmpty) return model;
      if (model.toLowerCase().contains(make.toLowerCase())) return model;
      return '$make $model';
    } catch (_) {
      return '';
    }
  }

  static String _imageMime(String extension) {
    switch (extension) {
      case '.png':
        return 'image/png';
      case '.webp':
        return 'image/webp';
      case '.bmp':
        return 'image/bmp';
      case '.gif':
        return 'image/gif';
      case '.tif':
      case '.tiff':
        return 'image/tiff';
      default:
        return 'image/jpeg';
    }
  }

  static String _videoMime(String extension) {
    switch (extension) {
      case '.mov':
        return 'video/quicktime';
      case '.m4v':
        return 'video/x-m4v';
      case '.3gp':
        return 'video/3gpp';
      case '.avi':
        return 'video/x-msvideo';
      case '.mkv':
        return 'video/x-matroska';
      case '.webm':
        return 'video/webm';
      case '.wmv':
        return 'video/x-ms-wmv';
      default:
        return 'video/mp4';
    }
  }
}
