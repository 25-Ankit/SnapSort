// Desktop image/text clipboard adapter.
//
// The contract is deliberately small so widget tests can inject an in-memory
// fake and Android never depends on native Windows clipboard state.

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:super_clipboard/super_clipboard.dart';

/// Sniffs the common screenshot container formats so the clipboard receives
/// the correct native PNG/JPEG flavour instead of mislabelled bytes.
String imageMimeTypeForBytes(Uint8List bytes) {
  if (bytes.length >= 8 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47) {
    return 'image/png';
  }
  if (bytes.length >= 3 &&
      bytes[0] == 0xFF &&
      bytes[1] == 0xD8 &&
      bytes[2] == 0xFF) {
    return 'image/jpeg';
  }
  if (bytes.length >= 12 &&
      bytes[0] == 0x52 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x46 &&
      bytes[8] == 0x57 &&
      bytes[9] == 0x45 &&
      bytes[10] == 0x42 &&
      bytes[11] == 0x50) {
    return 'image/webp';
  }
  if (bytes.length >= 6 &&
      bytes[0] == 0x47 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46) {
    return 'image/gif';
  }
  if (bytes.length >= 2 && bytes[0] == 0x42 && bytes[1] == 0x4D) {
    return 'image/bmp';
  }
  return 'image/png';
}

/// Abstraction used by HomeScreen / ViewerScreen and by unit tests.
abstract class ClipboardService {
  /// Writes raw image bytes (not a file path) to the OS clipboard.
  Future<bool> copyImage(Uint8List bytes, {String mimeType = 'image/png'});

  /// Plain-text fallback for OCR text copy actions.
  Future<bool> copyText(String text);
}

/// Windows/macOS/Linux implementation backed by `super_clipboard`.
///
/// On Android (or when the plugin is unavailable) every call returns `false`;
/// callers keep their existing Android share/text behaviour.
class DesktopClipboardService implements ClipboardService {
  bool get isSupported =>
      !kIsWeb && (Platform.isWindows || Platform.isMacOS || Platform.isLinux);

  @override
  Future<bool> copyImage(
    Uint8List bytes, {
    String mimeType = 'image/png',
  }) async {
    if (!isSupported || bytes.isEmpty) return false;
    try {
      final clipboard = SystemClipboard.instance;
      if (clipboard == null) return false;

      final item = DataWriterItem(suggestedName: 'SnapSort screenshot');
      if (mimeType.contains('jpeg') || mimeType.contains('jpg')) {
        item.add(Formats.jpeg(bytes));
      } else if (mimeType.contains('webp')) {
        item.add(Formats.webp(bytes));
      } else if (mimeType.contains('gif')) {
        item.add(Formats.gif(bytes));
      } else if (mimeType.contains('bmp')) {
        item.add(Formats.bmp(bytes));
      } else {
        item.add(Formats.png(bytes));
      }
      await clipboard.write([item]);
      return true;
    } catch (_) {
      // Missing plugin/native library should never break screenshot browsing.
      return false;
    }
  }

  @override
  Future<bool> copyText(String text) async {
    if (!isSupported || text.isEmpty) return false;
    try {
      final clipboard = SystemClipboard.instance;
      if (clipboard == null) return false;
      final item = DataWriterItem();
      item.add(Formats.plainText(text));
      await clipboard.write([item]);
      return true;
    } catch (_) {
      return false;
    }
  }
}
