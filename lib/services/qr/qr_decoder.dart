// Offline QR/barcode decoding for screenshot indexing.
//
// `qr_code_dart_decoder` is pure Dart on top of zxing_lib, so this path has no
// native `.so` dependency and behaves identically on Android 10-16 and
// Windows x64. Decoding runs inside `compute` so the UI isolate never stalls
// on large screenshots.

import 'package:flutter/foundation.dart';
import 'package:qr_code_dart_decoder/qr_code_dart_decoder.dart';

class QrPayloadDecoder {
  const QrPayloadDecoder();

  /// Decodes the first QR/barcode payload in [bytes], or returns ''.
  Future<String> decode(Uint8List bytes) async {
    if (bytes.isEmpty) return '';
    try {
      return await compute(decodeQrPayloadInIsolate, bytes);
    } catch (_) {
      return '';
    }
  }
}

/// Top-level entry point required by `compute`.
Future<String> decodeQrPayloadInIsolate(Uint8List bytes) async {
  if (bytes.isEmpty) return '';
  try {
    final result = await QrCodeDartDecoder().decodeFile(bytes);
    final text = result?.text.trim() ?? '';
    if (text.isEmpty) return '';
    // QR payloads are user data; cap pathological input before it reaches
    // SQLite/FTD and the viewer.
    return text.length > 4096 ? text.substring(0, 4096) : text;
  } catch (_) {
    return '';
  }
}
