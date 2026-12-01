// Android OCR backed by Google ML Kit text recognition (Latin script).
//
// All ML Kit calls stay inside this class and are guarded by Platform.isAndroid
// so Windows/Linux builds never touch the Android-only platform channel.

import 'dart:io';

import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';

import 'ocr_engine.dart';

class AndroidMlkitOcr implements OcrEngine {
  AndroidMlkitOcr({bool? supported})
      : _supported = supported ?? Platform.isAndroid;

  final bool _supported;
  TextRecognizer? _textRecognizer;

  @override
  bool get isSupported => _supported;

  TextRecognizer _recognizer() {
    return _textRecognizer ??=
        TextRecognizer(script: TextRecognitionScript.latin);
  }

  @override
  Future<String> extractTextFromPath(String filePath) async {
    if (!_supported || filePath.isEmpty) return '';
    final inputImage = InputImage.fromFilePath(filePath);
    final recognizedText = await _recognizer().processImage(inputImage);
    return recognizedText.text;
  }

  @override
  Future<void> dispose() async {
    final recognizer = _textRecognizer;
    _textRecognizer = null;
    await recognizer?.close();
  }
}
