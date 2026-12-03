// Windows ScreenshotStorage implementation using dart:io only.
//
// Scans %USERPROFILE%\Pictures\Screenshots plus optional extra folders,
// decodes image headers for dimensions, and watches folders with a debounce.

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import 'screenshot_storage.dart';

class WindowsFolderAdapter implements ScreenshotStorage {
  WindowsFolderAdapter({
    String? screenshotsFolder,
    List<String> extraFolders = const [],
    Duration watchDebounce = const Duration(milliseconds: 400),
  })  : _screenshotsFolder = screenshotsFolder ?? _defaultScreenshotsFolder(),
        _extraFolders = List<String>.of(extraFolders),
        _watchDebounce = watchDebounce;

  final String _screenshotsFolder;
  final List<String> _extraFolders;
  final Duration _watchDebounce;

  final StreamController<void> _changes = StreamController<void>.broadcast();
  final List<StreamSubscription<FileSystemEvent>> _watchSubscriptions = [];
  final Map<String, Uint8List> _thumbnailCache = {};
  static const int _thumbnailCacheLimit = 300;

  Timer? _debounce;
  bool _watching = false;
  bool _disposed = false;

  static const Set<String> _imageExtensions = {
    '.png',
    '.jpg',
    '.jpeg',
    '.webp',
    '.bmp',
  };

  static String defaultScreenshotsFolder() => _defaultScreenshotsFolder();

  static String _defaultScreenshotsFolder() {
    final home = Platform.environment['USERPROFILE'] ??
        Platform.environment['HOME'] ??
        '';
    return p.join(home, 'Pictures', 'Screenshots');
  }

  List<String> get _folders => [_screenshotsFolder, ..._extraFolders];

  List<String> get extraFolders => List.unmodifiable(_extraFolders);

  /// Replaces the user-added folder list and restarts the watchers so newly
  /// selected locations start appearing in the grid immediately.
  Future<void> setExtraFolders(List<String> folders) async {
    _extraFolders
      ..clear()
      ..addAll(
        folders
            .map((folder) => folder.trim())
            .where((folder) => folder.isNotEmpty)
            .map(p.normalize),
      );
    for (final subscription in _watchSubscriptions) {
      await subscription.cancel();
    }
    _watchSubscriptions.clear();
    _watching = false;
    await _startWatching();
    _scheduleChange();
  }

  @override
  Stream<void> get changes => _changes.stream;

  @override
  Future<StoragePermissionStatus> checkPermission() async =>
      StoragePermissionStatus.granted;

  @override
  Future<StoragePermissionStatus> requestPermission() async =>
      StoragePermissionStatus.granted;

  @override
  Future<bool> openSettings() async => false;

  @override
  Future<List<StorageScreenshot>> listScreenshots() async {
    final seen = <String>{};
    final results = <StorageScreenshot>[];

    for (final folder in _folders) {
      final directory = Directory(folder);
      if (!await directory.exists()) continue;

      await for (final entity in directory.list(followLinks: false)) {
        if (entity is! File) continue;
        final path = p.normalize(entity.absolute.path);
        if (!seen.add(path)) continue;
        if (!_isImage(path)) continue;

        final stat = await entity.stat();
        final dimensions = await _readDimensions(entity);
        results.add(
          StorageScreenshot(
            id: path,
            filePath: path,
            createdAt: stat.modified,
            width: dimensions.$1,
            height: dimensions.$2,
          ),
        );
      }
    }

    results.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    await _startWatching();
    return results;
  }

  @override
  Future<Uint8List?> loadThumbnail(String id, {int size = 300}) async {
    final cacheKey = '$id:$size';
    final cached = _thumbnailCache[cacheKey];
    if (cached != null) return cached;

    final bytes = await loadFileBytes(id);
    if (bytes == null || bytes.isEmpty) return null;

    try {
      final decoded = img.decodeImage(bytes);
      if (decoded == null) return bytes;
      final thumbnail = img.copyResizeCropSquare(decoded, size: size);
      final encoded = img.encodeJpg(thumbnail, quality: 82);
      _cacheThumbnail(cacheKey, encoded);
      return encoded;
    } catch (_) {
      // Fall back to the original bytes if decoding fails (e.g. unusual codec).
      return bytes;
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
  Future<StorageScreenshot?> importImage(
    Uint8List bytes, {
    required String fileName,
    String? title,
  }) async {
    try {
      final directory = Directory(_screenshotsFolder);
      if (!await directory.exists()) {
        await directory.create(recursive: true);
      }

      final safeName = _sanitizeFileName(fileName);
      var target = File(p.join(directory.path, safeName));
      if (await target.exists()) {
        final base = p.basenameWithoutExtension(safeName);
        final extension = p.extension(safeName);
        target = File(
          p.join(
            directory.path,
            '${base}_${DateTime.now().millisecondsSinceEpoch}$extension',
          ),
        );
      }
      await target.writeAsBytes(bytes, flush: true);

      final dimensions = await _readDimensions(target);
      final stat = await target.stat();
      return StorageScreenshot(
        id: p.normalize(target.absolute.path),
        filePath: p.normalize(target.absolute.path),
        createdAt: stat.modified,
        width: dimensions.$1,
        height: dimensions.$2,
      );
    } catch (_) {
      return null;
    }
  }

  @override
  Future<bool> delete(String id) async {
    final file = File(id);
    if (!await file.exists()) return false;
    try {
      await file.delete();
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    _debounce?.cancel();
    for (final subscription in _watchSubscriptions) {
      await subscription.cancel();
    }
    _watchSubscriptions.clear();
    _thumbnailCache.clear();
    await _changes.close();
  }

  /// Drops cached thumbnails so the next grid paint re-reads files from disk.
  void clearThumbnailCache() {
    _thumbnailCache.clear();
  }

  void _cacheThumbnail(String key, Uint8List bytes) {
    if (_thumbnailCache.length >= _thumbnailCacheLimit) {
      _thumbnailCache.remove(_thumbnailCache.keys.first);
    }
    _thumbnailCache[key] = bytes;
  }

  Future<(int, int)> _readDimensions(File file) async {
    try {
      final bytes = await file.readAsBytes();
      final decoder = img.findDecoderForData(bytes);
      final info = decoder?.startDecode(bytes);
      return (info?.width ?? 0, info?.height ?? 0);
    } catch (_) {
      return (0, 0);
    }
  }

  Future<void> _startWatching() async {
    if (_watching || _disposed) return;
    _watching = true;

    for (final folder in _folders) {
      final directory = Directory(folder);
      if (!await directory.exists()) continue;
      try {
        final subscription = directory
            .watch(
              events: FileSystemEvent.create |
                  FileSystemEvent.modify |
                  FileSystemEvent.delete |
                  FileSystemEvent.move,
            )
            .listen((_) => _scheduleChange());
        _watchSubscriptions.add(subscription);
      } catch (_) {
        // A folder can disappear between exists() and watch().
      }
    }
  }

  void _scheduleChange() {
    if (_disposed) return;
    _debounce?.cancel();
    _debounce = Timer(_watchDebounce, () {
      if (!_disposed) _changes.add(null);
    });
  }

  static String _sanitizeFileName(String fileName) {
    final base = p.basename(fileName).replaceAll(RegExp(r'[<>:"/\\|?*]'), '_');
    final trimmed = base.trim();
    if (trimmed.isEmpty) {
      return 'snapsort_${DateTime.now().millisecondsSinceEpoch}.png';
    }
    if (p.extension(trimmed).isEmpty) return '$trimmed.png';
    return trimmed;
  }

  static bool _isImage(String path) =>
      _imageExtensions.contains(p.extension(path).toLowerCase());
}
