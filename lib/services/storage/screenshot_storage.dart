// Platform-neutral storage contract shared by Android and Windows.
//
// Nothing in this file may import photo_manager or ML Kit. Platform adapters
// live behind this interface so desktop builds never touch Android channels.

import 'dart:typed_data';

/// Permission state normalized across platforms.
enum StoragePermissionStatus {
  granted,
  limited,
  denied,
  restricted,
  notDetermined,
}

extension StoragePermissionStatusX on StoragePermissionStatus {
  /// Full or partial (Android 14+ selected media) access.
  bool get hasAccess =>
      this == StoragePermissionStatus.granted ||
      this == StoragePermissionStatus.limited;
}

/// A screenshot discovered in local storage, before OCR/indexing.
class StorageScreenshot {
  /// Android MediaStore ID or normalized Windows file path.
  final String id;

  /// Windows file path; empty on Android until resolved by the adapter.
  final String filePath;

  final DateTime createdAt;
  final int width;
  final int height;

  const StorageScreenshot({
    required this.id,
    required this.filePath,
    required this.createdAt,
    required this.width,
    required this.height,
  });
}

/// Platform-neutral screenshot storage API.
abstract class ScreenshotStorage {
  /// Current permission WITHOUT prompting.
  Future<StoragePermissionStatus> checkPermission();

  /// Request permission, prompting when the OS allows it.
  Future<StoragePermissionStatus> requestPermission();

  /// Open the OS app settings page when permission is permanently denied.
  Future<bool> openSettings();

  /// List every screenshot, newest first.
  Future<List<StorageScreenshot>> listScreenshots();

  /// Load a small thumbnail for the grid.
  Future<Uint8List?> loadThumbnail(String id, {int size = 300});

  /// Load full-resolution image bytes for the viewer and sharing.
  Future<Uint8List?> loadFileBytes(String id);

  /// Resolve a local file path when the platform exposes one.
  Future<String?> getFilePath(String id);

  /// Import image bytes into the platform screenshot gallery/folder.
  /// Used by LAN sync for "Save to This Device" and uploaded screenshots.
  Future<StorageScreenshot?> importImage(
    Uint8List bytes, {
    required String fileName,
    String? title,
  });

  /// Delete a screenshot from platform storage. Returns true when deleted.
  Future<bool> delete(String id);

  /// Emits when the underlying folder changes (Windows watcher).
  Stream<void> get changes;

  Future<void> dispose();
}
