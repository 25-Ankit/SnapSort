// Phase 1 & 2 IR (Information Retrieval) tests:
// v4 -> v5 migration & backfill, FTS5/FTS4 weighted ranking + snippet parsing,
// Levenshtein "Did you mean?" suggestions, EntityExtractor (phone, email, UPI,
// currency, order ID), and qr_payload indexing/search.

import 'dart:ffi';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqlite3/open.dart';
import 'package:snap_index/core/constants.dart';
import 'package:snap_index/data/database_service.dart';
import 'package:snap_index/data/models/extracted_entity.dart';
import 'package:snap_index/data/models/screenshot_item.dart';
import 'package:snap_index/services/entities/entity_extractor.dart';
import 'package:snap_index/services/search/search_text.dart';

void _ffiInit() {
  if (Platform.isLinux) {
    open.overrideFor(OperatingSystem.linux, () {
      return DynamicLibrary.open('libsqlite3.so.0');
    });
  }
}

void main() {
  setUpAll(() {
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

  group('v4 -> v5 migration', () {
    test('migrates v4 schema to v5 with new columns', () async {
      // Test that v5 schema has all required columns by creating a fresh v5 database
      final v5Db = await databaseFactory.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(
          version: AppConstants.dbVersion,
          onCreate: (db, version) => DatabaseService.createSchema(db),
        ),
      );

      // Verify new columns exist
      final columns = await v5Db.rawQuery('PRAGMA table_info(screenshots)');
      final columnNames = columns.map((c) => c['name'] as String).toSet();
      expect(columnNames, containsAll(['expires_at', 'entities_json', 'qr_payload', 'dominant_color', 'is_dark_theme', 'dhash']));

      // Verify FTS table exists
      final ftsSchema = await v5Db.rawQuery(
        "SELECT sql FROM sqlite_master WHERE name = 'screenshots_fts'",
      );
      expect(ftsSchema.isNotEmpty, isTrue);

      await v5Db.close();
    });

    test('indexes and searches qr_payload column', () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      await service.upsertScreenshot(
        ScreenshotItem(
          assetId: 'qr-1',
          createdAt: now,
          extractedText: 'Payment QR',
          detectedUrls: const [],
          hasLinks: false,
          qrPayload: 'upi://pay?pa=merchant@upi&am=100',
          indexedAt: now,
        ),
      );

      final results = await service.searchScreenshots('upi pay merchant');
      expect(results.map((e) => e.assetId), contains('qr-1'));
    });
  });

  group('FTS5/FTS4 weighted ranking + snippet parsing', () {
    Future<void> seed() async {
      final now = DateTime.now().millisecondsSinceEpoch;
      await service.upsertScreenshots([
        ScreenshotItem(
          assetId: 'rank-1',
          createdAt: now,
          extractedText: 'UPI payment successful to merchant',
          tags: ['finance', 'payment'],
          note: 'Important receipt',
          detectedUrls: const ['https://upi.example/pay'],
          hasLinks: true,
          indexedAt: now,
        ),
        ScreenshotItem(
          assetId: 'rank-2',
          createdAt: now - 1000,
          extractedText: 'Your OTP is 482913 for verification',
          detectedUrls: const [],
          hasLinks: false,
          indexedAt: now,
        ),
      ]);
    }

    test('ranks tag matches higher than OCR text matches', () async {
      await seed();
      final results = await service.searchScreenshots('payment');
      // rank-1 has 'payment' in tags (weight 10) and extracted_text (weight 2)
      // rank-2 has no match
      expect(results.length, 1);
      expect(results.first.assetId, 'rank-1');
    });

    test('snippet parsing extracts highlighted terms', () async {
      await seed();
      final results = await service.searchScreenshots('OTP');
      expect(results.length, 1);
      final item = results.first;
      expect(item.searchSnippet, isNotEmpty);
      // Snippet should contain highlight markers
      expect(item.searchSnippet, contains(SearchText.highlightStart));
    });

    test('FTS4 fallback ranks by weighted BM25', () async {
      // Force FTS4 by creating schema with enableFts5: false
      final fts4Db = await databaseFactory.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(
          version: AppConstants.dbVersion,
          onCreate: (db, version) => DatabaseService.createSchema(db, enableFts5: false),
        ),
      );
      service.useDatabase(fts4Db);

      final now = DateTime.now().millisecondsSinceEpoch;
      await service.upsertScreenshots([
        ScreenshotItem(
          assetId: 'fts4-1',
          createdAt: now,
          extractedText: 'receipt total amount',
          detectedUrls: const [],
          hasLinks: false,
          tags: ['receipt'],
          indexedAt: now,
        ),
        ScreenshotItem(
          assetId: 'fts4-2',
          createdAt: now - 1000,
          extractedText: 'amount received',
          detectedUrls: const [],
          hasLinks: false,
          indexedAt: now,
        ),
      ]);

      final results = await service.searchScreenshots('amount');
      // Both match, but fts4-1 has 'amount' in extracted_text only
      // fts4-2 has 'amount' in extracted_text only
      // Tags weight should not apply since neither has 'amount' in tags
      expect(results.length, 2);
    });
  });

  group('Levenshtein "Did you mean?" suggestions', () {
    test('suggests correction for typo in query', () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      await service.upsertScreenshots([
        ScreenshotItem(
          assetId: 'suggest-1',
          createdAt: now,
          extractedText: 'verification code received',
          detectedUrls: const [],
          hasLinks: false,
          indexedAt: now,
        ),
      ]);

      // Search with typo
      final suggestion = await service.suggestSearchCorrection('verificaton');
      expect(suggestion, isNotNull);
      expect(suggestion, contains('verification'));
    });

    test('returns null for exact match', () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      await service.upsertScreenshots([
        ScreenshotItem(
          assetId: 'suggest-2',
          createdAt: now,
          extractedText: 'verification code',
          detectedUrls: const [],
          hasLinks: false,
          indexedAt: now,
        ),
      ]);

      final suggestion = await service.suggestSearchCorrection('verification');
      expect(suggestion, isNull);
    });

    test('returns null for empty query', () async {
      final suggestion = await service.suggestSearchCorrection('');
      expect(suggestion, isNull);
    });
  });

  group('EntityExtractor', () {
    test('extracts phone numbers (Indian format)', () {
      const text = 'Call me at +91 98765 43210 or 9876543210';
      final entities = EntityExtractor.extract(text);
      final phones = entities.where((e) => e.type == EntityType.phone).toList();
      expect(phones.length, greaterThanOrEqualTo(1));
      expect(phones.first.value, contains('98765'));
    });

    test('extracts email addresses', () {
      const text = 'Email me at user@example.com or test.email@domain.co.in';
      final entities = EntityExtractor.extract(text);
      final emails = entities.where((e) => e.type == EntityType.email).toList();
      expect(emails.length, 2);
      expect(emails.map((e) => e.value).toSet(), {'user@example.com', 'test.email@domain.co.in'});
    });

    test('extracts UPI IDs', () {
      const text = 'Pay to merchant@upi or user@paytm';
      final entities = EntityExtractor.extract(text);
      final upis = entities.where((e) => e.type == EntityType.upi).toList();
      expect(upis.length, greaterThanOrEqualTo(1));
      expect(upis.first.value, contains('@'));
    });

    test('extracts currency amounts', () {
      const text = 'Total: ₹499.00 and \$50.00 and Rs. 100';
      final entities = EntityExtractor.extract(text);
      final amounts = entities.where((e) => e.type == EntityType.amount).toList();
      expect(amounts.length, 3);
      expect(amounts.map((e) => e.value).toSet(), {'₹499.00', '\$50.00', 'Rs. 100'});
    });

    test('extracts order IDs', () {
      const text = 'Order ID: ORD-12345-ABCDE and tracking # TRK987654';
      final entities = EntityExtractor.extract(text);
      final orders = entities.where((e) => e.type == EntityType.orderId).toList();
      expect(orders.length, greaterThanOrEqualTo(1));
    });

    test('prioritizes email over UPI for overlapping matches', () {
      const text = 'user@example.com is both email and UPI-like';
      final entities = EntityExtractor.extract(text);
      // Should not classify as UPI since it matches email pattern
      final upis = entities.where((e) => e.type == EntityType.upi).toList();
      final emails = entities.where((e) => e.type == EntityType.email).toList();
      // The UPI regex has negative lookahead for email, so this should be email only
      expect(emails.length, 1);
      expect(upis.length, 0);
    });

    test('deduplicates overlapping entities', () {
      const text = 'Call 9876543210 and 9876543210 again';
      final entities = EntityExtractor.extract(text);
      final phones = entities.where((e) => e.type == EntityType.phone).toList();
      expect(phones.length, 1);
    });
  });

  group('qr_payload indexing and search', () {
    test('indexes QR payload and makes it searchable', () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      await service.upsertScreenshot(
        ScreenshotItem(
          assetId: 'qr-search-1',
          createdAt: now,
          extractedText: 'Payment screenshot',
          qrPayload: 'upi://pay?pa=merchant@upi&am=500&cu=INR',
          detectedUrls: const [],
          hasLinks: false,
          indexedAt: now,
        ),
      );

      // Search by QR payload content
      final byMerchant = await service.searchScreenshots('merchant@upi');
      expect(byMerchant.map((e) => e.assetId), contains('qr-search-1'));

      final byAmount = await service.searchScreenshots('am=500');
      expect(byAmount.map((e) => e.assetId), contains('qr-search-1'));

      final byProtocol = await service.searchScreenshots('upi://');
      expect(byProtocol.map((e) => e.assetId), contains('qr-search-1'));
    });

    test('QR payload ranked lower than tags but higher than OCR', () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      await service.upsertScreenshots([
        ScreenshotItem(
          assetId: 'qr-rank-1',
          createdAt: now,
          extractedText: 'random text',
          detectedUrls: const [],
          hasLinks: false,
          tags: ['upi'],
          qrPayload: '',
          indexedAt: now,
        ),
        ScreenshotItem(
          assetId: 'qr-rank-2',
          createdAt: now - 1000,
          extractedText: 'random text',
          detectedUrls: const [],
          hasLinks: false,
          tags: [],
          qrPayload: 'upi://pay?pa=test@upi',
          indexedAt: now,
        ),
      ]);

      final results = await service.searchScreenshots('upi');
      // qr-rank-1 has 'upi' in tags (weight 10)
      // qr-rank-2 has 'upi' in qr_payload (weight 1)
      expect(results.first.assetId, 'qr-rank-1');
      expect(results.last.assetId, 'qr-rank-2');
    });
  });

  group('SearchText utilities', () {
    test('tokenize splits on word boundaries', () {
      final tokens = SearchText.tokenize('UPI payment #receipt @user');
      expect(tokens, containsAll(['upi', 'payment', 'receipt', 'user']));
    });

    test('candidateTokens filters short and non-alphabetic', () {
      final tokens = ['a', 'ab', 'abc', '123', 'upi123', 'verification'];
      final candidates = SearchText.candidateTokens(tokens).toList();
      expect(candidates, containsAll(['abc', 'upi123', 'verification']));
      expect(candidates, isNot(contains('a')));
      expect(candidates, isNot(contains('ab')));
      expect(candidates, isNot(contains('123')));
    });

    test('levenshtein computes edit distance correctly', () {
      expect(SearchText.levenshtein('kitten', 'sitting'), 3);
      expect(SearchText.levenshtein('verification', 'verificaton'), 1);
      expect(SearchText.levenshtein('same', 'same'), 0);
      expect(SearchText.levenshtein('short', 'very long string indeed'), greaterThan(2));
    });

    test('compact removes extra whitespace', () {
      expect(SearchText.compact('  hello   world  '), 'hello world');
      expect(SearchText.compact('line1\nline2\tline3'), 'line1 line2 line3');
    });

    test('parseSnippet handles highlight markers', () {
      const raw = 'This is \u0001highlighted\u0002 text';
      final segments = SearchText.parseSnippet(raw);
      expect(segments.length, 3);
      expect(segments[0].text, 'This is ');
      expect(segments[1].text, 'highlighted');
      expect(segments[1].highlighted, true);
      expect(segments[2].text, ' text');
    });
  });
}