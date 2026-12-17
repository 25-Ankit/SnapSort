// Image analysis utilities: dominant color bucket, luminance, and difference hash (dHash).
//
// Runs in a background isolate to keep the UI thread responsive.
//
// The full-resolution screenshot is never decoded in pure Dart. A tiny 64x64
// thumbnail is decoded through the native image codec
// (`ui.instantiateImageCodec(bytes, targetWidth: 64)`), and the color /
// luminance / dHash analysis runs on that thumbnail. When the native codec is
// unavailable (e.g. unit tests without a Flutter binding) it falls back to a
// pure-Dart `package:image` decode, which is correct for small images.

import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
/// Color bucket for dominant color filtering.
enum ColorBucket {
  red('Red', 0xFFFF0000),
  orange('Orange', 0xFFFFA500),
  yellow('Yellow', 0xFFFFFF00),
  green('Green', 0xFF00FF00),
  blue('Blue', 0xFF0000FF),
  purple('Purple', 0xFF800080),
  neutral('Neutral', 0xFF808080);

  const ColorBucket(this.label, this.swatch);

  final String label;
  final int swatch;

  static const List<ColorBucket> all = [
    ColorBucket.red,
    ColorBucket.orange,
    ColorBucket.yellow,
    ColorBucket.green,
    ColorBucket.blue,
    ColorBucket.purple,
    ColorBucket.neutral,
  ];

  /// Returns the bucket whose swatch is closest in RGB space.
  static ColorBucket fromRgb(int r, int g, int b) {
    double bestDist = double.infinity;
    var best = ColorBucket.neutral;
    for (final bucket in all) {
      final sr = (bucket.swatch >> 16) & 0xFF;
      final sg = (bucket.swatch >> 8) & 0xFF;
      final sb = bucket.swatch & 0xFF;
      final dr = r - sr;
      final dg = g - sg;
      final db = b - sb;
      final dist = dr * dr + dg * dg + db * db;
      if (dist < bestDist) {
        bestDist = dist.toDouble();
        best = bucket;
      }
    }
    return best;
  }
}

/// Result of image analysis: dominant color bucket, dark theme flag, and dHash.
class ImageAnalysis {
  const ImageAnalysis({
    required this.dominantColor,
    required this.isDarkTheme,
    required this.dhash,
  });

  final ColorBucket dominantColor;
  final bool isDarkTheme;
  final String dhash; // 16-char hex string (64 bits)

  Map<String, dynamic> toJson() => {
        'dominantColor': dominantColor.name,
        'isDarkTheme': isDarkTheme,
        'dhash': dhash,
      };

  static ImageAnalysis fromJson(Map<String, dynamic> json) => ImageAnalysis(
        dominantColor: ColorBucket.values.firstWhere(
          (e) => e.name == json['dominantColor'],
          orElse: () => ColorBucket.neutral,
        ),
        isDarkTheme: json['isDarkTheme'] as bool? ?? false,
        dhash: json['dhash'] as String? ?? '',
      );
}

/// Analyzes an image (downsampled to 8x8) to compute dominant color, luminance,
/// and a 64-bit difference hash (dHash).
class ImageAnalyzer {
  const ImageAnalyzer();

  /// Analyzes [bytes] and returns [ImageAnalysis].
  ///
  /// Decodes a tiny 64x64 thumbnail via the native image codec so full-res
  /// screenshots are never decoded in pure Dart. Falls back to a pure-Dart
  /// `package:image` decode when the native codec is unavailable.
  Future<ImageAnalysis> analyze(Uint8List bytes) async =>
      compute(analyzeBytes, bytes);

  /// Runs the analysis without spawning a `compute` isolate, so callers that
  /// already run inside a background isolate (e.g. batch enrichment) can reuse
  /// it without nesting isolates.
  static Future<ImageAnalysis> analyzeBytes(Uint8List bytes) async {
    if (bytes.isEmpty) {
      return const ImageAnalysis(
        dominantColor: ColorBucket.neutral,
        isDarkTheme: false,
        dhash: '',
      );
    }
    try {
      final codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: 64,
        targetHeight: 64,
      );
      final frame = await codec.getNextFrame();
      final byteData = await frame.image.toByteData();
      if (byteData == null) {
        return const ImageAnalysis(
          dominantColor: ColorBucket.neutral,
          isDarkTheme: false,
          dhash: '',
        );
      }
      final small = img.Image.fromBytes(
        width: frame.image.width,
        height: frame.image.height,
        bytes: byteData.buffer,
        numChannels: 4,
        order: img.ChannelOrder.rgba,
      );
      return _analyzeSmallImage(small);
    } catch (_) {
      // Fallback: pure-Dart decode. Correct for tiny images; full-res
      // screenshots in production take the native-codec path above.
      final decoded = img.decodeImage(bytes);
      if (decoded == null) {
        return const ImageAnalysis(
          dominantColor: ColorBucket.neutral,
          isDarkTheme: false,
          dhash: '',
        );
      }
      return _analyzeSmallImage(img.copyResize(decoded, width: 64, height: 64));
    }
  }
}

/// Runs color, luminance, and dHash analysis on a small [img.Image].
ImageAnalysis _analyzeSmallImage(img.Image small) {
  // Downsample to 8x8 for color/luminance analysis.
  final color8 = img.copyResize(small, width: 8, height: 8);

  // Compute average RGB and luminance.
  double rSum = 0, gSum = 0, bSum = 0;
  double lumSum = 0;
  for (int y = 0; y < 8; y++) {
    for (int x = 0; x < 8; x++) {
      final pixel = color8.getPixel(x, y);
      final r = pixel.r;
      final g = pixel.g;
      final b = pixel.b;
      rSum += r;
      gSum += g;
      bSum += b;
      // Relative luminance (sRGB -> linear approximation)
      lumSum += 0.2126 * r + 0.7152 * g + 0.0722 * b;
    }
  }
  const count = 64;
  final avgR = (rSum / count).round();
  final avgG = (gSum / count).round();
  final avgB = (bSum / count).round();
  final avgLum = lumSum / count / 255.0; // Normalize to 0..1

  final dominant = ColorBucket.fromRgb(avgR, avgG, avgB);
  final isDark = avgLum < 0.45;

  // Compute dHash: downsample to 9x8 grayscale, compare adjacent pixels.
  final gray9x8 = img.copyResize(small, width: 9, height: 8);
  int hash = 0;
  for (int y = 0; y < 8; y++) {
    for (int x = 0; x < 8; x++) {
      final left = gray9x8.getPixel(x, y);
      final right = gray9x8.getPixel(x + 1, y);
      final leftLum = (0.2126 * left.r + 0.7152 * left.g + 0.0722 * left.b).round();
      final rightLum = (0.2126 * right.r + 0.7152 * right.g + 0.0722 * right.b).round();
      hash = (hash << 1) | (leftLum > rightLum ? 1 : 0);
    }
  }
  final dhashHex = hash.toRadixString(16).padLeft(16, '0');

  return ImageAnalysis(
    dominantColor: dominant,
    isDarkTheme: isDark,
    dhash: dhashHex,
  );
}

/// Computes Hamming distance between two 16-char hex dHash strings.
int hammingDistance(String a, String b) {
  if (a.length != 16 || b.length != 16) return 64;
  int dist = 0;
  for (int i = 0; i < 16; i++) {
    final av = int.parse(a[i], radix: 16);
    final bv = int.parse(b[i], radix: 16);
    dist += (av ^ bv).toRadixString(2).split('1').length - 1;
  }
  return dist;
}

/// Groups screenshots by dHash similarity (Hamming distance <= 6).
/// Returns a list of clusters, each containing asset IDs of near-duplicates.
List<List<String>> findDuplicateClusters(
  Map<String, String> assetIdToDhash, {
  int maxDistance = 6,
}) {
  final items = assetIdToDhash.entries.toList();
  final clusters = <List<String>>[];
  final visited = <String>{};

  for (int i = 0; i < items.length; i++) {
    final idA = items[i].key;
    final hashA = items[i].value;
    if (hashA.isEmpty || visited.contains(idA)) continue;

    final cluster = <String>[idA];
    visited.add(idA);

    for (int j = i + 1; j < items.length; j++) {
      final idB = items[j].key;
      final hashB = items[j].value;
      if (hashB.isEmpty || visited.contains(idB)) continue;

      if (hammingDistance(hashA, hashB) <= maxDistance) {
        cluster.add(idB);
        visited.add(idB);
      }
    }

    if (cluster.length > 1) {
      clusters.add(cluster);
    }
  }

  return clusters;
}
