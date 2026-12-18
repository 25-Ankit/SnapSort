// Two-stage indexing pipeline.
//
// Stage 1 (Fast Indexing): OCR + EntityExtractor (regex) + OTP expiry check,
// upserted into SQLite immediately so screenshots appear and become
// searchable at full v1.1 speed — never blocked by visual/QR work.
//
// Stage 2 (Background Visual Enrichment): ImageAnalyzer (dominant color,
// luminance, dHash) + QrDecoder (QR only) run asynchronously in low-priority
// batches after Stage 1 completes, updating existing SQLite rows without
// blocking Stage 1 progress or the UI.
//
// Diffs platform storage vs DB, processes queue newest-first, reports progress.
// Every new row is classified by the deterministic RuleEngine, and rows that
// still hold v2 migration defaults are backfilled on each indexing pass.

import 'package:flutter/foundation.dart';
import 'package:snap_index/core/constants.dart';
import 'package:snap_index/data/database_service.dart';
import 'package:snap_index/data/models/extracted_entity.dart';
import 'package:snap_index/data/models/screenshot_item.dart';
import 'package:snap_index/services/categorization/rule_engine.dart';
import 'package:snap_index/services/entities/entity_extractor.dart';
import 'package:snap_index/services/image_analysis/image_analyzer.dart';
import 'package:snap_index/services/ocr/ocr_engine.dart';
import 'package:snap_index/services/ocr/ocr_factory.dart';
import 'package:snap_index/services/ocr/url_extractor.dart';
import 'package:snap_index/services/qr/qr_decoder.dart';
import 'package:snap_index/services/storage/screenshot_storage.dart';
import 'package:snap_index/state/settings_provider.dart';

typedef IndexingProgressCallback = void Function(
  int processed,
  int total,
  bool isIndexing,
);

/// How many screenshots Stage 1 upserts per DB transaction.
const int _stage1BatchSize = 10;

/// How many screenshots Stage 2 enriches per `compute` batch.
const int _stage2BatchSize = 8;

/// Result of enriching one screenshot's bytes in Stage 2.
class _Enrichment {
  const _Enrichment({
    required this.dominantColor,
    required this.isDarkTheme,
    required this.dhash,
    required this.qrPayload,
  });
  final String dominantColor;
  final bool isDarkTheme;
  final String dhash;
  final String qrPayload;
}

/// Single `compute` entry point that enriches every image in [bytesList]
/// (image analysis + QR decode) inside one isolate — no nested isolates.
//
// Top-level (not an instance method) so `compute()` can send it to the isolate
// without capturing `this` (which holds non-sendable objects such as Futures).
/// Only plain sendable data (`List<Uint8List>`) crosses the isolate boundary.
Future<List<_Enrichment>> _enrichBatchInIsolate(
    List<Uint8List> bytesList) async {
  final results = <_Enrichment>[];
  for (final bytes in bytesList) {
    ImageAnalysis analysis;
    try {
      analysis = await ImageAnalyzer.analyzeBytes(bytes);
    } catch (_) {
      analysis = const ImageAnalysis(
        dominantColor: ColorBucket.neutral,
        isDarkTheme: false,
        dhash: '',
      );
    }

    String qrPayload = '';
    try {
      qrPayload = await QrPayloadDecoder.decodeBytes(bytes);
    } catch (_) {
      qrPayload = '';
    }

    results.add(_Enrichment(
      dominantColor: analysis.dominantColor.name,
      isDarkTheme: analysis.isDarkTheme,
      dhash: analysis.dhash,
      qrPayload: qrPayload,
    ));
  }
  return results;
}

class IndexingService {
  IndexingService(
    this._storage, {
    OcrEngine? ocr,
    SettingsProvider? settings,
  })  : _ocr = ocr ?? createOcrEngine(),
        _settings = settings;

  final ScreenshotStorage _storage;
  final DatabaseService _db = DatabaseService.instance;
  final OcrEngine _ocr;
  final SettingsProvider? _settings;

  IndexingProgressCallback? _progressCallback;

  void setProgressCallback(IndexingProgressCallback? callback) {
    _progressCallback = callback;
  }

  void _reportProgress(int processed, int total, bool isIndexing) {
    _progressCallback?.call(processed, total, isIndexing);
  }

  /// Main indexing entry point - call on app launch and pull-to-refresh.
  ///
  /// Stage 1 indexes OCR + entities + OTP immediately so screenshots appear
  /// and become searchable at full speed. Stage 2 then enriches visual fields
  /// (dominantColor, dHash, qrPayload) in the background without blocking
  /// Stage 1 or the UI.
  Future<void> runIndexing() async {
    _reportProgress(0, 0, true);

    try {
      // 1. Get all screenshots from platform storage.
      final deviceScreenshots = await _storage.listScreenshots();
      final deviceIds = deviceScreenshots.map((s) => s.id).toSet();
      final deviceById = <String, StorageScreenshot>{
        for (final screenshot in deviceScreenshots) screenshot.id: screenshot,
      };

      // 2. Get all asset IDs from local DB.
      final dbAssetIds = await _db.getAllAssetIds();

      // 3. Purge rows whose underlying screenshot no longer exists.
      final orphanedIds = dbAssetIds.difference(deviceIds);
      if (orphanedIds.isNotEmpty) {
        await _db.deleteScreenshots(orphanedIds.toList());
      }

      // 4. Backfill rows left at v2 migration defaults before queueing new
      //    screenshots. This classifies existing OCR text and dimensions
      //    without needing to run OCR again.
      await _backfillMetadata(deviceById);

      // 5. Find unindexed screenshots (on disk but not in DB).
      final unindexedIds = deviceIds.difference(dbAssetIds);
      if (unindexedIds.isEmpty) {
        _reportProgress(0, 0, false);
        return;
      }

      // 6. Newest first, preserving the storage adapter's ordering.
      final unindexed = deviceScreenshots
          .where((s) => unindexedIds.contains(s.id))
          .toList()
        ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

      final total = unindexed.length;

      // ===== STAGE 1: Fast indexing — OCR + entities + OTP, upsert
      // immediately so screenshots appear/searchable at full speed. =====
      int processed = 0;
      final newlyIndexed = <ScreenshotItem>[];
      _reportProgress(0, total, true);

      for (int i = 0; i < unindexed.length; i += _stage1BatchSize) {
        final batch = unindexed.skip(i).take(_stage1BatchSize).toList();
        final itemsToInsert = <ScreenshotItem>[];

        for (final screenshot in batch) {
          itemsToInsert.add(await _indexOneFast(screenshot));

          // Yield to the event loop between items so scrolling stays smooth.
          await Future.delayed(Duration.zero);
        }

        if (itemsToInsert.isNotEmpty) {
          await _db.upsertScreenshots(itemsToInsert);
          newlyIndexed.addAll(itemsToInsert);
        }

        processed += batch.length;
        _reportProgress(processed, total, true);

        // Yield to event loop to keep UI responsive.
        await Future.delayed(const Duration(milliseconds: 16));
      }

      // ===== STAGE 2: Background visual enrichment. =====
      // Runs after Stage 1 so it never blocks screenshots appearing/searchable.
      // Low priority, batched, throttled; updates existing rows in batches.
      await _runVisualEnrichment(newlyIndexed);

      _reportProgress(total, total, false);
    } catch (e) {
      _reportProgress(0, 0, false);
      rethrow;
    }
  }

  /// Re-runs the deterministic RuleEngine across every stored screenshot.
  ///
  /// This is the explicit "Re-index / Backfill Smart Folders" action. Unlike
  /// [_backfillMetadata] it does not restrict itself to v2 default rows, so it
  /// also repairs legacy rows whose source app was an Android 15 hex hash or
  /// another machine-generated identifier. OCR is not re-run; existing text,
  /// dimensions, and file paths are reused.
  ///
  /// Returns the number of rows that actually changed.
  Future<int> reindexSmartFolders() async {
    _reportProgress(0, 0, true);
    try {
      final rows = await _db.getAllScreenshots();
      if (rows.isEmpty) {
        _reportProgress(0, 0, false);
        return 0;
      }

      final updates = <ScreenshotItem>[];
      for (final item in rows) {
        final path = item.filePath.isNotEmpty ? item.filePath : item.assetId;
        final sourceApp = RuleEngine.sourceAppFromPath(path);
        final deviceType =
            RuleEngine.deviceTypeFromDimensions(item.width, item.height);
        final smartCategory =
            RuleEngine.smartCategoryFromText(item.extractedText);
        final urls = UrlExtractor.extract(item.extractedText);
        final hasLinks = urls.isNotEmpty;
        final entities = EntityExtractor.extract(item.extractedText);
        final qrPayload = item.qrPayload.isNotEmpty
            ? item.qrPayload
            : await _decodeQrFor(item);
        final analysis = item.dhash != null && item.dhash!.isNotEmpty && item.dominantColor != null
            ? null
            : await _analyzeImage(item);

        final unchanged = sourceApp == item.sourceApp &&
            deviceType == item.deviceType &&
            smartCategory == item.smartCategory &&
            hasLinks == item.hasLinks &&
            listEquals(urls, item.detectedUrls) &&
            _entitiesEqual(entities, item.entities) &&
            qrPayload == item.qrPayload &&
            (analysis == null ||
                (analysis.dominantColor.name == item.dominantColor &&
                    analysis.isDarkTheme == item.isDarkTheme &&
                    analysis.dhash == item.dhash));
        if (unchanged) continue;

        updates.add(
          item.copyWith(
            sourceApp: sourceApp,
            deviceType: deviceType,
            smartCategory: smartCategory,
            detectedUrls: urls,
            hasLinks: hasLinks,
            entities: entities,
            qrPayload: qrPayload,
            dominantColor: analysis?.dominantColor.name ?? item.dominantColor,
            isDarkTheme: analysis?.isDarkTheme ?? item.isDarkTheme,
            dhash: analysis?.dhash ?? item.dhash,
          ),
        );
      }

      if (updates.isNotEmpty) {
        await _db.upsertScreenshots(updates);
      }
      _reportProgress(rows.length, rows.length, false);
      return updates.length;
    } catch (_) {
      _reportProgress(0, 0, false);
      rethrow;
    }
  }

  /// Stage 2: enriches visual fields (dominantColor, isDarkTheme, dHash,
  /// qrPayload) for [items] in small background batches after Stage 1.
  ///
  /// Uses a single `compute()` call per batch (analysis + QR together), so we
  /// never spawn two isolates per screenshot. Upserts are batched and
  /// throttled so the DB and UI stay responsive.
  Future<void> _runVisualEnrichment(List<ScreenshotItem> items) async {
    if (items.isEmpty) return;

    for (int i = 0; i < items.length; i += _stage2BatchSize) {
      final batch = items.skip(i).take(_stage2BatchSize).toList();

      // Load bytes for the batch.
      final bytesList = <Uint8List>[];
      final valid = <ScreenshotItem>[];
      for (final item in batch) {
        try {
          final bytes = await _storage.loadFileBytes(item.assetId);
          if (bytes != null && bytes.isNotEmpty) {
            bytesList.add(bytes);
            valid.add(item);
          }
        } catch (_) {}
      }
      if (bytesList.isEmpty) continue;

      // One compute for the whole batch: image analysis + QR decode together.
      // `bytesList` is plain sendable data (List<Uint8List>); every Future is
      // awaited before compute() is called, so no _Future crosses the isolate.
      final results = await compute(_enrichBatchInIsolate, bytesList);

      // Merge + upsert in a single transaction.
      final updates = <ScreenshotItem>[];
      for (int j = 0; j < valid.length && j < results.length; j++) {
        final r = results[j];
        updates.add(valid[j].copyWith(
          dominantColor: r.dominantColor,
          isDarkTheme: r.isDarkTheme,
          dhash: r.dhash,
          qrPayload: r.qrPayload,
        ));
      }
      if (updates.isNotEmpty) {
        await _db.upsertScreenshots(updates);
      }

      // Throttle between batches so we don't hammer the DB / UI, and yield to
      // the event loop to keep Stage 1 / scrolling smooth.
      await Future.delayed(const Duration(milliseconds: 40));
      await Future.delayed(Duration.zero);
    }
  }

  /// Analyzes an image for dominant color, dark theme, and dHash.
  Future<ImageAnalysis?> _analyzeImage(ScreenshotItem item) async {
    try {
      final bytes = await _storage.loadFileBytes(item.assetId);
      if (bytes == null || bytes.isEmpty) return null;
      return await ImageAnalyzer.analyzeBytes(bytes);
    } catch (_) {
      return null;
    }
  }

  /// Re-classifies v2-migrated rows that still carry the default metadata
  /// (`Other` / `Mobile` / `General`). Existing OCR text is reused; dimensions
  /// and file paths are filled from the current storage listing when available.
  Future<void> _backfillMetadata(
    Map<String, StorageScreenshot> deviceById,
  ) async {
    final pending = await _db.getScreenshotsWithDefaultMetadata();
    if (pending.isEmpty) return;

    final updates = <ScreenshotItem>[];
    for (final item in pending) {
      final device = deviceById[item.assetId];

      var path =
          item.filePath.isNotEmpty ? item.filePath : (device?.filePath ?? '');
      if (path.isEmpty) {
        try {
          path = await _storage.getFilePath(item.assetId) ?? '';
        } catch (_) {
          path = '';
        }
      }

      final width = item.width > 0 ? item.width : (device?.width ?? 0);
      final height = item.height > 0 ? item.height : (device?.height ?? 0);

      final sourceApp = RuleEngine.sourceAppFromPath(
        path.isNotEmpty ? path : item.assetId,
      );
      final deviceType = RuleEngine.deviceTypeFromDimensions(width, height);
      final smartCategory =
          RuleEngine.smartCategoryFromText(item.extractedText);

      final unchanged = sourceApp == item.sourceApp &&
          deviceType == item.deviceType &&
          smartCategory == item.smartCategory &&
          width == item.width &&
          height == item.height &&
          path == item.filePath;
      if (unchanged) continue;

      updates.add(
        item.copyWith(
          filePath: path,
          width: width,
          height: height,
          sourceApp: sourceApp,
          deviceType: deviceType,
          smartCategory: smartCategory,
        ),
      );
    }

    if (updates.isNotEmpty) {
      await _db.upsertScreenshots(updates);
    }
  }

  /// Stage 1 fast indexing: OCR + EntityExtractor (regex) + OTP expiry check,
  /// upserted immediately. Visual enrichment (Stage 2) runs separately after.
  Future<ScreenshotItem> _indexOneFast(StorageScreenshot screenshot) async {
    var text = '';
    var urls = <String>[];
    var path = screenshot.filePath;

    try {
      if (path.isEmpty) {
        path = await _storage.getFilePath(screenshot.id) ?? '';
      }
      if (path.isNotEmpty) {
        text = await _ocr.extractTextFromPath(path);
        urls = UrlExtractor.extract(text);
      }
    } catch (_) {
      // Still mark the screenshot as indexed with empty text so a single
      // unreadable file cannot block the queue forever.
      text = '';
      urls = <String>[];
    }

    final entities = EntityExtractor.extract(text);

    // Check for OTP/verification code patterns and auto-flag if enabled.
    int? expiresAt;
    if (_settings?.autoFlagOtp == true) {
      final otpMatch = AppConstants.otpRegex.hasMatch(text);
      final digitCodeRegex = RegExp(r'\b\d{4,6}\b');
      final hasDigitCode = digitCodeRegex.hasMatch(text);
      final verificationKeywords = RegExp(r'\b(otp|verification|code|pin|auth|one[- ]?time)\b', caseSensitive: false);
      final hasVerificationContext = verificationKeywords.hasMatch(text);

      if (otpMatch || (hasDigitCode && hasVerificationContext)) {
        expiresAt = DateTime.now().add(const Duration(hours: 24)).millisecondsSinceEpoch;
      }
    }

    return ScreenshotItem.create(
      assetId: screenshot.id,
      filePath: screenshot.filePath,
      createdAt: screenshot.createdAt.millisecondsSinceEpoch,
      width: screenshot.width,
      height: screenshot.height,
      sourceApp: RuleEngine.sourceAppFromPath(
        path.isNotEmpty ? path : screenshot.id,
      ),
      deviceType: RuleEngine.deviceTypeFromDimensions(
        screenshot.width,
        screenshot.height,
      ),
      smartCategory: RuleEngine.smartCategoryFromText(text),
      extractedText: text,
      detectedUrls: urls,
      entities: entities,
      qrPayload: '',
      dominantColor: null,
      isDarkTheme: false,
      dhash: null,
      expiresAt: expiresAt,
    );
  }

  /// Decodes a QR/barcode from an existing indexed row during Settings
  /// backfill, returning '' when the image is no longer available.
  Future<String> _decodeQrFor(ScreenshotItem item) async {
    try {
      final bytes = await _storage.loadFileBytes(item.assetId);
      if (bytes == null || bytes.isEmpty) return '';
      return await QrPayloadDecoder.decodeBytes(bytes);
    } catch (_) {
      return '';
    }
  }

  static bool _entitiesEqual(
    List<ExtractedEntity> a,
    List<ExtractedEntity> b,
  ) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// Dispose resources.
  Future<void> dispose() async {
    await _ocr.dispose();
  }
}
