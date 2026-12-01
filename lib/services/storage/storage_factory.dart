// Creates the correct storage adapter for the current desktop/mobile target.

import 'dart:io';

import 'android_gallery_adapter.dart';
import 'screenshot_storage.dart';
import 'windows_folder_adapter.dart';

ScreenshotStorage createScreenshotStorage() {
  if (Platform.isAndroid) return AndroidGalleryAdapter();
  // Windows is the desktop target; the folder adapter also keeps Linux test
  // runs functional without touching Android-only plugins.
  return WindowsFolderAdapter();
}
