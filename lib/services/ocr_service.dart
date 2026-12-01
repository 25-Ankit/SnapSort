// Android ML Kit OCR wrapper + URL extractor.
//
// ML Kit is Android-only. Every recognizer call is guarded by Platform.isAndroid
// so Windows/Linux builds never touch the ML Kit platform channel.

import 'dart:io';

import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:snap_index/core/constants.dart';

class OcrService {
  static final OcrService _instance = OcrService._internal();
  factory OcrService() => _instance;
  OcrService._internal();

  TextRecognizer? _textRecognizer;

  /// OCR is only wired up on Android in Phase 1. Windows OCR is added later.
  bool get isSupported => Platform.isAndroid;

  TextRecognizer _recognizer() {
    return _textRecognizer ??=
        TextRecognizer(script: TextRecognitionScript.latin);
  }

  /// Extract text from an image file path. Returns an empty string on
  /// platforms without an OCR engine.
  Future<String> extractTextFromPath(String filePath) async {
    if (!isSupported) return '';
    final inputImage = InputImage.fromFilePath(filePath);
    final recognizedText = await _recognizer().processImage(inputImage);
    return recognizedText.text;
  }

  /// Extract URLs from text using regex.
  List<String> extractUrls(String text) {
    final matches = AppConstants.urlRegex.allMatches(text);
    final urls = <String>[];
    for (final match in matches) {
      String url = match.group(0)!.trim();
      // Normalize URLs (add https:// if missing for www. links).
      if (url.startsWith('www.')) {
        url = 'https://$url';
      }
      // Trim trailing punctuation that commonly follows links in text.
      url = url.replaceAll(RegExp(r'[.,;:!?\)\]]+$'), '');
      if (url.isNotEmpty) {
        urls.add(url);
      }
    }
    return urls;
  }

  /// Close the recognizer to free resources.
  Future<void> close() async {
    final recognizer = _textRecognizer;
    _textRecognizer = null;
    await recognizer?.close();
  }
}
