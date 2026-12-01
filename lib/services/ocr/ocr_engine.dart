// Platform-neutral OCR contract.
//
// Android (ML Kit) and Windows (WinRT) each provide an implementation behind
// this interface so the indexing pipeline never imports a platform channel.

/// Extracts text from a local image file.
abstract class OcrEngine {
  /// Whether this engine can run on the current platform.
  bool get isSupported;

  /// Extract text from [filePath]. Returns an empty string when OCR is
  /// unsupported, the file is missing, or recognition fails.
  Future<String> extractTextFromPath(String filePath);

  /// Release any native recognizer resources.
  Future<void> dispose();
}

/// Fallback used on platforms without an OCR implementation (e.g. Linux test
/// hosts or unsupported desktop targets).
class UnsupportedOcrEngine implements OcrEngine {
  const UnsupportedOcrEngine();

  @override
  bool get isSupported => false;

  @override
  Future<String> extractTextFromPath(String filePath) async => '';

  @override
  Future<void> dispose() async {}
}
