// SQLite schema v5, migrations, CRUD, and local retrieval.
//
// Search uses FTS5 when the host SQLite build provides it (desktop, modern
// Android) and falls back to FTS4 with pure-Dart weighted ranking/snippets on
// Android 10, whose bundled SQLite often lacks the fts5 module. Both modes are
// kept in sync through AFTER INSERT/UPDATE/DELETE triggers.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:snap_index/core/constants.dart';
import 'package:snap_index/data/models/media_item.dart';
import 'package:snap_index/data/models/screenshot_item.dart';
import 'package:snap_index/services/search/search_ranker.dart';
import 'package:snap_index/services/search/search_text.dart';

/// Source app with its screenshot count (for sidebar badges).
class SourceAppCount {
  const SourceAppCount({required this.app, required this.count});
  final String app;
  final int count;
}

/// Persisted saved search with live match count.
class SavedSearch {
  SavedSearch({
    required this.id,
    required this.name,
    required this.query,
    required this.filters,
    required this.sortOrder,
    required this.gridColumns,
    required this.createdAt,
    this.matchCount = 0,
  });

  final int id;
  final String name;
  final String query;
  final Map<String, dynamic> filters;
  final String sortOrder;
  final int gridColumns;
  final int createdAt;
  int matchCount;

  factory SavedSearch.fromMap(Map<String, dynamic> map) {
    Map<String, dynamic> filters = {};
    try {
      filters = jsonDecode(map['filters_json'] as String? ?? '{}') as Map<String, dynamic>;
    } catch (_) {
      filters = {};
    }
    return SavedSearch(
      id: map['id'] as int,
      name: map['name'] as String,
      query: map['query'] as String? ?? '',
      filters: filters,
      sortOrder: map['sort_order'] as String? ?? 'date_desc',
      gridColumns: map['grid_columns'] as int? ?? 3,
      createdAt: map['created_at'] as int,
    );
  }
}

/// Which virtual-table implementation is backing `screenshots_fts`.
enum FtsKind { fts5, fts4 }

class DatabaseService {
  DatabaseService._();
  static final DatabaseService instance = DatabaseService._();

  /// Indexed screenshots_fts columns, in declaration order.
  static const List<String> ftsColumns = [
    'tags',
    'note',
    'source_app',
    'extracted_text',
    'qr_payload',
  ];

  /// bm25 weights for [ftsColumns]: tags > notes > app > QR > OCR.
  static const String _fts5Weights = '10.0, 6.0, 4.0, 1.0, 2.0';

  static const int _sqlChunkSize = 500;

  Database? _database;
  Future<Database>? _opening;
  String? _databasePath;
  FtsKind? _ftsKindCache;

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
        if (oldVersion < 5) await migrateV4ToV5(db);
      },
      // Intentionally no `PRAGMA journal_mode = WAL`: that statement returns a
      // row, so sqflite on Android requires rawQuery() rather than execute().
      // Android manages WAL natively and indexing here is a single sequential
      // writer, so forcing journal mode adds no benefit.
    );
    _ftsKindCache = null;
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
    _ftsKindCache = null;
  }

  /// Whether the host SQLite build supports FTS5. Probes a temporary virtual
  /// table so no partial objects are left behind when the module is missing.
  static Future<bool> supportsFts5(DatabaseExecutor db) async {
    const probe = '__snapsort_fts5_probe';
    try {
      await db.execute(
        'CREATE VIRTUAL TABLE temp.$probe USING fts5(content)',
      );
      await db.execute('DROP TABLE IF EXISTS temp.$probe');
      return true;
    } catch (_) {
      try {
        await db.execute('DROP TABLE IF EXISTS temp.$probe');
      } catch (_) {
        // The fts5 module is unavailable; nothing was created.
      }
      return false;
    }
  }

  /// Creates the schema. Public so tests can build an in-memory database.
  ///
  /// [enableFts5] defaults to runtime detection; tests pass `false` to
  /// exercise the Android 10 FTS4 fallback deterministically.
  static Future<void> createSchema(
    DatabaseExecutor db, {
    bool? enableFts5,
  }) async {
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
        indexed_at INTEGER NOT NULL,
        entities_json TEXT NOT NULL DEFAULT '[]',
        qr_payload TEXT NOT NULL DEFAULT '',
        dominant_color TEXT,
        is_dark_theme INTEGER NOT NULL DEFAULT 0,
        dhash TEXT,
        expires_at INTEGER
      )
    ''');

    final useFts5 = enableFts5 ?? await supportsFts5(db);
    await _createFts(db, fts5: useFts5);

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
    await _createSavedSearchesTable(db);
  }

  /// Metadata-only cache for the Photos & Videos tab.
  static Future<void> _createMediaTable(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS media_items (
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
      CREATE INDEX IF NOT EXISTS idx_media_created_at
      ON media_items(created_at DESC)
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_media_type ON media_items(media_type)
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_media_camera ON media_items(camera_model)
    ''');
  }

  /// Persisted Smart Views (facet + sort + density). Phase 3 reads this table;
  /// v5 creates it now so v1.2 needs only one migration.
  static Future<void> _createSavedSearchesTable(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS saved_searches (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        query TEXT NOT NULL DEFAULT '',
        filters_json TEXT NOT NULL DEFAULT '{}',
        sort_order TEXT NOT NULL DEFAULT 'date_desc',
        grid_columns INTEGER NOT NULL DEFAULT 3,
        created_at INTEGER NOT NULL
      )
    ''');
  }

  /// Recreates the FTS table and triggers for the selected SQLite capability.
  static Future<void> _createFts(
    DatabaseExecutor db, {
    required bool fts5,
    List<String> columns = ftsColumns,
    bool triggers = true,
  }) async {
    await _dropFtsArtifacts(db);
    await db.execute('DROP TABLE IF EXISTS screenshots_fts');

    if (fts5) {
      await db.execute('''
        CREATE VIRTUAL TABLE screenshots_fts USING fts5(
          tags,
          note,
          source_app,
          extracted_text,
          qr_payload,
          content='screenshots',
          content_rowid='rowid',
          tokenize='porter unicode61 remove_diacritics 1'
        )
      ''');
    } else {
      final indexedColumns = columns.join(', ');
      await db.execute('''
        CREATE VIRTUAL TABLE screenshots_fts USING fts4(
          asset_id,
          $indexedColumns,
          tokenize=simple,
          notindexed=asset_id
        )
      ''');
    }

    if (triggers) {
      if (fts5) {
        await _createFts5Triggers(db);
      } else {
        await _createFts4Triggers(db, columns);
      }
    }
  }

  static Future<void> _dropFtsArtifacts(DatabaseExecutor db) async {
    for (final trigger in const [
      'screenshots_fts_ai',
      'screenshots_fts_au',
      'screenshots_fts_ad',
    ]) {
      await db.execute('DROP TRIGGER IF EXISTS $trigger');
    }
  }

  static Future<void> _createFts5Triggers(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TRIGGER screenshots_fts_ai AFTER INSERT ON screenshots BEGIN
        INSERT INTO screenshots_fts(
          rowid, tags, note, source_app, extracted_text, qr_payload
        ) VALUES (
          new.rowid, new.tags, new.note, new.source_app,
          new.extracted_text, new.qr_payload
        );
      END
    ''');
    await db.execute('''
      CREATE TRIGGER screenshots_fts_ad AFTER DELETE ON screenshots BEGIN
        INSERT INTO screenshots_fts(
          screenshots_fts, rowid, tags, note, source_app,
          extracted_text, qr_payload
        ) VALUES (
          'delete', old.rowid, old.tags, old.note, old.source_app,
          old.extracted_text, old.qr_payload
        );
      END
    ''');
    await db.execute('''
      CREATE TRIGGER screenshots_fts_au AFTER UPDATE ON screenshots BEGIN
        INSERT INTO screenshots_fts(
          screenshots_fts, rowid, tags, note, source_app,
          extracted_text, qr_payload
        ) VALUES (
          'delete', old.rowid, old.tags, old.note, old.source_app,
          old.extracted_text, old.qr_payload
        );
        INSERT INTO screenshots_fts(
          rowid, tags, note, source_app, extracted_text, qr_payload
        ) VALUES (
          new.rowid, new.tags, new.note, new.source_app,
          new.extracted_text, new.qr_payload
        );
      END
    ''');
  }

  static Future<void> _createFts4Triggers(
    DatabaseExecutor db,
    List<String> columns,
  ) async {
    final colList = ['asset_id', ...columns].join(', ');
    final newValues = ['new.asset_id', ...columns.map((c) => 'new.$c')].join(', ');
    await db.execute('''
      CREATE TRIGGER screenshots_fts_ai AFTER INSERT ON screenshots BEGIN
        INSERT INTO screenshots_fts($colList) VALUES ($newValues);
      END
    ''');
    await db.execute('''
      CREATE TRIGGER screenshots_fts_ad AFTER DELETE ON screenshots BEGIN
        DELETE FROM screenshots_fts WHERE asset_id = old.asset_id;
      END
    ''');
    await db.execute('''
      CREATE TRIGGER screenshots_fts_au AFTER UPDATE ON screenshots BEGIN
        DELETE FROM screenshots_fts WHERE asset_id = old.asset_id;
        INSERT INTO screenshots_fts($colList) VALUES ($newValues);
      END
    ''');
  }

  /// Replaces the legacy FTS5 table with FTS4 and rebuilds its contents from
  /// the screenshots table so existing installs stay searchable.
  static Future<void> migrateV1ToV2(DatabaseExecutor db) async {
    await _dropFtsArtifacts(db);
    await db.execute('DROP TABLE IF EXISTS screenshots_fts');
    await db.execute('''
      CREATE VIRTUAL TABLE screenshots_fts USING fts4(
        asset_id,
        extracted_text,
        tokenize=simple,
        notindexed=asset_id
      )
    ''');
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

    // Intermediate migration step: keep FTS4 for compatibility. The v4 -> v5
    // migration immediately upgrades this table to FTS5 when supported.
    await _createFts(
      db,
      fts5: false,
      columns: const ['tags', 'note', 'source_app', 'extracted_text'],
      triggers: false,
    );
    await db.execute('''
      INSERT INTO screenshots_fts (
        asset_id, tags, note, source_app, extracted_text
      )
      SELECT asset_id, tags, note, source_app, extracted_text FROM screenshots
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

  /// Adds v5 indexing columns, the saved_searches table, and a fresh FTS
  /// index (FTS5 when available, otherwise FTS4) backfilled from all rows.
  static Future<void> migrateV4ToV5(
    DatabaseExecutor db, {
    bool? enableFts5,
  }) async {
    Future<void> addColumn(String name, String definition) async {
      if (await _hasColumn(db, 'screenshots', name)) return;
      await db.execute(
        'ALTER TABLE screenshots ADD COLUMN $name $definition',
      );
    }

    await addColumn('entities_json', "TEXT NOT NULL DEFAULT '[]'");
    await addColumn('qr_payload', "TEXT NOT NULL DEFAULT ''");
    await addColumn('dominant_color', 'TEXT');
    await addColumn('is_dark_theme', 'INTEGER NOT NULL DEFAULT 0');
    await addColumn('dhash', 'TEXT');
    await addColumn('expires_at', 'INTEGER');

    await _createSavedSearchesTable(db);

    final useFts5 = enableFts5 ?? await supportsFts5(db);
    await _createFts(db, fts5: useFts5);
    await _backfillFts(db, fts5: useFts5);
  }

  static Future<bool> _hasColumn(
    DatabaseExecutor db,
    String table,
    String column,
  ) async {
    final rows = await db.rawQuery('PRAGMA table_info($table)');
    return rows.any((row) => row['name'] == column);
  }

  static Future<void> _backfillFts(
    DatabaseExecutor db, {
    required bool fts5,
  }) async {
    if (fts5) {
      await db.execute(
        "INSERT INTO screenshots_fts(screenshots_fts) VALUES('rebuild')",
      );
      return;
    }
    await db.execute('''
      INSERT INTO screenshots_fts (
        asset_id, tags, note, source_app, extracted_text, qr_payload
      )
      SELECT asset_id, tags, note, source_app, extracted_text, qr_payload
      FROM screenshots
    ''');
  }

  Future<void> close() async {
    final db = _database;
    if (db != null) {
      await db.close();
      _database = null;
      _opening = null;
      _ftsKindCache = null;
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

  /// Sanitize user input for a MATCH query by stripping operators that would
  /// otherwise cause a SQLite syntax error in FTS4 or FTS5.
  static String sanitizeFtsQuery(String input) {
    return input
        .replaceAll(RegExp(r'''[\*"'#\-\(\)\:\^@\/=]'''), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  /// Builds the MATCH expression: each token gets a `*` prefix wildcard.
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

  /// Detects which FTS implementation backs the current database.
  Future<FtsKind> ftsKind() async => _ftsKind(await database);

  Future<FtsKind> _ftsKind(Database db) async {
    final cached = _ftsKindCache;
    if (cached != null) return cached;
    final rows = await db.rawQuery(
      "SELECT sql FROM sqlite_master WHERE name = 'screenshots_fts' LIMIT 1",
    );
    final sql = rows.isEmpty ? '' : rows.first['sql']?.toString() ?? '';
    final kind = sql.toLowerCase().contains('fts5') ? FtsKind.fts5 : FtsKind.fts4;
    _ftsKindCache = kind;
    return kind;
  }

  /// Upsert a screenshot item (insert or replace).
  Future<void> upsertScreenshot(ScreenshotItem item) async {
    await upsertScreenshots([item]);
  }

  /// Batch upsert multiple items inside a single transaction.
  ///
  /// Existing rows are deleted first (the delete trigger clears the FTS entry)
  /// and new rows are inserted (the insert trigger repopulates FTS). This
  /// avoids `INSERT OR REPLACE`, whose implicit delete does not fire triggers
  /// on every supported SQLite version.
  Future<void> upsertScreenshots(List<ScreenshotItem> items) async {
    if (items.isEmpty) return;
    final byId = <String, ScreenshotItem>{
      for (final item in items) item.assetId: item,
    };
    final unique = byId.values.toList();
    final db = await database;
    await db.transaction((txn) async {
      await _deleteScreenshotsInChunks(
        txn,
        unique.map((item) => item.assetId).toList(),
      );
      final batch = txn.batch();
      for (final item in unique) {
        batch.insert('screenshots', item.toMap());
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
    await db.transaction((txn) async {
      await _deleteScreenshotsInChunks(txn, assetIds);
    });
  }

  Future<void> _deleteScreenshotsInChunks(
    DatabaseExecutor txn,
    List<String> assetIds,
  ) async {
    for (var start = 0; start < assetIds.length; start += _sqlChunkSize) {
      final chunk = assetIds.skip(start).take(_sqlChunkSize).toList();
      if (chunk.isEmpty) continue;
      final placeholders = List.filled(chunk.length, '?').join(',');
      await txn.rawDelete(
        'DELETE FROM screenshots WHERE asset_id IN ($placeholders)',
        chunk,
      );
    }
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

  /// Search screenshots using the best available FTS implementation.
  Future<List<ScreenshotItem>> searchScreenshots(String query) async {
    return searchScreenshotsWithFilter(query, AppConstants.filterAll);
  }

  /// Search screenshots with a simple "All / Has Links / Recent" filter.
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

    final where = <String>[];
    final args = <Object?>[];
    switch (filter) {
      case AppConstants.filterHasLinks:
        where.add('s.has_links = 1');
        break;
      case AppConstants.filterRecent:
        where.add('s.created_at >= ?');
        args.add(
          DateTime.now()
              .subtract(const Duration(days: 7))
              .millisecondsSinceEpoch,
        );
        break;
    }
    return _searchIndexed(trimmed, where: where, extraArgs: args);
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

  /// Update tags and note for a screenshot. The AFTER UPDATE trigger refreshes
  /// the FTS row (FTS5 delete+insert or FTS4 delete+insert).
  Future<void> updateTagsAndNote(
    String assetId,
    List<String> tags,
    String note,
  ) async {
    final db = await database;
    await db.rawUpdate('''
      UPDATE screenshots
      SET tags = ?, note = ?
      WHERE asset_id = ?
    ''', [jsonEncode(tags), note, assetId]);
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

    final where = <String>[];
    final args = <Object?>[];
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
    return _searchIndexed(trimmed, where: where, extraArgs: args);
  }

  Future<List<ScreenshotItem>> _searchIndexed(
    String rawQuery, {
    List<String> where = const [],
    List<Object?> extraArgs = const [],
  }) async {
    final ftsQuery = buildFtsMatchQuery(rawQuery);
    if (ftsQuery.isEmpty) return [];
    final db = await database;
    final kind = await _ftsKind(db);

    if (kind == FtsKind.fts5) {
      final whereClause =
          where.isEmpty ? '' : ' AND ${where.join(' AND ')}';
      final maps = await db.rawQuery('''
        SELECT s.*,
          bm25(screenshots_fts, $_fts5Weights) AS search_rank,
          snippet(
            screenshots_fts, -1, char(1), char(2), ' … ', 20
          ) AS search_snippet
        FROM screenshots s
        JOIN screenshots_fts f ON f.rowid = s.rowid
        WHERE screenshots_fts MATCH ?$whereClause
        ORDER BY search_rank ASC, s.created_at DESC
      ''', [ftsQuery, ...extraArgs]);

      final tokens = SearchText.tokenize(rawQuery);
      return maps.map((map) {
        final item = ScreenshotItem.fromMap(map);
        final sqlSnippet = SearchText.compact(item.searchSnippet);
        final snippet = sqlSnippet.isNotEmpty
            ? sqlSnippet
            : SearchRanker.snippetFor(item, tokens);
        return item.copyWith(
          searchSnippet: snippet,
          searchRank: -item.searchRank,
        );
      }).toList();
    }

    // FTS4 fallback: MATCH narrows candidates, then pure-Dart weighted BM25
    // and snippet extraction keep ranking/behavior identical on Android 10.
    final whereClause = where.isEmpty ? '' : ' AND ${where.join(' AND ')}';
    final maps = await db.rawQuery('''
      SELECT s.* FROM screenshots s
      JOIN screenshots_fts f ON s.asset_id = f.asset_id
      WHERE screenshots_fts MATCH ?$whereClause
    ''', [ftsQuery, ...extraArgs]);
    final items = maps.map(ScreenshotItem.fromMap).toList();
    return SearchRanker.rank(items, rawQuery);
  }

  /// Distinct indexed tokens (including tags and entity values) used by the
  /// pure-Dart "Did you mean?" suggestion pass. Only runs after a zero-result
  /// search, so a full scan here is acceptable and stays fully offline.
  Future<Set<String>> getIndexedTokens() async {
    final db = await database;
    final maps = await db.rawQuery('''
      SELECT tags, note, source_app, extracted_text, qr_payload, entities_json
      FROM screenshots
    ''');
    final tokens = <String>{};
    for (final map in maps) {
      for (final column in const [
        'tags',
        'note',
        'source_app',
        'extracted_text',
        'qr_payload',
      ]) {
        tokens.addAll(SearchText.tokenize(map[column]?.toString() ?? ''));
      }
      final entitiesJson = map['entities_json']?.toString() ?? '';
      if (entitiesJson.isNotEmpty) {
        try {
          final decoded = jsonDecode(entitiesJson);
          if (decoded is List) {
            for (final entity in decoded) {
              if (entity is Map) {
                tokens.addAll(
                  SearchText.tokenize(entity['value']?.toString() ?? ''),
                );
              }
            }
          }
        } catch (_) {
          // Ignore corrupt entity JSON for suggestion candidates.
        }
      }
    }
    return tokens;
  }

  /// Returns a corrected query when an indexed token is within two edits of
  /// one of the query's words; otherwise null.
  Future<String?> suggestSearchCorrection(String query) async {
    if (query.trim().isEmpty) return null;
    final tokens = await getIndexedTokens();
    return SearchSuggestion.suggest(query, tokens);
  }

  /// Insert a new saved search.
  Future<int> insertSavedSearch({
    required String name,
    required String query,
    required Map<String, dynamic> filters,
    required String sortOrder,
    required int gridColumns,
  }) async {
    final db = await database;
    final now = DateTime.now().millisecondsSinceEpoch;
    final filtersJson = jsonEncode(filters);
    return await db.insert('saved_searches', {
      'name': name,
      'query': query,
      'filters_json': filtersJson,
      'sort_order': sortOrder,
      'grid_columns': gridColumns,
      'created_at': now,
    });
  }

  /// Get all saved searches with live match counts.
  Future<List<SavedSearch>> getSavedSearches() async {
    final db = await database;
    final maps = await db.query(
      'saved_searches',
      orderBy: 'created_at DESC',
    );
    final searches = maps.map(SavedSearch.fromMap).toList();

    // Evaluate count for each saved search
    for (final search in searches) {
      search.matchCount = await _evaluateSavedSearchCount(search);
    }
    return searches;
  }

  /// Rename a saved search.
  Future<void> renameSavedSearch(int id, String newName) async {
    final db = await database;
    await db.rawUpdate(
      'UPDATE saved_searches SET name = ? WHERE id = ?',
      [newName, id],
    );
  }

  /// Delete a saved search.
  Future<void> deleteSavedSearch(int id) async {
    final db = await database;
    await db.rawDelete('DELETE FROM saved_searches WHERE id = ?', [id]);
  }

  /// Internal: evaluates match count for a saved search.
  Future<int> _evaluateSavedSearchCount(SavedSearch search) async {
    // Build where clause from filters
    final where = <String>[];
    final args = <Object?>[];

    final filters = search.filters;
    final db = await database;

    if (filters['hasLink'] == true) {
      where.add('has_links = 1');
    }
    if (filters['hasNote'] == true) {
      where.add('note != ?');
      args.add('');
    }
    if (filters['hasQr'] == true) {
      where.add('qr_payload != ?');
      args.add('');
    }
    if (filters['thisWeek'] == true) {
      where.add('created_at >= ?');
      args.add(DateTime.now().subtract(const Duration(days: 7)).millisecondsSinceEpoch);
    }
    if (filters['untagged'] == true) {
      where.add("(tags = '[]' OR tags = '' OR tags IS NULL)");
    }
    if (filters['dominantColor'] != null) {
      where.add('dominant_color = ?');
      args.add(filters['dominantColor']);
    }
    if (filters['isDarkTheme'] != null) {
      where.add('is_dark_theme = ?');
      args.add(filters['isDarkTheme'] ? 1 : 0);
    }
    if (filters['smartCategory'] != null && filters['smartCategory'] != 'All') {
      where.add('smart_category = ?');
      args.add(filters['smartCategory']);
    }
    if (filters['deviceType'] != null && filters['deviceType'] != 'All') {
      where.add('device_type = ?');
      args.add(filters['deviceType']);
    }
    if (filters['sourceApp'] != null && filters['sourceApp'] != 'All') {
      where.add('source_app = ?');
      args.add(filters['sourceApp']);
    }

    final whereClause = where.isEmpty ? '' : 'WHERE ${where.join(' AND ')}';
    final result = await db.rawQuery(
      'SELECT COUNT(*) as count FROM screenshots $whereClause',
      args,
    );
    return Sqflite.firstIntValue(result) ?? 0;
  }

  /// Update expires_at for a screenshot.
  Future<void> updateExpiry(String assetId, int? expiresAt) async {
    final db = await database;
    await db.rawUpdate(
      'UPDATE screenshots SET expires_at = ? WHERE asset_id = ?',
      [expiresAt, assetId],
    );
  }

  /// Get all expired screenshots (expires_at != null and < now).
  Future<List<ScreenshotItem>> getExpiredScreenshots() async {
    final db = await database;
    final now = DateTime.now().millisecondsSinceEpoch;
    final maps = await db.query(
      'screenshots',
      where: 'expires_at IS NOT NULL AND expires_at < ?',
      whereArgs: [now],
      orderBy: 'expires_at ASC',
    );
    return maps.map(ScreenshotItem.fromMap).toList();
  }

  /// Get count of expired screenshots.
  Future<int> getExpiredCount() async {
    final db = await database;
    final now = DateTime.now().millisecondsSinceEpoch;
    final result = await db.rawQuery(
      'SELECT COUNT(*) as count FROM screenshots WHERE expires_at IS NOT NULL AND expires_at < ?',
      [now],
    );
    return Sqflite.firstIntValue(result) ?? 0;
  }

  /// Delete expired screenshots (both files and DB rows).
  /// Returns the number of deleted rows.
  Future<int> deleteExpiredScreenshots() async {
    final db = await database;

    // First get the expired items to delete their files
    final expired = await getExpiredScreenshots();
    if (expired.isEmpty) return 0;

    final assetIds = expired.map((e) => e.assetId).toList();

    // Delete from database
    await _deleteScreenshotsInChunks(db, assetIds);

    return assetIds.length;
  }

  /// Search screenshots with quick filters and visual filters combined with FTS.
  Future<List<ScreenshotItem>> searchScreenshotsWithFilters({
    required String query,
    bool hasLink = false,
    bool hasNote = false,
    bool hasQr = false,
    bool thisWeek = false,
    bool untagged = false,
    String? dominantColor,
    bool? isDarkTheme,
    String? smartCategory,
    String? deviceType,
    String? sourceApp,
    bool hasLinks = false,
    bool recentOnly = false,
  }) async {
    final trimmed = query.trim();

    final where = <String>[];
    final args = <Object?>[];

    if (hasLink) where.add('has_links = 1');
    if (hasNote) {
      where.add('note != ?');
      args.add('');
    }
    if (hasQr) {
      where.add('qr_payload != ?');
      args.add('');
    }
    if (thisWeek) {
      where.add('created_at >= ?');
      args.add(DateTime.now().subtract(const Duration(days: 7)).millisecondsSinceEpoch);
    }
    if (untagged) {
      where.add("(tags = '[]' OR tags = '' OR tags IS NULL)");
    }
    if (dominantColor != null) {
      where.add('dominant_color = ?');
      args.add(dominantColor);
    }
    if (isDarkTheme != null) {
      where.add('is_dark_theme = ?');
      args.add(isDarkTheme ? 1 : 0);
    }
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
    if (hasLinks) where.add('has_links = 1');
    if (recentOnly) {
      where.add('created_at >= ?');
      args.add(DateTime.now().subtract(const Duration(days: 7)).millisecondsSinceEpoch);
    }

    if (trimmed.isEmpty) {
      final whereClause = where.isEmpty ? '' : 'WHERE ${where.join(' AND ')}';
      final maps = await database.then((db) => db.rawQuery('''
        SELECT * FROM screenshots
        $whereClause
        ORDER BY created_at DESC
      ''', args));
      return maps.map(ScreenshotItem.fromMap).toList();
    }

    // FTS search with additional filters
    final ftsQuery = buildFtsMatchQuery(trimmed);
    if (ftsQuery.isEmpty) return [];

    final db = await database;
    final kind = await _ftsKind(db);

    if (kind == FtsKind.fts5) {
      final whereClause = where.isEmpty ? '' : ' AND ${where.join(' AND ')}';
      final maps = await db.rawQuery('''
        SELECT s.*,
          bm25(screenshots_fts, $_fts5Weights) AS search_rank,
          snippet(
            screenshots_fts, -1, char(1), char(2), ' … ', 20
          ) AS search_snippet
        FROM screenshots s
        JOIN screenshots_fts f ON f.rowid = s.rowid
        WHERE screenshots_fts MATCH ?$whereClause
        ORDER BY search_rank ASC, s.created_at DESC
      ''', [ftsQuery, ...args]);

      final tokens = SearchText.tokenize(trimmed);
      return maps.map((map) {
        final item = ScreenshotItem.fromMap(map);
        final sqlSnippet = SearchText.compact(item.searchSnippet);
        final snippet = sqlSnippet.isNotEmpty
            ? sqlSnippet
            : SearchRanker.snippetFor(item, tokens);
        return item.copyWith(
          searchSnippet: snippet,
          searchRank: -item.searchRank,
        );
      }).toList();
    }

    // FTS4 fallback
    final whereClause = where.isEmpty ? '' : ' AND ${where.join(' AND ')}';
    final maps = await db.rawQuery('''
      SELECT s.* FROM screenshots s
      JOIN screenshots_fts f ON s.asset_id = f.asset_id
      WHERE screenshots_fts MATCH ?$whereClause
    ''', [ftsQuery, ...args]);
    final items = maps.map(ScreenshotItem.fromMap).toList();
    return SearchRanker.rank(items, trimmed);
  }
}
