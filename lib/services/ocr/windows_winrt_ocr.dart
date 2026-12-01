// Windows OCR backed by the native WinRT Windows.Media.Ocr engine.
//
// The C++ side lives in windows/runner/winrt_ocr_plugin.{h,cpp} and is
// registered on MethodChannel('snapsort/winrt_ocr'). It adds no extra DLLs
// because it uses the OCR engine already bundled with Windows 10/11.

import 'dart:io';

import 'package:flutter/services.dart';

import 'ocr_engine.dart';

class WindowsWinrtOcr implements OcrEngine {
  WindowsWinrtOcr({MethodChannel? channel, bool? supported})
      : _channel = channel ?? const MethodChannel(channelName),
        _supported = supported ?? Platform.isWindows;

  /// Must match the channel name registered in flutter_window.cpp.
  static const String channelName = 'snapsort/winrt_ocr';

  /// Method handled by WinrtOcrPlugin.
  static const String recognizeTextMethod = 'recognizeText';

  final MethodChannel _channel;
  final bool _supported;

  @override
  bool get isSupported => _supported;

  @override
  Future<String> extractTextFromPath(String filePath) async {
    if (!_supported || filePath.isEmpty) return '';
    try {
      final text = await _channel.invokeMethod<String>(
        recognizeTextMethod,
        <String, dynamic>{'path': filePath},
      );
      return text ?? '';
    } on PlatformException {
      // A missing language pack or unreadable image should not stop indexing.
      return '';
    } on MissingPluginException {
      return '';
    }
  }

  @override
  Future<void> dispose() async {}
}
