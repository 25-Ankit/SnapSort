// Unit tests for FTS4 sanitization, schema, and search behavior.

import 'dart:ffi';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqlite3/open.dart';
import 'package:snap_index/core/constants.dart';
import 'package:snap_index/data/database_service.dart';
import 'package:snap_index/data/models/screenshot_item.dart';

/// Prefer the versioned soname, which exists on most Linux distributions even
/// when the `-dev` package (providing `libsqlite3.so`) is not installed.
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
        onCreate: (db, version) => DatabaseService.createSchema(db, enableFts5: false),
      ),
    );
    service.useDatabase(db);
  });

  tearDown(() async {
    await db.close();
  });

  group('database path', () {
    test('creates a missing nested directory before opening with FFI',
        () async {
      final root = await Directory.systemTemp.createTemp('snapsort_db_path_');
      addTearDown(() async {
        if (await root.exists()) await root.delete(recursive: true);
      });

      // Mirrors the Windows release failure mode: the directory does not
      // exist yet, so opening the DB without creating it raises
      // SqliteException(14).
      final target = Directory(p.join(root.path, 'nested', 'support'));
      expect(await target.exists(), isFalse);

      final dbPath = await DatabaseService.ensureDatabasePath(target);
      expect(await target.exists(), isTrue);
      expect(p.join(target.path, AppConstants.dbName), dbPath);

      final isolated = await databaseFactory.openDatabase(
        dbPath,
        options: OpenDatabaseOptions(
          version: AppConstants.dbVersion,
          onCreate: (db, version) => DatabaseService.createSchema(db, enableFts5: false),
        ),
      );
      addTearDown(isolated.close);

      final tables = await isolated.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'screenshots'",
      );
      expect(tables, hasLength(1));
      expect(await isolated.getVersion(), AppConstants.dbVersion);
    });
  });

  group('sanitizeFtsQuery', () {
    test('strips FTS4 special operators', () {
      expect(
        DatabaseService.sanitizeFtsQuery('upi -pay "quoted" (paren)'),
        'upi pay quoted paren',
      );
    });

    test('collapses whitespace and trims', () {
      expect(DatabaseService.sanitizeFtsQuery('   a    b   '), 'a b');
    });

    test('removes colon and caret operators', () {
      expect(
          DatabaseService.sanitizeFtsQuery('title:foo^bar'), 'title foo bar');
    });
  });

  group('buildFtsMatchQuery', () {
    test('appends a prefix wildcard to each token', () {
      expect(DatabaseService.buildFtsMatchQuery('upi pay'), 'upi* pay*');
    });

    test('returns empty string when nothing usable remains', () {
      expect(DatabaseService.buildFtsMatchQuery('   '), '');
      expect(DatabaseService.buildFtsMatchQuery('***---'), '');
    });

    test('handles operators mixed with words', () {
      expect(DatabaseService.buildFtsMatchQuery('(upi) -pay'), 'upi* pay*');
    });
  });

  group('schema', () {
    test('uses Android-native FTS4 with asset_id unindexed', () async {
      final rows = await db.rawQuery(
        "SELECT sql FROM sqlite_master WHERE name = 'screenshots_fts'",
      );
      final sql = (rows.single['sql'] as String)
          .replaceAll(RegExp(r'\s+'), '')
          .toLowerCase();

      expect(sql, contains('usingfts4('));
      expect(sql, contains('notindexed=asset_id'));
      expect(sql, isNot(contains('fts5')));
    });

    test('v1 FTS5 database migrates to FTS4 without losing text', () async {
      final legacy = await databaseFactory.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(
          version: 1,
          onCreate: (db, version) async {
            await db.execute('''
              CREATE TABLE screenshots (
                asset_id TEXT PRIMARY KEY,
                created_at INTEGER NOT NULL,
                extracted_text TEXT NOT NULL DEFAULT '',
                detected_urls TEXT NOT NULL DEFAULT '[]',
                has_links INTEGER NOT NULL DEFAULT 0,
                indexed_at INTEGER NOT NULL
              )
            ''');
            await db.execute('''
              CREATE VIRTUAL TABLE screenshots_fts USING fts5(
                asset_id UNINDEXED,
                extracted_text
              )
            ''');
          },
        ),
      );
      addTearDown(legacy.close);

      final now = DateTime.now().millisecondsSinceEpoch;
      await legacy.insert('screenshots', {
        'asset_id': 'legacy-1',
        'created_at': now,
        'extracted_text': 'legacy searchable token',
        'detected_urls': '[]',
        'has_links': 0,
        'indexed_at': now,
      });
      await legacy.insert('screenshots_fts', {
        'asset_id': 'legacy-1',
        'extracted_text': 'legacy searchable token',
      });

      await DatabaseService.migrateV1ToV2(legacy);

      final schema = await legacy.rawQuery(
        "SELECT sql FROM sqlite_master WHERE name = 'screenshots_fts'",
      );
      expect(schema.single['sql'].toString().toLowerCase(), contains('fts4'));

      final matches = await legacy.rawQuery(
        'SELECT asset_id FROM screenshots_fts WHERE extracted_text MATCH ?',
        ['legacy*'],
      );
      expect(matches.single['asset_id'], 'legacy-1');
    });

    test('v2 database upgrades to v3 preserving rows and rebuilding FTS4',
        () async {
      final dir = await Directory.systemTemp.createTemp('snapsort_v2_');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final path = '${dir.path}/snap_index.db';

      final legacy = await databaseFactory.openDatabase(
        path,
        options: OpenDatabaseOptions(
          version: 2,
          onCreate: (db, version) async {
            await db.execute('''
              CREATE TABLE screenshots (
                asset_id TEXT PRIMARY KEY,
                created_at INTEGER NOT NULL,
                extracted_text TEXT NOT NULL DEFAULT '',
                detected_urls TEXT NOT NULL DEFAULT '[]',
                has_links INTEGER NOT NULL DEFAULT 0,
                indexed_at INTEGER NOT NULL
              )
            ''');
            await db.execute('''
              CREATE VIRTUAL TABLE screenshots_fts USING fts4(
                asset_id,
                extracted_text,
                notindexed=asset_id
              )
            ''');
            await db.execute('''
              CREATE INDEX idx_screenshots_created_at
              ON screenshots(created_at DESC)
            ''');
          },
        ),
      );

      final now = DateTime.now().millisecondsSinceEpoch;
      await legacy.insert('screenshots', {
        'asset_id': 'v2-1',
        'created_at': now,
        'extracted_text': 'legacy invoice text',
        'detected_urls': '["https://example.com"]',
        'has_links': 1,
        'indexed_at': now,
      });
      await legacy.insert('screenshots_fts', {
        'asset_id': 'v2-1',
        'extracted_text': 'legacy invoice text',
      });
      await legacy.close();

      final upgraded = await databaseFactory.openDatabase(
        path,
        options: OpenDatabaseOptions(
          version: AppConstants.dbVersion,
          onUpgrade: (db, oldVersion, newVersion) async {
            if (oldVersion < 2) await DatabaseService.migrateV1ToV2(db);
            if (oldVersion < 3) await DatabaseService.migrateV2ToV3(db);
          },
        ),
      );
      addTearDown(upgraded.close);

      final rows = await upgraded.query('screenshots');
      expect(rows, hasLength(1));
      final row = rows.single;
      expect(row['asset_id'], 'v2-1');
      expect(row['extracted_text'], 'legacy invoice text');
      expect(row['file_path'], '');
      expect(row['width'], 0);
      expect(row['height'], 0);
      expect(row['source_app'], 'Other');
      expect(row['device_type'], 'Mobile');
      expect(row['smart_category'], 'General');
      expect(row['tags'], '[]');
      expect(row['note'], '');

      final schema = await upgraded.rawQuery(
        "SELECT sql FROM sqlite_master WHERE name = 'screenshots_fts'",
      );
      final sql = schema.single['sql'].toString().toLowerCase();
      expect(sql, contains('fts4'));
      expect(sql, contains('tags'));
      expect(sql, contains('note'));
      expect(sql, contains('notindexed=asset_id'));

      final matches = await upgraded.rawQuery(
        'SELECT asset_id FROM screenshots_fts WHERE extracted_text MATCH ?',
        ['legacy*'],
      );
      expect(matches.single['asset_id'], 'v2-1');
    });
  });

  group('search', () {
    Future<void> seed() async {
      final now = DateTime.now().millisecondsSinceEpoch;
      await service.upsertScreenshots([
        ScreenshotItem(
          assetId: 'a1',
          createdAt: now,
          extractedText: 'UPI payment successful to merchant',
          detectedUrls: const ['https://upi.example/pay'],
          hasLinks: true,
          indexedAt: now,
        ),
        ScreenshotItem(
          assetId: 'a2',
          createdAt: now - const Duration(days: 30).inMilliseconds,
          extractedText: 'Delivery address near Main Street',
          detectedUrls: const [],
          hasLinks: false,
          indexedAt: now,
        ),
        ScreenshotItem(
          assetId: 'a3',
          createdAt: now - const Duration(days: 2).inMilliseconds,
          extractedText: 'Your OTP is 482913. Visit www.example.com/verify',
          detectedUrls: const ['https://www.example.com/verify'],
          hasLinks: true,
          indexedAt: now,
        ),
      ]);
    }

    test('finds rows by prefix match', () async {
      await seed();
      final results = await service.searchScreenshots('pay');
      expect(results.map((e) => e.assetId), contains('a1'));
    });

    test('prefix matches mid-word start', () async {
      await seed();
      final results = await service.searchScreenshots('deliv');
      expect(results.map((e) => e.assetId), contains('a2'));
    });

    test('does not throw on unsafe operator input', () async {
      await seed();
      final results = await service.searchScreenshots('upi" -pay (x)');
      expect(results, isA<List<ScreenshotItem>>());
    });

    test('has-links filter narrows results', () async {
      await seed();
      final results = await service.searchScreenshotsWithFilter(
        'example',
        AppConstants.filterHasLinks,
      );
      expect(results.map((e) => e.assetId), contains('a3'));
      expect(results.map((e) => e.assetId), isNot(contains('a2')));
    });

    test('finds rows by #tags and 1-line note', () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      await service.upsertScreenshot(
        ScreenshotItem(
          assetId: 'tag-1',
          createdAt: now,
          extractedText: 'payment receipt',
          detectedUrls: const [],
          hasLinks: false,
          tags: const ['tax', 'work'],
          note: 'Quarterly expense report',
          indexedAt: now,
        ),
      );

      final byTag = await service.searchScreenshots('tax');
      expect(byTag.map((e) => e.assetId), contains('tag-1'));

      final byNote = await service.searchScreenshots('quarterly');
      expect(byNote.map((e) => e.assetId), contains('tag-1'));

      final byHashTag = await service.searchScreenshots('#work');
      expect(byHashTag.map((e) => e.assetId), contains('tag-1'));
    });

    test('recent filter excludes old screenshots', () async {
      await seed();
      final results = await service.searchScreenshotsWithFilter(
        'address',
        AppConstants.filterRecent,
      );
      // a2 is 30 days old, so it must be excluded.
      expect(results.map((e) => e.assetId), isNot(contains('a2')));
    });

    test('empty query returns filter-based listing', () async {
      await seed();
      final all = await service.searchScreenshotsWithFilter(
        '',
        AppConstants.filterAll,
      );
      expect(all.length, 3);
      expect(all.first.assetId, 'a1'); // newest first

      final withLinks = await service.searchScreenshotsWithFilter(
        '',
        AppConstants.filterHasLinks,
      );
      expect(withLinks.map((e) => e.assetId).toSet(), {'a1', 'a3'});
    });

    test('smart filter applies links and recency standalone and combined',
        () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      ScreenshotItem item({
        required String id,
        required int createdAt,
        required bool hasLinks,
        String smartCategory = 'General',
        String sourceApp = 'Chrome',
      }) =>
          ScreenshotItem(
            assetId: id,
            createdAt: createdAt,
            sourceApp: sourceApp,
            smartCategory: smartCategory,
            extractedText: 'invoice paid',
            detectedUrls: hasLinks ? const ['https://example.com'] : const [],
            hasLinks: hasLinks,
            indexedAt: now,
          );

      await service.upsertScreenshots([
        item(
          id: 'new-link-receipt',
          createdAt: now,
          hasLinks: true,
          smartCategory: 'Receipts',
        ),
        item(
          id: 'new-plain-receipt',
          createdAt: now - const Duration(days: 1).inMilliseconds,
          hasLinks: false,
          smartCategory: 'Receipts',
        ),
        item(
          id: 'old-link-receipt',
          createdAt: now - const Duration(days: 30).inMilliseconds,
          hasLinks: true,
          smartCategory: 'Receipts',
        ),
        item(
          id: 'new-link-general',
          createdAt: now - const Duration(days: 2).inMilliseconds,
          hasLinks: true,
        ),
        item(
          id: 'new-link-other-app',
          createdAt: now - const Duration(days: 3).inMilliseconds,
          hasLinks: true,
          smartCategory: 'Receipts',
          sourceApp: 'WhatsApp',
        ),
      ]);

      // Standalone links filter.
      final links = await service.searchScreenshotsWithSmartFilter(
        '',
        null,
        null,
        null,
        true,
      );
      expect(
        links.map((e) => e.assetId).toSet(),
        {
          'new-link-receipt',
          'old-link-receipt',
          'new-link-general',
          'new-link-other-app',
        },
      );

      // Standalone recent filter (last 7 days) excludes the 30-day-old row.
      final recent = await service.searchScreenshotsWithSmartFilter(
        '',
        null,
        null,
        null,
        false,
        recentOnly: true,
      );
      expect(recent.map((e) => e.assetId), isNot(contains('old-link-receipt')));
      expect(recent.map((e) => e.assetId), contains('new-link-receipt'));

      // FTS4 + smart folder + links + recency combined.
      final combined = await service.searchScreenshotsWithSmartFilter(
        'invoice',
        'Receipts',
        null,
        'Chrome',
        true,
        recentOnly: true,
      );
      expect(combined.map((e) => e.assetId).toList(), ['new-link-receipt']);
    });
  });

  group('category covers', () {
    test('returns the newest screenshot per category plus All', () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      ScreenshotItem item(String id, int createdAt, String category) {
        return ScreenshotItem(
          assetId: id,
          createdAt: createdAt,
          smartCategory: category,
          extractedText: '',
          detectedUrls: const [],
          hasLinks: false,
          indexedAt: now,
        );
      }

      await service.upsertScreenshots([
        item('receipt-old', now - 2000, 'Receipts'),
        item('general-only', now - 1000, 'General'),
        item('receipt-new', now, 'Receipts'),
      ]);

      final covers = await service.getLatestScreenshotPerCategory();

      expect(covers['Receipts']?.assetId, 'receipt-new');
      expect(covers['General']?.assetId, 'general-only');
      expect(covers['All']?.assetId, 'receipt-new');
      expect(covers.containsKey('Code & Links'), isFalse);
    });
  });

  group('persistence', () {
    test('upsert then delete purges both tables', () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      await service.upsertScreenshot(
        ScreenshotItem(
          assetId: 'x1',
          createdAt: now,
          extractedText: 'searchable token',
          detectedUrls: const [],
          hasLinks: false,
          indexedAt: now,
        ),
      );

      expect(await service.getCount(), 1);
      expect((await service.searchScreenshots('searchable')).length, 1);

      await service.deleteScreenshot('x1');

      expect(await service.getCount(), 0);
      expect(await service.searchScreenshots('searchable'), isEmpty);
    });

    test('re-upserting an asset replaces its FTS4 row', () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      ScreenshotItem item({required String text}) => ScreenshotItem(
            assetId: 'same-id',
            createdAt: now,
            extractedText: text,
            detectedUrls: const [],
            hasLinks: false,
            indexedAt: now,
          );

      await service.upsertScreenshot(item(text: 'oldtoken'));
      await service.upsertScreenshot(item(text: 'newtoken'));

      expect(await service.searchScreenshots('oldtoken'), isEmpty);
      expect((await service.searchScreenshots('newtoken')).length, 1);
      expect(await service.getCount(), 1);
    });

    test('getAllAssetIds reflects stored rows', () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      await service.upsertScreenshots([
        ScreenshotItem(
          assetId: 'id-a',
          createdAt: now,
          extractedText: '',
          detectedUrls: const [],
          hasLinks: false,
          indexedAt: now,
        ),
        ScreenshotItem(
          assetId: 'id-b',
          createdAt: now,
          extractedText: '',
          detectedUrls: const [],
          hasLinks: false,
          indexedAt: now,
        ),
      ]);

      expect(await service.getAllAssetIds(), {'id-a', 'id-b'});

      await service.deleteScreenshots(['id-b']);
      expect(await service.getAllAssetIds(), {'id-a'});
    });

    test('detected_urls round-trips as JSON', () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      const urls = ['https://a.example', 'https://b.example'];
      await service.upsertScreenshot(
        ScreenshotItem(
          assetId: 'j1',
          createdAt: now,
          extractedText: 'links',
          detectedUrls: urls,
          hasLinks: true,
          indexedAt: now,
        ),
      );

      final rows = await service.getAllScreenshots();
      expect(rows.single.detectedUrls, urls);
      expect(rows.single.hasLinks, isTrue);
    });
  });
}
