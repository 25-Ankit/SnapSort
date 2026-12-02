// Integration tests for IndexingService classification and v2 backfill.

import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:snap_index/core/constants.dart';
import 'package:snap_index/data/database_service.dart';
import 'package:snap_index/data/models/screenshot_item.dart';
import 'package:snap_index/services/indexing_service.dart';
import 'package:snap_index/services/ocr/ocr_engine.dart';
import 'package:snap_index/services/storage/screenshot_storage.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqlite3/open.dart';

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
  Future<bool> delete(String id) async => false;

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

  const path = '/sdcard/Screenshots/Screenshot_20260101-120000_Chrome.png';

  test('newly indexed screenshots get RuleEngine classification', () async {
    final storage = _FakeStorage([
      StorageScreenshot(
        id: path,
        filePath: path,
        createdAt: DateTime(2026, 1, 1, 12),
        width: 1080,
        height: 2400,
      ),
    ]);
    final indexing = IndexingService(
      storage,
      ocr: _FakeOcr('Your OTP is 482913'),
    );

    await indexing.runIndexing();

    final rows = await service.getAllScreenshots();
    expect(rows, hasLength(1));
    final item = rows.single;
    expect(item.sourceApp, 'Chrome');
    expect(item.deviceType, 'Mobile');
    expect(item.smartCategory, 'OTPs & Codes');
    expect(item.extractedText, 'Your OTP is 482913');
    expect(item.detectedUrls, isEmpty);
  });

  test('v2 default metadata is backfilled without re-running OCR', () async {
    final created = DateTime(2026, 1, 1, 12).millisecondsSinceEpoch;
    await service.upsertScreenshot(
      ScreenshotItem(
        assetId: path,
        createdAt: created,
        extractedText: 'Invoice total ₹499',
        detectedUrls: const [],
        hasLinks: false,
        indexedAt: created,
      ),
    );

    // The seeded row is exactly what migrateV2ToV3 produces: v2 stored no
    // dimensions/app/category, so it uses the column defaults.
    final before = (await service.getAllScreenshots()).single;
    expect(before.sourceApp, 'Other');
    expect(before.deviceType, 'Mobile');
    expect(before.smartCategory, 'General');
    expect(before.width, 0);

    final storage = _FakeStorage([
      StorageScreenshot(
        id: path,
        filePath: path,
        createdAt: DateTime(2026, 1, 1, 12),
        width: 1080,
        height: 2400,
      ),
    ]);
    final indexing = IndexingService(
      storage,
      ocr: _FakeOcr('should not be used'),
    );

    await indexing.runIndexing();

    final after = (await service.getAllScreenshots()).single;
    expect(after.filePath, path);
    expect(after.width, 1080);
    expect(after.height, 2400);
    expect(after.sourceApp, 'Chrome');
    expect(after.deviceType, 'Mobile');
    expect(after.smartCategory, 'Receipts');
    expect(after.extractedText, 'Invoice total ₹499');
  });
}
