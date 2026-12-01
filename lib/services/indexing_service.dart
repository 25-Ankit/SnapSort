// Diffs platform storage vs DB, processes queue newest-first, reports progress.

import 'package:snap_index/data/database_service.dart';
import 'package:snap_index/data/models/screenshot_item.dart';
import 'package:snap_index/services/ocr_service.dart';
import 'package:snap_index/services/storage/screenshot_storage.dart';

typedef IndexingProgressCallback = void Function(
  int processed,
  int total,
  bool isIndexing,
);

class IndexingService {
  IndexingService(this._storage);

  final ScreenshotStorage _storage;
  final DatabaseService _db = DatabaseService.instance;
  final OcrService _ocr = OcrService();

  IndexingProgressCallback? _progressCallback;

  void setProgressCallback(IndexingProgressCallback? callback) {
    _progressCallback = callback;
  }

  void _reportProgress(int processed, int total, bool isIndexing) {
    _progressCallback?.call(processed, total, isIndexing);
  }

  /// Main indexing entry point - call on app launch and pull-to-refresh.
  Future<void> runIndexing() async {
    _reportProgress(0, 0, true);

    try {
      // 1. Get all screenshots from platform storage.
      final deviceScreenshots = await _storage.listScreenshots();
      final deviceIds = deviceScreenshots.map((s) => s.id).toSet();

      // 2. Get all asset IDs from local DB.
      final dbAssetIds = await _db.getAllAssetIds();

      // 3. Purge rows whose underlying screenshot no longer exists.
      final orphanedIds = dbAssetIds.difference(deviceIds);
      if (orphanedIds.isNotEmpty) {
        await _db.deleteScreenshots(orphanedIds.toList());
      }

      // 4. Find unindexed screenshots (on disk but not in DB).
      final unindexedIds = deviceIds.difference(dbAssetIds);
      if (unindexedIds.isEmpty) {
        _reportProgress(0, 0, false);
        return;
      }

      // 5. Newest first, preserving the storage adapter's ordering.
      final unindexed = deviceScreenshots
          .where((s) => unindexedIds.contains(s.id))
          .toList()
        ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

      final total = unindexed.length;
      int processed = 0;

      _reportProgress(processed, total, true);

      // 6. Process in batches, newest first.
      for (int i = 0; i < unindexed.length; i += 10) {
        final batch = unindexed.skip(i).take(10).toList();
        final itemsToInsert = <ScreenshotItem>[];

        for (final screenshot in batch) {
          itemsToInsert.add(await _indexOne(screenshot));

          // Yield to the event loop between items so scrolling stays smooth.
          await Future.delayed(Duration.zero);
        }

        if (itemsToInsert.isNotEmpty) {
          await _db.upsertScreenshots(itemsToInsert);
        }

        processed += batch.length;
        _reportProgress(processed, total, true);

        // Yield to event loop to keep UI responsive.
        await Future.delayed(const Duration(milliseconds: 16));
      }

      _reportProgress(total, total, false);
    } catch (e) {
      _reportProgress(0, 0, false);
      rethrow;
    }
  }

  /// Extracts OCR text (when supported) and builds a v3 database row.
  Future<ScreenshotItem> _indexOne(StorageScreenshot screenshot) async {
    var text = '';
    var urls = <String>[];

    try {
      final path = screenshot.filePath.isNotEmpty
          ? screenshot.filePath
          : await _storage.getFilePath(screenshot.id);
      if (path != null && path.isNotEmpty) {
        text = await _ocr.extractTextFromPath(path);
        urls = _ocr.extractUrls(text);
      }
    } catch (_) {
      // Still mark the screenshot as indexed with empty text so a single
      // unreadable file cannot block the queue forever.
      text = '';
      urls = <String>[];
    }

    return ScreenshotItem.create(
      assetId: screenshot.id,
      filePath: screenshot.filePath,
      createdAt: screenshot.createdAt.millisecondsSinceEpoch,
      width: screenshot.width,
      height: screenshot.height,
      extractedText: text,
      detectedUrls: urls,
    );
  }

  /// Dispose resources.
  Future<void> dispose() async {
    await _ocr.close();
  }
}
