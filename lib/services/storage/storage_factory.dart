// Creates the correct storage adapter for the current desktop/mobile target.

import 'dart:io';

import 'android_gallery_adapter.dart';
import 'android_media_adapter.dart';
import 'media_storage.dart';
import 'screenshot_storage.dart';
import 'windows_folder_adapter.dart';
import 'windows_media_adapter.dart';

ScreenshotStorage createScreenshotStorage() {
  if (Platform.isAndroid) return AndroidGalleryAdapter();
  // Windows is the desktop target; the folder adapter also keeps Linux test
  // runs functional without touching Android-only plugins.
  return WindowsFolderAdapter();
}

MediaStorage createMediaStorage() {
  if (Platform.isAndroid) return AndroidMediaAdapter();
  return WindowsMediaAdapter();
}
