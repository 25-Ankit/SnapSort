// SQLite + FTS4 schema v4, migrations, CRUD, and prefix search. FTS4 is bundled
// with Android's SQLite, so it works on older devices (API 29 / 32-bit) where
// FTS5 may be unavailable. v4 adds a lightweight `media_items` table for the
// Photos & Videos tab; those rows are metadata-only and never OCR'd.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:snap_index/core/constants.dart';
import 'package:snap_index/data/models/media_item.dart';
import 'package:snap_index/data/models/screenshot_item.dart';

/// Source app with its screenshot count (for sidebar badges).
class SourceAppCount {
  const SourceAppCount({required this.app, required this.count});
  final String app;
  final int count;
}

class DatabaseService {
  DatabaseService._();
  static final DatabaseService instance = DatabaseService._();

  Database? _database;
  Future<Database>? _opening;
  String? _databasePath;

  Future<Database> get database async {
    if (_database != null) return _database!;
    _opening ??= _open();
    return _opening!;
  }

  Future<Database> _open() async {
    final path = await resolveDatabasePath();
    _databasePath = path;
    _database = await openDatabase(
      path,
      version: AppConstants.dbVersion,
      onCreate: (db, version) => createSchema(db),
      onUpgrade: (db, oldVersion, newVersion) async {
        // v1 used FTS5, which is not guaranteed on older Android builds.
        if (oldVersion < 2) await migrateV1ToV2(db);
        if (oldVersion < 3) await migrateV2ToV3(db);
        if (oldVersion < 4) await migrateV3ToV4(db);
      },
      // Intentionally no `PRAGMA journal_mode = WAL`: that statement returns a
      // row, so sqflite on Android requires rawQuery() rather than execute().
      // Android manages WAL natively and indexing here is a single sequential
      // writer, so forcing journal mode adds no benefit.
    );
    return _database!;
  }

  /// Resolves the on-disk database file and guarantees its parent exists.
  ///
  /// `sqflite_common_ffi`'s default `getDatabasesPath()` may resolve to a
  /// relative directory in release Windows `.exe` builds, which surfaces as
  /// `SqliteException(14): unable to open database file`. Windows therefore
  /// uses the plugin-backed application support directory (`%APPDATA%`)
  /// instead. Android keeps the native sqflite directory.
  static Future<String> resolveDatabasePath() async {
    if (Platform.isWindows) {
      final supportDirectory = await getApplicationSupportDirectory();
      return ensureDatabasePath(supportDirectory);
    }
    return ensureDatabasePath(Directory(await getDatabasesPath()));
  }

  /// Creates [directory] recursively and returns the database file path.
  ///
  /// Public so tests can verify the FFI path behavior against an isolated,
  /// initially-missing directory.
  static Future<String> ensureDatabasePath(Directory directory) async {
    await directory.create(recursive: true);
    return join(directory.path, AppConstants.dbName);
  }

  /// Opens the database. Safe to call multiple times.
  Future<void> init() async {
    await database;
  }

  /// Injects an already-open database (used by tests).
  void useDatabase(Database db) {
    _database = db;
    _opening = Future.value(db);
  }

  /// Creates the schema. Public so tests can build an in-memory database.
  static Future<void> createSchema(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE screenshots (
        asset_id TEXT PRIMARY KEY,
        file_path TEXT NOT NULL DEFAULT '',
        created_at INTEGER NOT NULL,
        width INTEGER NOT NULL DEFAULT 0,
        height INTEGER NOT NULL DEFAULT 0,
        source_app TEXT NOT NULL DEFAULT 'Other',
        device_type TEXT NOT NULL DEFAULT 'Mobile',
        smart_category TEXT NOT NULL DEFAULT 'General',
        extracted_text TEXT NOT NULL DEFAULT '',
        detected_urls TEXT NOT NULL DEFAULT '[]',
        has_links INTEGER NOT NULL DEFAULT 0,
        tags TEXT NOT NULL DEFAULT '[]',
        note TEXT NOT NULL DEFAULT '',
        indexed_at INTEGER NOT NULL
      )
    ''');

    await _createFtsTable(db);

    await db.execute('''
      CREATE INDEX idx_screenshots_created_at ON screenshots(created_at DESC)
    ''');
    await db.execute('''
      CREATE INDEX idx_screenshots_smart_cat ON screenshots(smart_category)
    ''');
    await db.execute('''
      CREATE INDEX idx_screenshots_source_app ON screenshots(source_app)
    ''');

    await _createMediaTable(db);
  }

  /// Metadata-only cache for the Photos & Videos tab.
  static Future<void> _createMediaTable(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE media_items (
        id TEXT PRIMARY KEY,
        path TEXT NOT NULL DEFAULT '',
        media_type TEXT NOT NULL DEFAULT 'image',
        created_at INTEGER NOT NULL,
        file_size INTEGER NOT NULL DEFAULT 0,
        width INTEGER NOT NULL DEFAULT 0,
        height INTEGER NOT NULL DEFAULT 0,
        duration_ms INTEGER NOT NULL DEFAULT 0,
        camera_model TEXT NOT NULL DEFAULT '',
        mime_type TEXT NOT NULL DEFAULT '',
        sha256 TEXT
      )
    ''');
    await db.execute('''
      CREATE INDEX idx_media_created_at ON media_items(created_at DESC)
    ''');
    await db.execute('''
      CREATE INDEX idx_media_type ON media_items(media_type)
    ''');
    await db.execute('''
      CREATE INDEX idx_media_camera ON media_items(camera_model)
    ''');
  }

  /// FTS4 is part of the SQLite build shipped with Android, unlike FTS5.
  /// `asset_id` is stored but not indexed; OCR text, tags, and notes are all
  /// searchable through the table-level MATCH operator.
  static Future<void> _createFtsTable(DatabaseExecutor db) async {
    await db.execute('''
      CREATE VIRTUAL TABLE screenshots_fts USING fts4(
        asset_id,
        extracted_text,
        tags,
        note,
        notindexed=asset_id
      )
    ''');
  }

  /// Replaces the legacy FTS5 table with FTS4 and rebuilds its contents from
  /// the screenshots table so existing installs stay searchable.
  static Future<void> migrateV1ToV2(DatabaseExecutor db) async {
    await db.execute('DROP TABLE IF EXISTS screenshots_fts');
    await _createFtsTable(db);
    await db.execute('''
      INSERT INTO screenshots_fts (asset_id, extracted_text)
      SELECT asset_id, extracted_text FROM screenshots
    ''');
  }

  /// Adds the v3 metadata columns and rebuilds FTS4 with tags/note indexed.
  /// Existing OCR text is preserved and repopulated into the new index.
  static Future<void> migrateV2ToV3(DatabaseExecutor db) async {
    await db.execute(
      "ALTER TABLE screenshots ADD COLUMN file_path TEXT NOT NULL DEFAULT ''",
    );
    await db.execute(
      'ALTER TABLE screenshots ADD COLUMN width INTEGER NOT NULL DEFAULT 0',
    );
    await db.execute(
      'ALTER TABLE screenshots ADD COLUMN height INTEGER NOT NULL DEFAULT 0',
    );
    await db.execute(
      "ALTER TABLE screenshots ADD COLUMN source_app TEXT NOT NULL DEFAULT 'Other'",
    );
    await db.execute(
      "ALTER TABLE screenshots ADD COLUMN device_type TEXT NOT NULL DEFAULT 'Mobile'",
    );
    await db.execute(
      "ALTER TABLE screenshots ADD COLUMN smart_category TEXT NOT NULL DEFAULT 'General'",
    );
    await db.execute(
      "ALTER TABLE screenshots ADD COLUMN tags TEXT NOT NULL DEFAULT '[]'",
    );
    await db.execute(
      "ALTER TABLE screenshots ADD COLUMN note TEXT NOT NULL DEFAULT ''",
    );

    await db.execute('DROP TABLE IF EXISTS screenshots_fts');
    await _createFtsTable(db);
    await db.execute('''
      INSERT INTO screenshots_fts (asset_id, extracted_text, tags, note)
      SELECT asset_id, extracted_text, tags, note FROM screenshots
    ''');

    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_screenshots_smart_cat
      ON screenshots(smart_category)
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_screenshots_source_app
      ON screenshots(source_app)
    ''');
  }

  /// Adds the v4 metadata-only media table. Existing screenshots and OCR rows
  /// are untouched, so upgrading installs keep their searchable index.
  static Future<void> migrateV3ToV4(DatabaseExecutor db) async {
    final existing = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'media_items'",
    );
    if (existing.isEmpty) {
      await _createMediaTable(db);
    }
  }

  Future<void> close() async {
    final db = _database;
    if (db != null) {
      await db.close();
      _database = null;
      _opening = null;
    }
  }

  /// Copies the live SQLite database to a user-chosen path, or to the
  /// platform Downloads folder when no path is supplied.
  ///
  /// A WAL checkpoint is attempted first so the main database file is
  /// self-contained; `-wal` / `-shm` sidecars are copied as a fallback when
  /// they still exist. Returns the written path, or null when no writable
  /// location could be found.
  Future<String?> exportBackup({String? destinationPath}) async {
    try {
      final db = await database;
      try {
        await db.rawQuery('PRAGMA wal_checkpoint(FULL)');
      } catch (_) {
        // Not every SQLite build exposes WAL; the main file is still valid.
      }

      final source = File(_databasePath ?? await resolveDatabasePath());
      if (!await source.exists()) return null;

      final fileName =
          'snapsort-backup-${DateTime.now().millisecondsSinceEpoch}.db';
      final targets = <File>[];
      final chosen = destinationPath?.trim();
      if (chosen != null && chosen.isNotEmpty) {
        if (await FileSystemEntity.isDirectory(chosen)) {
          targets.add(File(join(chosen, fileName)));
        } else {
          targets.add(File(chosen));
        }
      } else {
        for (final directory in _backupDirectories()) {
          targets.add(File(join(directory.path, fileName)));
        }
      }

      for (final target in targets) {
        try {
          await target.parent.create(recursive: true);
          await source.copy(target.path);
          for (final suffix in const ['-wal', '-shm']) {
            final sidecar = File('${source.path}$suffix');
            if (await sidecar.exists()) {
              await sidecar.copy('${target.path}$suffix');
            }
          }
          return target.path;
        } catch (_) {
          // Try the next candidate (e.g. scoped storage blocked Downloads).
        }
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  static List<Directory> _backupDirectories() {
    final directories = <Directory>[];
    final seen = <String>{};

    void add(String? path, {String? child}) {
      if (path == null || path.trim().isEmpty) return;
      final directory = Directory(
        child == null ? path.trim() : join(path.trim(), child),
      );
      if (seen.add(directory.path)) directories.add(directory);
    }

    if (Platform.isWindows) {
      add(Platform.environment['USERPROFILE'], child: 'Downloads');
    }
    if (Platform.isAndroid) {
      add('/storage/emulated/0', child: 'Download');
      add(Platform.environment['EXTERNAL_STORAGE'], child: 'Download');
    }
    add(Platform.environment['HOME'], child: 'Downloads');
    add(Directory.systemTemp.path, child: 'SnapSort');
    return directories;
  }

  /// Sanitize user input for an FTS4 MATCH query by stripping operators that
  /// would otherwise cause a SQLite syntax error.
  static String sanitizeFtsQuery(String input) {
    return input
        .replaceAll(RegExp(r'[\*"#\-\(\)\:\^]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  /// Builds the FTS4 MATCH expression: each token gets a `*` prefix wildcard.
  /// Returns an empty string when nothing usable remains.
  static String buildFtsMatchQuery(String input) {
    final sanitized = sanitizeFtsQuery(input);
    if (sanitized.isEmpty) return '';
    return sanitized
        .split(RegExp(r'\s+'))
        .where((token) => token.isNotEmpty)
        .map((token) => '$token*')
        .join(' ');
  }

  /// Upsert a screenshot item (insert or replace).
  Future<void> upsertScreenshot(ScreenshotItem item) async {
    await upsertScreenshots([item]);
  }

  /// Batch upsert multiple items inside a single transaction.
  Future<void> upsertScreenshots(List<ScreenshotItem> items) async {
    if (items.isEmpty) return;
    final db = await database;
    final assetIds = items.map((item) => item.assetId).toList();
    final placeholders = List.filled(assetIds.length, '?').join(',');
    await db.transaction((txn) async {
      // FTS4 has no unique constraint on asset_id, so remove stale rows first
      // to keep one index row per screenshot when re-indexing.
      await txn.rawDelete(
        'DELETE FROM screenshots_fts WHERE asset_id IN ($placeholders)',
        assetIds,
      );
      final batch = txn.batch();
      for (final item in items) {
        batch.insert(
          'screenshots',
          item.toMap(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        batch.insert('screenshots_fts', item.toFtsMap());
      }
      await batch.commit(noResult: true);
    });
  }

  /// Delete a screenshot by asset_id.
  Future<void> deleteScreenshot(String assetId) async {
    await deleteScreenshots([assetId]);
  }

  /// Delete multiple screenshots by asset_ids.
  Future<void> deleteScreenshots(List<String> assetIds) async {
    if (assetIds.isEmpty) return;
    final db = await database;
    final placeholders = List.filled(assetIds.length, '?').join(',');
    await db.transaction((txn) async {
      await txn.rawDelete(
        'DELETE FROM screenshots WHERE asset_id IN ($placeholders)',
        assetIds,
      );
      await txn.rawDelete(
        'DELETE FROM screenshots_fts WHERE asset_id IN ($placeholders)',
        assetIds,
      );
    });
  }

  /// Get a single screenshot row by asset id, or null when it is not indexed.
  Future<ScreenshotItem?> getScreenshotById(String assetId) async {
    final db = await database;
    final maps = await db.query(
      'screenshots',
      where: 'asset_id = ?',
      whereArgs: [assetId],
      limit: 1,
    );
    if (maps.isEmpty) return null;
    return ScreenshotItem.fromMap(maps.first);
  }

  /// Get all screenshots ordered by created_at DESC.
  Future<List<ScreenshotItem>> getAllScreenshots() async {
    final db = await database;
    final maps = await db.query('screenshots', orderBy: 'created_at DESC');
    return maps.map(ScreenshotItem.fromMap).toList();
  }

  /// Batch upsert Photos & Videos metadata rows.
  Future<void> upsertMediaItems(List<MediaItem> items) async {
    if (items.isEmpty) return;
    final db = await database;
    final batch = db.batch();
    for (final item in items) {
      batch.insert(
        'media_items',
        item.toMap(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    await batch.commit(noResult: true);
  }

  /// Delete media rows by id (used when files disappear from the device).
  Future<void> deleteMediaItems(List<String> ids) async {
    if (ids.isEmpty) return;
    final db = await database;
    final placeholders = List.filled(ids.length, '?').join(',');
    await db.delete(
      'media_items',
      where: 'id IN ($placeholders)',
      whereArgs: ids,
    );
  }

  /// Get all media ids currently cached.
  Future<Set<String>> getAllMediaIds() async {
    final db = await database;
    final maps = await db.query('media_items', columns: ['id']);
    return maps.map((m) => m['id'] as String).toSet();
  }

  /// Get every cached media row, newest first.
  Future<List<MediaItem>> getAllMediaItems() async {
    final db = await database;
    final maps = await db.query(
      'media_items',
      orderBy: 'created_at DESC',
    );
    return maps.map(MediaItem.fromMap).toList();
  }

  /// Query the Photos & Videos grid with lightweight metadata filters.
  Future<List<MediaItem>> searchMediaItems({
    bool videosOnly = false,
    bool highResOnly = false,
    bool largeFilesOnly = false,
    String? cameraModel,
    String? query,
  }) async {
    final db = await database;
    final where = <String>[];
    final args = <Object?>[];

    if (videosOnly) {
      where.add('media_type = ?');
      args.add(MediaType.video.dbValue);
    }
    if (highResOnly) {
      where.add('(width >= ? OR height >= ?)');
      args
        ..add(AppConstants.mediaHighResMinWidth)
        ..add(AppConstants.mediaHighResMinHeight);
    }
    if (largeFilesOnly) {
      where.add('file_size > ?');
      args.add(AppConstants.mediaLargeFileBytes);
    }
    if (cameraModel != null && cameraModel.trim().isNotEmpty) {
      where.add('camera_model = ?');
      args.add(cameraModel.trim());
    }
    final trimmed = query?.trim() ?? '';
    if (trimmed.isNotEmpty) {
      where.add('path LIKE ?');
      args.add('%$trimmed%');
    }

    final maps = await db.query(
      'media_items',
      where: where.isEmpty ? null : where.join(' AND '),
      whereArgs: args.isEmpty ? null : args,
      orderBy: 'created_at DESC',
    );
    return maps.map(MediaItem.fromMap).toList();
  }

  /// Distinct camera models available for the Camera Model filter.
  Future<List<String>> getMediaCameraModels() async {
    final db = await database;
    final maps = await db.rawQuery('''
      SELECT DISTINCT camera_model
      FROM media_items
      WHERE camera_model <> ''
      ORDER BY camera_model ASC
    ''');
    return maps.map((m) => m['camera_model'] as String).toList();
  }

  /// Count cached media rows.
  Future<int> getMediaCount() async {
    final db = await database;
    final result =
        await db.rawQuery('SELECT COUNT(*) as count FROM media_items');
    return Sqflite.firstIntValue(result) ?? 0;
  }

  /// Get screenshots filtered by has_links.
  Future<List<ScreenshotItem>> getScreenshotsByHasLinks(bool hasLinks) async {
    final db = await database;
    final maps = await db.query(
      'screenshots',
      where: 'has_links = ?',
      whereArgs: [hasLinks ? 1 : 0],
      orderBy: 'created_at DESC',
    );
    return maps.map(ScreenshotItem.fromMap).toList();
  }

  /// Get recent screenshots (last 7 days).
  Future<List<ScreenshotItem>> getRecentScreenshots() async {
    final db = await database;
    final sevenDaysAgo =
        DateTime.now().subtract(const Duration(days: 7)).millisecondsSinceEpoch;
    final maps = await db.query(
      'screenshots',
      where: 'created_at >= ?',
      whereArgs: [sevenDaysAgo],
      orderBy: 'created_at DESC',
    );
    return maps.map(ScreenshotItem.fromMap).toList();
  }

  /// Get all asset_ids currently stored.
  Future<Set<String>> getAllAssetIds() async {
    final db = await database;
    final maps = await db.query('screenshots', columns: ['asset_id']);
    return maps.map((m) => m['asset_id'] as String).toSet();
  }

  /// Rows that still carry the exact v2 -> v3 migration defaults. Used by the
  /// indexing service to backfill source app, dimensions, and smart category.
  Future<List<ScreenshotItem>> getScreenshotsWithDefaultMetadata() async {
    final db = await database;
    final maps = await db.query(
      'screenshots',
      where: 'source_app = ? AND device_type = ? AND smart_category = ?',
      whereArgs: ['Other', 'Mobile', 'General'],
      orderBy: 'created_at DESC',
    );
    return maps.map(ScreenshotItem.fromMap).toList();
  }

  /// Search screenshots using FTS4 with prefix matching.
  Future<List<ScreenshotItem>> searchScreenshots(String query) async {
    return searchScreenshotsWithFilter(query, AppConstants.filterAll);
  }

  /// Search screenshots with an optional filter applied.
  Future<List<ScreenshotItem>> searchScreenshotsWithFilter(
    String query,
    String filter,
  ) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      switch (filter) {
        case AppConstants.filterHasLinks:
          return getScreenshotsByHasLinks(true);
        case AppConstants.filterRecent:
          return getRecentScreenshots();
        default:
          return getAllScreenshots();
      }
    }

    final ftsQuery = buildFtsMatchQuery(trimmed);
    if (ftsQuery.isEmpty) return [];

    final db = await database;
    // FTS4 allows only one MATCH per query, and the left operand must be the
    // virtual table name (not its alias). The table-level MATCH searches all
    // indexed columns (extracted_text, tags, note); asset_id is notindexed.
    var whereClause = 'screenshots_fts MATCH ?';
    final whereArgs = <Object?>[ftsQuery];

    switch (filter) {
      case AppConstants.filterHasLinks:
        whereClause += ' AND s.has_links = 1';
        break;
      case AppConstants.filterRecent:
        final sevenDaysAgo = DateTime.now()
            .subtract(const Duration(days: 7))
            .millisecondsSinceEpoch;
        whereClause += ' AND s.created_at >= ?';
        whereArgs.add(sevenDaysAgo);
        break;
    }

    final maps = await db.rawQuery('''
      SELECT s.* FROM screenshots s
      JOIN screenshots_fts f ON s.asset_id = f.asset_id
      WHERE $whereClause
      ORDER BY s.created_at DESC
    ''', whereArgs);

    return maps.map(ScreenshotItem.fromMap).toList();
  }

  /// Get count of stored screenshots.
  Future<int> getCount() async {
    final db = await database;
    final result =
        await db.rawQuery('SELECT COUNT(*) as count FROM screenshots');
    return Sqflite.firstIntValue(result) ?? 0;
  }

  /// Get distinct source apps with their screenshot counts (for sidebar badges).
  Future<List<SourceAppCount>> getSourceAppCounts() async {
    final db = await database;
    final maps = await db.rawQuery('''
      SELECT source_app as app, COUNT(*) as count
      FROM screenshots
      GROUP BY source_app
      ORDER BY count DESC, source_app ASC
    ''');
    return maps
        .map((m) => SourceAppCount(
              app: m['app'] as String,
              count: m['count'] as int,
            ))
        .toList();
  }

  /// Get screenshot counts per smart category.
  Future<Map<String, int>> getSmartCategoryCounts() async {
    final db = await database;
    final maps = await db.rawQuery('''
      SELECT smart_category as category, COUNT(*) as count
      FROM screenshots
      GROUP BY smart_category
    ''');
    return {for (var m in maps) m['category'] as String: m['count'] as int};
  }

  /// Most recent screenshot per smart category, used as category-card covers.
  ///
  /// The result is keyed by the stored category value plus `All` for the
  /// newest screenshot overall. Categories without screenshots are omitted.
  Future<Map<String, ScreenshotItem>> getLatestScreenshotPerCategory() async {
    final db = await database;
    final maps = await db.rawQuery('''
      SELECT s.* FROM screenshots s
      INNER JOIN (
        SELECT smart_category, MAX(created_at) AS max_created
        FROM screenshots
        GROUP BY smart_category
      ) latest
        ON latest.smart_category = s.smart_category
        AND latest.max_created = s.created_at
      ORDER BY s.created_at DESC
    ''');

    final covers = <String, ScreenshotItem>{};
    for (final map in maps) {
      final item = ScreenshotItem.fromMap(map);
      covers.putIfAbsent(item.smartCategory, () => item);
      covers.putIfAbsent('All', () => item);
    }
    return covers;
  }

  /// Get screenshot counts per device type.
  Future<Map<String, int>> getDeviceTypeCounts() async {
    final db = await database;
    final maps = await db.rawQuery('''
      SELECT device_type as type, COUNT(*) as count
      FROM screenshots
      GROUP BY device_type
    ''');
    return {for (var m in maps) m['type'] as String: m['count'] as int};
  }

  /// Get total count matching the current smart filter (for badge on "All" item).
  Future<int> getFilteredCount({
    String? smartCategory,
    String? deviceType,
    String? sourceApp,
    bool hasLinks = false,
    bool recentOnly = false,
  }) async {
    final db = await database;
    final where = <String>[];
    final args = <Object?>[];
    if (smartCategory != null) {
      where.add('smart_category = ?');
      args.add(smartCategory);
    }
    if (deviceType != null) {
      where.add('device_type = ?');
      args.add(deviceType);
    }
    if (sourceApp != null) {
      where.add('source_app = ?');
      args.add(sourceApp);
    }
    if (hasLinks) {
      where.add('has_links = 1');
    }
    if (recentOnly) {
      where.add('created_at >= ?');
      args.add(
        DateTime.now().subtract(const Duration(days: 7)).millisecondsSinceEpoch,
      );
    }
    final whereClause = where.isEmpty ? '' : 'WHERE ${where.join(' AND ')}';
    final result = await db.rawQuery(
      'SELECT COUNT(*) as count FROM screenshots $whereClause',
      args,
    );
    return Sqflite.firstIntValue(result) ?? 0;
  }

  /// Update tags and note for a screenshot, refreshing FTS4 index.
  Future<void> updateTagsAndNote(
    String assetId,
    List<String> tags,
    String note,
  ) async {
    final db = await database;
    final tagsJson = jsonEncode(tags);
    // Use a transaction to update both tables atomically
    await db.transaction((txn) async {
      // Update main table
      await txn.rawUpdate('''
        UPDATE screenshots
        SET tags = ?, note = ?
        WHERE asset_id = ?
      ''', [tagsJson, note, assetId]);
      // Update FTS4: delete stale row, insert fresh
      await txn.rawDelete(
        'DELETE FROM screenshots_fts WHERE asset_id = ?',
        [assetId],
      );
      // Get the updated row for FTS4
      final maps = await txn.query(
        'screenshots',
        where: 'asset_id = ?',
        whereArgs: [assetId],
      );
      if (maps.isNotEmpty) {
        final item = maps.first;
        await txn.insert('screenshots_fts', {
          'asset_id': item['asset_id'],
          'extracted_text': item['extracted_text'],
          'tags': item['tags'],
          'note': item['note'],
        });
      }
    });
  }

  /// Search with full smart filter support (used by provider).
  Future<List<ScreenshotItem>> searchScreenshotsWithSmartFilter(
    String query,
    String? smartCategory,
    String? deviceType,
    String? sourceApp,
    bool hasLinks, {
    bool recentOnly = false,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      final where = <String>[];
      final args = <Object?>[];
      if (smartCategory != null) {
        where.add('smart_category = ?');
        args.add(smartCategory);
      }
      if (deviceType != null) {
        where.add('device_type = ?');
        args.add(deviceType);
      }
      if (sourceApp != null) {
        where.add('source_app = ?');
        args.add(sourceApp);
      }
      if (hasLinks) {
        where.add('has_links = 1');
      }
      if (recentOnly) {
        where.add('created_at >= ?');
        args.add(
          DateTime.now()
              .subtract(const Duration(days: 7))
              .millisecondsSinceEpoch,
        );
      }
      final whereClause = where.isEmpty ? '' : 'WHERE ${where.join(' AND ')}';
      final maps = await database.then((db) => db.rawQuery('''
        SELECT * FROM screenshots
        $whereClause
        ORDER BY created_at DESC
      ''', args));
      return maps.map(ScreenshotItem.fromMap).toList();
    }

    final ftsQuery = buildFtsMatchQuery(trimmed);
    if (ftsQuery.isEmpty) return [];

    final db = await database;
    final where = ['screenshots_fts MATCH ?'];
    final args = <Object?>[ftsQuery];
    if (smartCategory != null) {
      where.add('s.smart_category = ?');
      args.add(smartCategory);
    }
    if (deviceType != null) {
      where.add('s.device_type = ?');
      args.add(deviceType);
    }
    if (sourceApp != null) {
      where.add('s.source_app = ?');
      args.add(sourceApp);
    }
    if (hasLinks) {
      where.add('s.has_links = 1');
    }
    if (recentOnly) {
      where.add('s.created_at >= ?');
      args.add(
        DateTime.now().subtract(const Duration(days: 7)).millisecondsSinceEpoch,
      );
    }
    final whereClause = where.join(' AND ');

    final maps = await db.rawQuery('''
      SELECT s.* FROM screenshots s
      JOIN screenshots_fts f ON s.asset_id = f.asset_id
      WHERE $whereClause
      ORDER BY s.created_at DESC
    ''', args);

    return maps.map(ScreenshotItem.fromMap).toList();
  }
}
