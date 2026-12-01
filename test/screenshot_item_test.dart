// Unit tests for the ScreenshotItem model mapping.

import 'package:flutter_test/flutter_test.dart';
import 'package:snap_index/data/models/screenshot_item.dart';

void main() {
  group('ScreenshotItem mapping', () {
    test('toMap/fromMap round-trips all fields', () {
      const item = ScreenshotItem(
        assetId: 'asset-1',
        createdAt: 1700000000000,
        extractedText: 'Pay ₹499 to merchant',
        detectedUrls: ['https://pay.example/abc', 'https://x.example'],
        hasLinks: true,
        indexedAt: 1700000001000,
      );

      final map = item.toMap();
      final restored = ScreenshotItem.fromMap(map);

      expect(restored.assetId, item.assetId);
      expect(restored.createdAt, item.createdAt);
      expect(restored.extractedText, item.extractedText);
      expect(restored.detectedUrls, item.detectedUrls);
      expect(restored.hasLinks, isTrue);
      expect(restored.indexedAt, item.indexedAt);
    });

    test('empty URL list round-trips', () {
      const item = ScreenshotItem(
        assetId: 'asset-2',
        createdAt: 1,
        extractedText: '',
        detectedUrls: [],
        hasLinks: false,
        indexedAt: 2,
      );

      final restored = ScreenshotItem.fromMap(item.toMap());
      expect(restored.detectedUrls, isEmpty);
      expect(restored.hasLinks, isFalse);
    });

    test('v3 metadata and FTS fields round-trip', () {
      const item = ScreenshotItem(
        assetId: 'asset-v3',
        filePath: 'C:\\Pictures\\Screenshots\\shot.png',
        createdAt: 1700000000000,
        width: 1080,
        height: 2400,
        sourceApp: 'Chrome',
        deviceType: 'Mobile',
        smartCategory: 'Receipts',
        extractedText: 'Total ₹499',
        detectedUrls: [],
        hasLinks: false,
        tags: ['tax', 'work'],
        note: 'Quarterly expense',
        indexedAt: 1700000001000,
      );

      final restored = ScreenshotItem.fromMap(item.toMap());
      expect(restored.filePath, item.filePath);
      expect(restored.width, item.width);
      expect(restored.height, item.height);
      expect(restored.sourceApp, item.sourceApp);
      expect(restored.deviceType, item.deviceType);
      expect(restored.smartCategory, item.smartCategory);
      expect(restored.tags, item.tags);
      expect(restored.note, item.note);

      final fts = item.toFtsMap();
      expect(fts['asset_id'], item.assetId);
      expect(fts['extracted_text'], item.extractedText);
      expect(fts['tags'], contains('tax'));
      expect(fts['note'], item.note);
    });

    test('legacy rows without v3 columns use safe defaults', () {
      final restored = ScreenshotItem.fromMap({
        'asset_id': 'legacy',
        'created_at': 1,
        'extracted_text': '',
        'detected_urls': '[]',
        'has_links': 0,
        'indexed_at': 2,
      });
      expect(restored.filePath, '');
      expect(restored.width, 0);
      expect(restored.height, 0);
      expect(restored.sourceApp, 'Other');
      expect(restored.deviceType, 'Mobile');
      expect(restored.smartCategory, 'General');
      expect(restored.tags, isEmpty);
      expect(restored.note, '');
    });

    test('corrupt detected_urls falls back to empty list', () {
      final restored = ScreenshotItem.fromMap({
        'asset_id': 'asset-3',
        'created_at': 1,
        'extracted_text': '',
        'detected_urls': 'not-json',
        'has_links': 0,
        'indexed_at': 2,
      });
      expect(restored.detectedUrls, isEmpty);
    });

    test('equality is based on assetId', () {
      const a = ScreenshotItem(
        assetId: 'same',
        createdAt: 1,
        extractedText: 'a',
        detectedUrls: [],
        hasLinks: false,
        indexedAt: 1,
      );
      const b = ScreenshotItem(
        assetId: 'same',
        createdAt: 2,
        extractedText: 'b',
        detectedUrls: [],
        hasLinks: false,
        indexedAt: 2,
      );
      expect(a, equals(b));
    });
  });
}