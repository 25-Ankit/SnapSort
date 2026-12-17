// Phase 3 & 4 Filters & Hygiene tests:
// quick-filter + color/theme SQL combinations, saved_searches CRUD,
// 8x8 color bucket & luminance classification, 64-bit dHash + hammingDistance
// clustering, and OTP/expiry detection & cleanup.

import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqlite3/open.dart';
import 'package:snap_index/core/constants.dart';
import 'package:snap_index/data/database_service.dart';
import 'package:snap_index/data/models/screenshot_item.dart';
import 'package:snap_index/services/image_analysis/image_analyzer.dart';
import 'package:snap_index/services/indexing_service.dart';
import 'package:snap_index/services/ocr/ocr_engine.dart';
import 'package:snap_index/services/storage/screenshot_storage.dart';
import 'package:snap_index/state/settings_provider.dart';

void _ffiInit() {
  if (Platform.isLinux) {
    open.overrideFor(OperatingSystem.linux, () {
      return DynamicLibrary.open('libsqlite3.so.0');
    });
  }
}

class _FakeStorage implements ScreenshotStorage {
  _FakeStorage(this.screenshots);

  final List<StorageScreenshot> screenshots;

  @override
  Stream<void> get changes => const Stream<void>.empty();

  @override
  Future<StoragePermissionStatus> checkPermission() async =>
      StoragePermissionStatus.granted;

  @override
  Future<StoragePermissionStatus> requestPermission() async =>
      StoragePermissionStatus.granted;

  @override
  Future<bool> openSettings() async => false;

  @override
  Future<List<StorageScreenshot>> listScreenshots() async => screenshots;

  @override
  Future<Uint8List?> loadThumbnail(String id, {int size = 300}) async => null;

  @override
  Future<Uint8List?> loadFileBytes(String id) async => null;

  @override
  Future<String?> getFilePath(String id) async {
    for (final screenshot in screenshots) {
      if (screenshot.id == id) {
        return screenshot.filePath.isEmpty ? null : screenshot.filePath;
      }
    }
    return null;
  }

  @override
  Future<StorageScreenshot?> importImage(
    Uint8List bytes, {
    required String fileName,
    String? title,
  }) async =>
      null;

  @override
  Future<bool> delete(String id) async => true;

  @override
  Future<void> dispose() async {}
}

class _FakeOcr implements OcrEngine {
  _FakeOcr(this.text);

  final String text;

  @override
  bool get isSupported => true;

  @override
  Future<String> extractTextFromPath(String filePath) async => text;

  @override
  Future<void> dispose() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    databaseFactory = createDatabaseFactoryFfi(ffiInit: _ffiInit);
  });

  late Database db;
  final service = DatabaseService.instance;

  setUp(() async {
    db = await databaseFactory.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: AppConstants.dbVersion,
        onCreate: (db, version) => DatabaseService.createSchema(db),
      ),
    );
    service.useDatabase(db);
  });

  tearDown(() async {
    await db.close();
  });

  group('saved_searches CRUD', () {
    test('insertSavedSearch stores query and filters', () async {
      final id = await service.insertSavedSearch(
        name: 'Test Search',
        query: 'upi payment',
        filters: {'hasLink': true, 'thisWeek': true},
        sortOrder: 'date_desc',
        gridColumns: 3,
      );
      expect(id, greaterThan(0));

      final searches = await service.getSavedSearches();
      expect(searches, hasLength(1));
      expect(searches.first.name, 'Test Search');
      expect(searches.first.query, 'upi payment');
      expect(searches.first.filters['hasLink'], true);
      expect(searches.first.filters['thisWeek'], true);
    });

    test('getSavedSearches evaluates live match counts', () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      await service.upsertScreenshots([
        ScreenshotItem(
          assetId: 's1',
          createdAt: now,
          extractedText: 'upi payment',
          hasLinks: true,
          detectedUrls: ['https://example.com'],
          indexedAt: now,
        ),
        ScreenshotItem(
          assetId: 's2',
          createdAt: now - 1000,
          extractedText: 'other text',
          detectedUrls: const [],
          hasLinks: false,
          indexedAt: now,
        ),
      ]);

      await service.insertSavedSearch(
        name: 'Has Links',
        query: '',
        filters: {'hasLink': true},
        sortOrder: 'date_desc',
        gridColumns: 3,
      );

      final searches = await service.getSavedSearches();
      expect(searches.first.matchCount, 1);
    });

    test('renameSavedSearch updates name', () async {
      final id = await service.insertSavedSearch(
        name: 'Old Name',
        query: '',
        filters: {},
        sortOrder: 'date_desc',
        gridColumns: 3,
      );
      await service.renameSavedSearch(id, 'New Name');

      final searches = await service.getSavedSearches();
      expect(searches.first.name, 'New Name');
    });

    test('deleteSavedSearch removes the search', () async {
      final id = await service.insertSavedSearch(
        name: 'To Delete',
        query: '',
        filters: {},
        sortOrder: 'date_desc',
        gridColumns: 3,
      );
      await service.deleteSavedSearch(id);

      final searches = await service.getSavedSearches();
      expect(searches, isEmpty);
    });
  });

  group('quick-filter + color/theme SQL combinations', () {
    Future<void> seed() async {
      final now = DateTime.now().millisecondsSinceEpoch;
      await service.upsertScreenshots([
        // Has link, has note, has QR, this week, tagged, red, dark
        ScreenshotItem(
          assetId: 'f1',
          createdAt: now,
          extractedText: 'link note qr',
          note: 'important',
          hasLinks: true,
          detectedUrls: ['https://example.com'],
          qrPayload: 'upi://pay',
          tags: ['tag1'],
          dominantColor: 'Red',
          isDarkTheme: true,
          indexedAt: now,
        ),
        // No link, no note, no QR, old, untagged, blue, light
        ScreenshotItem(
          assetId: 'f2',
          createdAt: now - const Duration(days: 30).inMilliseconds,
          extractedText: 'old screenshot',
          hasLinks: false,
          detectedUrls: const [],
          qrPayload: '',
          tags: const [],
          dominantColor: 'Blue',
          isDarkTheme: false,
          indexedAt: now,
        ),
        // Has link, this week, untagged, green, dark
        ScreenshotItem(
          assetId: 'f3',
          createdAt: now - const Duration(days: 3).inMilliseconds,
          extractedText: 'recent link',
          hasLinks: true,
          detectedUrls: ['https://recent.com'],
          qrPayload: '',
          tags: const [],
          dominantColor: 'Green',
          isDarkTheme: true,
          indexedAt: now,
        ),
      ]);
    }

    test('hasLink filter returns only items with links', () async {
      await seed();
      final results = await service.searchScreenshotsWithFilters(
        query: '',
        hasLink: true,
        hasNote: false,
        hasQr: false,
        thisWeek: false,
        untagged: false,
      );
      expect(results.map((e) => e.assetId).toSet(), {'f1', 'f3'});
    });

    test('hasNote filter returns only items with notes', () async {
      await seed();
      final results = await service.searchScreenshotsWithFilters(
        query: '',
        hasLink: false,
        hasNote: true,
        hasQr: false,
        thisWeek: false,
        untagged: false,
      );
      expect(results.map((e) => e.assetId).toSet(), {'f1'});
    });

    test('hasQr filter returns only items with QR payload', () async {
      await seed();
      final results = await service.searchScreenshotsWithFilters(
        query: '',
        hasLink: false,
        hasNote: false,
        hasQr: true,
        thisWeek: false,
        untagged: false,
      );
      expect(results.map((e) => e.assetId).toSet(), {'f1'});
    });

    test('thisWeek filter returns only recent items', () async {
      await seed();
      final results = await service.searchScreenshotsWithFilters(
        query: '',
        hasLink: false,
        hasNote: false,
        hasQr: false,
        thisWeek: true,
        untagged: false,
      );
      expect(results.map((e) => e.assetId).toSet(), {'f1', 'f3'});
    });

    test('untagged filter returns only items without tags', () async {
      await seed();
      final results = await service.searchScreenshotsWithFilters(
        query: '',
        hasLink: false,
        hasNote: false,
        hasQr: false,
        thisWeek: false,
        untagged: true,
      );
      expect(results.map((e) => e.assetId).toSet(), {'f2', 'f3'});
    });

    test('dominantColor filter returns only matching color', () async {
      await seed();
      final results = await service.searchScreenshotsWithFilters(
        query: '',
        hasLink: false,
        hasNote: false,
        hasQr: false,
        thisWeek: false,
        untagged: false,
        dominantColor: 'Red',
      );
      expect(results.map((e) => e.assetId).toSet(), {'f1'});
    });

    test('isDarkTheme filter returns only matching theme', () async {
      await seed();
      final darkResults = await service.searchScreenshotsWithFilters(
        query: '',
        hasLink: false,
        hasNote: false,
        hasQr: false,
        thisWeek: false,
        untagged: false,
        isDarkTheme: true,
      );
      expect(darkResults.map((e) => e.assetId).toSet(), {'f1', 'f3'});

      final lightResults = await service.searchScreenshotsWithFilters(
        query: '',
        hasLink: false,
        hasNote: false,
        hasQr: false,
        thisWeek: false,
        untagged: false,
        isDarkTheme: false,
      );
      expect(lightResults.map((e) => e.assetId).toSet(), {'f2'});
    });

    test('combines multiple filters with AND logic', () async {
      await seed();
      final results = await service.searchScreenshotsWithFilters(
        query: '',
        hasLink: true,
        thisWeek: true,
        isDarkTheme: true,
      );
      // f1: hasLink=true, thisWeek=true, isDarkTheme=true -> matches
      // f3: hasLink=true, thisWeek=true, isDarkTheme=true -> matches
      expect(results.map((e) => e.assetId).toSet(), {'f1', 'f3'});
    });

    test('combines FTS query with filters', () async {
      await seed();
      final results = await service.searchScreenshotsWithFilters(
        query: 'link',
        hasLink: true,
        isDarkTheme: true,
      );
      // Both f1 and f3 have 'link' in text and match filters
      expect(results.map((e) => e.assetId).toSet(), {'f1', 'f3'});
    });
  });

  group('8x8 color bucket & luminance classification', () {
    test('ColorBucket.fromRgb assigns correct buckets', () {
      // Pure red
      expect(ColorBucket.fromRgb(255, 0, 0), ColorBucket.red);
      // Pure green
      expect(ColorBucket.fromRgb(0, 255, 0), ColorBucket.green);
      // Pure blue
      expect(ColorBucket.fromRgb(0, 0, 255), ColorBucket.blue);
      // Yellow (red + green)
      expect(ColorBucket.fromRgb(255, 255, 0), ColorBucket.yellow);
      // Orange (red > green > blue)
      expect(ColorBucket.fromRgb(255, 165, 0), ColorBucket.orange);
      // Purple (red + blue)
      expect(ColorBucket.fromRgb(128, 0, 128), ColorBucket.purple);
      // Gray (neutral)
      expect(ColorBucket.fromRgb(128, 128, 128), ColorBucket.neutral);
    });

    test('ImageAnalyzer computes isDarkTheme from luminance', () async {
      // Create a dark image (low luminance)
      final darkBytes = _createTestImage(30, 30, 30); // Dark gray
      const analyzer = ImageAnalyzer();
      final darkAnalysis = await analyzer.analyze(darkBytes);
      expect(darkAnalysis.isDarkTheme, true);

      // Create a light image (high luminance)
      final lightBytes = _createTestImage(200, 200, 200); // Light gray
      final lightAnalysis = await analyzer.analyze(lightBytes);
      expect(lightAnalysis.isDarkTheme, false);
    });

    test('ImageAnalyzer computes dominantColor from average RGB', () async {
      // Red-dominant image
      final redBytes = _createTestImage(200, 50, 50);
      const analyzer = ImageAnalyzer();
      final analysis = await analyzer.analyze(redBytes);
      expect(analysis.dominantColor, ColorBucket.red);
    });
  });

  group('64-bit dHash + hammingDistance clustering', () {
    test('hammingDistance returns 0 for identical hashes', () {
      const hash = 'ffffffffffffffff';
      expect(hammingDistance(hash, hash), 0);
    });

    test('hammingDistance returns 64 for opposite hashes', () {
      const hash1 = '0000000000000000';
      const hash2 = 'ffffffffffffffff';
      expect(hammingDistance(hash1, hash2), 64);
    });

    test('hammingDistance computes correct distance for known values', () {
      // Single bit difference
      const hash1 = '0000000000000000';
      const hash2 = '0000000000000001';
      expect(hammingDistance(hash1, hash2), 1);

      // Four bit difference
      const hash3 = '000000000000000f';
      expect(hammingDistance(hash1, hash3), 4);
    });

    test('findDuplicateClusters groups similar images', () {
      final assetIdToDhash = <String, String>{
        'img1': '0000000000000000',
        'img2': '0000000000000001', // distance 1
        'img3': '0000000000000003', // distance 2 from img1, 1 from img2
        'img4': 'ffffffffffffffff', // distance 64 from others
      };

      final clusters = findDuplicateClusters(assetIdToDhash, maxDistance: 6);
      expect(clusters.length, 1);
      expect(clusters.first.length, 3);
      expect(clusters.first.toSet(), {'img1', 'img2', 'img3'});
    });

    test('findDuplicateClusters respects maxDistance threshold', () {
      final assetIdToDhash = <String, String>{
        'img1': '0000000000000000',
        'img2': '00000000000000ff', // distance 8 from img1
        'img3': '000000000000ffff', // distance 16 from img1, distance 8 from img2
      };

      final clusters = findDuplicateClusters(assetIdToDhash, maxDistance: 6);
      expect(clusters, isEmpty); // No clusters within distance 6

      final clusters2 = findDuplicateClusters(assetIdToDhash, maxDistance: 16);
      expect(clusters2.length, 1);
      expect(clusters2.first.length, 3);
    });

    test('findDuplicateClusters ignores empty hashes', () {
      final assetIdToDhash = <String, String>{
        'img1': '0000000000000000',
        'img2': '',
        'img3': '0000000000000001',
      };

      final clusters = findDuplicateClusters(assetIdToDhash, maxDistance: 6);
      expect(clusters.length, 1);
      expect(clusters.first.toSet(), {'img1', 'img3'});
    });
  });

  group('OTP/expiry detection & cleanup', () {
    test('IndexingService auto-flags OTP screenshots when setting enabled', () async {
      const path = '/sdcard/Screenshots/Screenshot_20260101-120000_Chrome.png';

      final storage = _FakeStorage([
        StorageScreenshot(
          id: path,
          filePath: path,
          createdAt: DateTime(2026, 1, 1, 12),
          width: 1080,
          height: 2400,
        ),
      ]);

      final settings = SettingsProvider();
      await settings.load();
      await settings.setAutoFlagOtp(true);

      final indexing = IndexingService(
        storage,
        ocr: _FakeOcr('Your OTP is 482913. Do not share.'),
        settings: settings,
      );

      final beforeMs = DateTime.now().millisecondsSinceEpoch;
      await indexing.runIndexing();
      final afterMs = DateTime.now().millisecondsSinceEpoch;

      final rows = await service.getAllScreenshots();
      expect(rows, hasLength(1));
      final item = rows.first;
      expect(item.expiresAt, isNotNull);
      // expiresAt should be ~24h from when indexing ran; allow a small buffer around
      // the before/after window so the test isn't flaky on slow CI runners.
      const dayMs = 24 * 60 * 60 * 1000;
      const bufferMs = 5000;
      expect(item.expiresAt!, greaterThanOrEqualTo(beforeMs + dayMs - bufferMs));
      expect(item.expiresAt!, lessThanOrEqualTo(afterMs + dayMs + bufferMs));
    });

    test('IndexingService does NOT auto-flag when setting disabled', () async {
      const path = '/sdcard/Screenshots/Screenshot_20260101-120000_Chrome.png';

      final storage = _FakeStorage([
        StorageScreenshot(
          id: path,
          filePath: path,
          createdAt: DateTime(2026, 1, 1, 12),
          width: 1080,
          height: 2400,
        ),
      ]);

      final settings = SettingsProvider();
      await settings.load();
      await settings.setAutoFlagOtp(false); // Disabled

      final indexing = IndexingService(
        storage,
        ocr: _FakeOcr('Your OTP is 482913'),
        settings: settings,
      );

      await indexing.runIndexing();

      final rows = await service.getAllScreenshots();
      expect(rows, hasLength(1));
      expect(rows.first.expiresAt, isNull);
    });

    test('IndexingService detects 4-6 digit codes with verification context', () async {
      const path = '/sdcard/Screenshots/Screenshot_20260101-120000_Chrome.png';

      final storage = _FakeStorage([
        StorageScreenshot(
          id: path,
          filePath: path,
          createdAt: DateTime(2026, 1, 1, 12),
          width: 1080,
          height: 2400,
        ),
      ]);

      final settings = SettingsProvider();
      await settings.load();
      await settings.setAutoFlagOtp(true);

      final indexing = IndexingService(
        storage,
        ocr: _FakeOcr('Verification code: 123456'),
        settings: settings,
      );

      await indexing.runIndexing();

      final rows = await service.getAllScreenshots();
      expect(rows.first.expiresAt, isNotNull);
    });

    test('IndexingService does NOT flag standalone 4-6 digit numbers', () async {
      const path = '/sdcard/Screenshots/Screenshot_20260101-120000_Chrome.png';

      final storage = _FakeStorage([
        StorageScreenshot(
          id: path,
          filePath: path,
          createdAt: DateTime(2026, 1, 1, 12),
          width: 1080,
          height: 2400,
        ),
      ]);

      final settings = SettingsProvider();
      await settings.load();
      await settings.setAutoFlagOtp(true);

      final indexing = IndexingService(
        storage,
        ocr: _FakeOcr('The number is 123456'), // No verification context
        settings: settings,
      );

      await indexing.runIndexing();

      final rows = await service.getAllScreenshots();
      expect(rows.first.expiresAt, isNull);
    });

    test('getExpiredScreenshots returns items with expires_at < now', () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      final past = now - 1000;
      final future = now + 1000;

      await service.upsertScreenshots([
        ScreenshotItem(
          assetId: 'expired-1',
          createdAt: now,
          extractedText: 'expired',
          detectedUrls: const [],
          hasLinks: false,
          expiresAt: past,
          indexedAt: now,
        ),
        ScreenshotItem(
          assetId: 'active-1',
          createdAt: now,
          extractedText: 'active',
          detectedUrls: const [],
          hasLinks: false,
          expiresAt: future,
          indexedAt: now,
        ),
        ScreenshotItem(
          assetId: 'no-expiry',
          createdAt: now,
          extractedText: 'no expiry',
          detectedUrls: const [],
          hasLinks: false,
          expiresAt: null,
          indexedAt: now,
        ),
      ]);

      final expired = await service.getExpiredScreenshots();
      expect(expired.length, 1);
      expect(expired.first.assetId, 'expired-1');
    });

    test('deleteExpiredScreenshots removes expired items', () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      final past = now - 1000;

      await service.upsertScreenshots([
        ScreenshotItem(
          assetId: 'expired-del-1',
          createdAt: now,
          extractedText: 'expired',
          detectedUrls: const [],
          hasLinks: false,
          expiresAt: past,
          indexedAt: now,
        ),
        ScreenshotItem(
          assetId: 'active-del-1',
          createdAt: now,
          extractedText: 'active',
          detectedUrls: const [],
          hasLinks: false,
          expiresAt: now + 1000,
          indexedAt: now,
        ),
      ]);

      final deleted = await service.deleteExpiredScreenshots();
      expect(deleted, 1);

      final remaining = await service.getAllScreenshots();
      expect(remaining.length, 1);
      expect(remaining.first.assetId, 'active-del-1');
    });

    test('updateExpiry sets and clears expiry correctly', () async {
      final now = DateTime.now().millisecondsSinceEpoch;

      await service.upsertScreenshot(
        ScreenshotItem(
          assetId: 'expiry-test',
          createdAt: now,
          extractedText: 'test',
          detectedUrls: const [],
          hasLinks: false,
          expiresAt: null,
          indexedAt: now,
        ),
      );

      // Set expiry
      await service.updateExpiry('expiry-test', now + 86400000);
      var item = (await service.getAllScreenshots()).firstWhere((i) => i.assetId == 'expiry-test');
      expect(item.expiresAt, isNotNull);

      // Clear expiry
      await service.updateExpiry('expiry-test', null);
      item = (await service.getAllScreenshots()).firstWhere((i) => i.assetId == 'expiry-test');
      expect(item.expiresAt, isNull);
    });
  });
}

Uint8List _createTestImage(int r, int g, int b) {
  // Create a valid PNG using the image package
  final image = img.Image(width: 8, height: 8);
  for (int y = 0; y < 8; y++) {
    for (int x = 0; x < 8; x++) {
      image.setPixel(x, y, img.ColorRgb8(r, g, b));
    }
  }
  return Uint8List.fromList(img.encodePng(image));
}
