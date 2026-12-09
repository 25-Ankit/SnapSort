// Platform-neutral camera-roll contract for the Photos & Videos tab.
//
// This deliberately stays separate from ScreenshotStorage so the existing
// OCR-first screenshots permission/indexing path is not changed. Adapters here
// enumerate both images and videos and never invoke ML Kit.

import 'dart:io';
import 'dart:typed_data';

import 'screenshot_storage.dart';

/// A media item discovered in device storage, before metadata caching.
class StorageMedia {
  /// Android MediaStore ID or normalized Windows file path.
  final String id;

  /// Local path when the platform exposes one; empty on Android until needed.
  final String filePath;

  final bool isVideo;
  final DateTime createdAt;
  final int fileSize;
  final int width;
  final int height;
  final int durationMs;
  final String cameraModel;
  final String mimeType;

  const StorageMedia({
    required this.id,
    this.filePath = '',
    required this.isVideo,
    required this.createdAt,
    this.fileSize = 0,
    this.width = 0,
    this.height = 0,
    this.durationMs = 0,
    this.cameraModel = '',
    this.mimeType = '',
  });
}

/// Platform-neutral Photos & Videos storage API.
abstract class MediaStorage {
  /// Current permission WITHOUT prompting.
  Future<StoragePermissionStatus> checkPermission();

  /// Request image + video permission, prompting when the OS allows it.
  Future<StoragePermissionStatus> requestPermission();

  /// Open the OS app settings page when permission is permanently denied.
  Future<bool> openSettings();

  /// List every image and video, newest first.
  Future<List<StorageMedia>> listMedia();

  /// Load a small thumbnail (or video poster frame) for the grid.
  Future<Uint8List?> loadThumbnail(String id, {int size = 300});

  /// Load full bytes for the image viewer.
  Future<Uint8List?> loadFileBytes(String id);

  /// Resolve a local path for video playback.
  Future<String?> getFilePath(String id);

  /// Import image/video bytes into the platform media gallery/folder.
  /// Used by LAN sync for "Save to This Device".
  Future<StorageMedia?> importMedia(
    Uint8List bytes, {
    required String fileName,
    String? title,
    bool isVideo = false,
  });

  /// Import image/video from an existing file on disk (avoids full-file RAM buffering).
  /// Used by LAN sync for large video downloads.
  Future<StorageMedia?> importMediaFromFile(
    File sourceFile, {
    required String fileName,
    String? title,
    bool isVideo = false,
  });

  /// Delete a media item from platform storage. Returns true when deleted.
  Future<bool> delete(String id);

  /// Emits when the underlying folder changes (Windows watcher).
  Stream<void> get changes;

  Future<void> dispose();
}
