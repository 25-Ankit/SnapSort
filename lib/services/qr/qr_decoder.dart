// Offline QR decoding for screenshot indexing.
//
// `qr_code_dart_decoder` is pure Dart on top of zxing_lib, so this path has no
// native `.so` dependency and behaves identically on Android 10-16 and
// Windows x64. Decoding runs inside a single `compute` isolate so callers never
// spawn a second nested isolate.
//
// To avoid wasting CPU on text-heavy screenshots:
//   * Only the QR Code format is enabled (no 1D / PDF417 / Aztec /
//     DataMatrix passes).
//   * Large screenshots are downscaled to at most [_qrMaxWidth] px wide before
//     decoding, so the expensive zxing MultiFormatReader pass runs on a small
//     image.

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:qr_code_dart_decoder/qr_code_dart_decoder.dart';

/// Max width (px) large screenshots are downscaled to before QR decoding.
const int _qrMaxWidth = 720;

class QrPayloadDecoder {
  const QrPayloadDecoder();

  /// Decodes the first QR payload in [bytes], or returns ''.
  Future<String> decode(Uint8List bytes) async =>
      compute(decodeBytes, bytes);

  /// Runs the QR decode without spawning a `compute` isolate, so callers that
  /// already run inside a background isolate (e.g. batch enrichment) can reuse
  /// it without nesting isolates.
  static Future<String> decodeBytes(Uint8List bytes) async {
    if (bytes.isEmpty) return '';
    try {
      final decoded = img.decodeImage(bytes);
      if (decoded == null) return '';

      final source = decoded.width > _qrMaxWidth
          ? img.copyResize(decoded, width: _qrMaxWidth)
          : decoded;
      final resizedBytes = img.encodePng(source);

      // QR Code only: no 1D barcode / PDF417 / Aztec / DataMatrix passes.
      final result = await QrCodeDartDecoder(
        formats: [BarcodeFormat.qrCode],
      ).decodeFile(resizedBytes);

      final text = result?.text.trim() ?? '';
      if (text.isEmpty) return '';
      // QR payloads are user data; cap pathological input before it reaches
      // SQLite/FTD and the viewer.
      return text.length > 4096 ? text.substring(0, 4096) : text;
    } catch (_) {
      return '';
    }
  }
}
