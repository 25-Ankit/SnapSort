// Selects the OCR implementation for the current platform.

import 'dart:io';

import 'android_mlkit_ocr.dart';
import 'ocr_engine.dart';
import 'windows_winrt_ocr.dart';

OcrEngine createOcrEngine() {
  if (Platform.isAndroid) return AndroidMlkitOcr();
  if (Platform.isWindows) return WindowsWinrtOcr();
  return const UnsupportedOcrEngine();
}
