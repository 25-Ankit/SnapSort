// Phase 2 tests: media schema/migration, metadata filters, provider sync,
// duration badges, and the three-tab shell.

import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqlite3/open.dart';
import 'package:snap_index/core/constants.dart';
import 'package:snap_index/data/database_service.dart';
import 'package:snap_index/data/models/media_item.dart';
import 'package:snap_index/services/storage/media_storage.dart';
import 'package:snap_index/services/storage/screenshot_storage.dart';
import 'package:snap_index/state/media_provider.dart';
import 'package:snap_index/ui/screens/main_shell.dart';
import 'package:snap_index/ui/screens/media_screen.dart';
import 'package:snap_index/ui/widgets/media_tile.dart';

void _ffiInit() {
  if (Platform.isLinux) {
    open.overrideFor(OperatingSystem.linux, () {
      return DynamicLibrary.open('libsqlite3.so.0');
    });
  }
}

class _FakeMediaStorage implements MediaStorage {
  _FakeMediaStorage(this.media);

  List<StorageMedia> media;
  final StoragePermissionStatus permission = StoragePermissionStatus.granted;
  int deleteCount = 0;

  @override
  Stream<void> get changes => const Stream<void>.empty();

  @override
  Future<StoragePermissionStatus> checkPermission() async => permission;

  @override
  Future<StoragePermissionStatus> requestPermission() async => permission;

  @override
  Future<bool> openSettings() async => false;

  @override
  Future<List<StorageMedia>> listMedia() async => media;

  @override
  Future<Uint8List?> loadThumbnail(String id, {int size = 300}) async => null;

  @override
  Future<Uint8List?> loadFileBytes(String id) async => null;

  @override
  Future<String?> getFilePath(String id) async => id;

  @override
  Future<StorageMedia?> importMedia(
    Uint8List bytes, {
    required String fileName,
    String? title,
    bool isVideo = false,
  }) async => null;

  @override
  Future<StorageMedia?> importMediaFromFile(
    File sourceFile, {
    required String fileName,
    String? title,
    bool isVideo = false,
  }) async => null;

  @override
  Future<bool> delete(String id) async {
    deleteCount++;
    media = media.where((item) => item.id != id).toList();
    return true;
  }

  @override
  Future<void> dispose() async {}
}

StorageMedia _storageMedia({
  required String id,
  required bool isVideo,
  int createdAt = 1764800000000,
  int fileSize = 1024,
  int width = 1080,
  int height = 1920,
  int durationMs = 0,
  String cameraModel = '',
  String mimeType = '',
}) {
  return StorageMedia(
    id: id,
    filePath: '',
    isVideo: isVideo,
    createdAt: DateTime.fromMillisecondsSinceEpoch(createdAt),
    fileSize: fileSize,
    width: width,
    height: height,
    durationMs: durationMs,
    cameraModel: cameraModel,
    mimeType: mimeType,
  );
}

MediaItem _mediaRow({
  required String id,
  required MediaType type,
  required int createdAt,
  int fileSize = 1024,
  int width = 1080,
  int height = 1920,
  int durationMs = 0,
  String cameraModel = '',
}) {
  return MediaItem(
    id: id,
    mediaType: type,
    createdAt: createdAt,
    fileSize: fileSize,
    width: width,
    height: height,
    durationMs: durationMs,
    cameraModel: cameraModel,
    mimeType: type == MediaType.video ? 'video/mp4' : 'image/jpeg',
  );
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = createDatabaseFactoryFfi(ffiInit: _ffiInit);
  });

  final service = DatabaseService.instance;
  late Database db;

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

  test('v3 -> v4 migration adds a non-destructive media_items table', () async {
    final legacy = await databaseFactory.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: 3,
        onCreate: (db, version) async {
          await db.execute('''
            CREATE TABLE screenshots (
              asset_id TEXT PRIMARY KEY,
              created_at INTEGER NOT NULL
            )
          ''');
        },
      ),
    );
    addTearDown(legacy.close);

    await DatabaseService.migrateV3ToV4(legacy);

    final tables = await legacy.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name",
    );
    expect(
      tables.map((row) => row['name']),
      containsAll(['media_items', 'screenshots']),
    );

    final columns = await legacy.rawQuery('PRAGMA table_info(media_items)');
    expect(
      columns.map((row) => row['name']),
      containsAll([
        'id',
        'path',
        'media_type',
        'created_at',
        'file_size',
        'width',
        'height',
        'duration_ms',
        'camera_model',
        'mime_type',
        'sha256',
      ]),
    );
  });

  test('media queries apply Videos/4K/Large/Camera filters', () async {
    await service.upsertMediaItems([
      _mediaRow(
        id: 'image-4k',
        type: MediaType.image,
        createdAt: 100,
        width: 4000,
        height: 3000,
        cameraModel: 'Canon EOS',
      ),
      _mediaRow(
        id: 'video-large',
        type: MediaType.video,
        createdAt: 200,
        fileSize: AppConstants.mediaLargeFileBytes + 1,
        durationMs: 128000,
      ),
      _mediaRow(
        id: 'video-4k',
        type: MediaType.video,
        createdAt: 300,
        width: 3840,
        height: 2160,
        cameraModel: 'Apple iPhone 15',
      ),
      _mediaRow(
        id: 'image-small',
        type: MediaType.image,
        createdAt: 400,
        width: 640,
        height: 480,
        cameraModel: 'Canon EOS',
      ),
    ]);

    expect(await service.getAllMediaItems(), hasLength(4));

    final videos = await service.searchMediaItems(videosOnly: true);
    expect(videos.map((item) => item.id), ['video-4k', 'video-large']);

    final highRes = await service.searchMediaItems(highResOnly: true);
    expect(highRes.map((item) => item.id), ['video-4k', 'image-4k']);

    final large = await service.searchMediaItems(largeFilesOnly: true);
    expect(large.map((item) => item.id), ['video-large']);

    final canon = await service.searchMediaItems(cameraModel: 'Canon EOS');
    expect(canon.map((item) => item.id), ['image-small', 'image-4k']);

    final combined = await service.searchMediaItems(
      videosOnly: true,
      highResOnly: true,
    );
    expect(combined.map((item) => item.id), ['video-4k']);

    expect(
      await service.getMediaCameraModels(),
      ['Apple iPhone 15', 'Canon EOS'],
    );
  });

  test('provider scans storage, persists metadata, and filters without OCR',
      () async {
    final storage = _FakeMediaStorage([
      _storageMedia(
        id: 'photo-1',
        isVideo: false,
        createdAt: 100,
      ),
      _storageMedia(
        id: 'clip-1',
        isVideo: true,
        createdAt: 200,
        durationMs: 7732000,
        fileSize: AppConstants.mediaLargeFileBytes + 1,
        width: 3840,
        height: 2160,
      ),
    ]);
    final provider = MediaProvider(storage: storage)
      ..useDatabaseForTesting(service);
    addTearDown(provider.dispose);

    await provider.initialize();

    expect(provider.hasPermission, isTrue);
    expect(provider.items, hasLength(2));
    expect(provider.items.first.isVideo, isTrue);
    expect(provider.items.first.durationMs, 7732000);

    await provider.setVideosOnly(true);
    expect(provider.items.map((item) => item.id), ['clip-1']);

    await provider.setLargeFilesOnly(true);
    expect(provider.items.map((item) => item.id), ['clip-1']);

    await provider.clearFilters();
    expect(provider.items, hasLength(2));

    expect(await provider.deleteMedia('clip-1'), isTrue);
    expect(storage.deleteCount, 1);
    expect(provider.items.map((item) => item.id), ['photo-1']);
  });

  testWidgets('video tiles show the bottom-left duration badge',
      (tester) async {
    final provider = MediaProvider(storage: _FakeMediaStorage(const []));
    addTearDown(provider.dispose);
    const item = MediaItem(
      id: 'clip-badge',
      mediaType: MediaType.video,
      createdAt: 1764800000000,
      durationMs: 7732000,
    );

    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: provider,
        child: const MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 220,
              height: 220,
              child: MediaTile(item: item, onTap: _noop),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('video-duration-clip-badge')),
      findsOneWidget,
    );
    expect(find.text('▶ 2:08:52'), findsOneWidget);
  });

  testWidgets('main shell exposes Screenshots, Photos & Videos, and Sync',
      (tester) async {
    final mediaProvider = MediaProvider(
      storage: _FakeMediaStorage([
        _storageMedia(id: 'photo-1', isVideo: false, createdAt: 100),
      ]),
    )..useDatabaseForTesting(service);
    addTearDown(mediaProvider.dispose);

    await tester.runAsync(() async {
      await mediaProvider.initialize();
    });

    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(
          size: ui.Size(420, 900),
          platformBrightness: Brightness.light,
        ),
        child: ChangeNotifierProvider.value(
          value: mediaProvider,
          child: const MaterialApp(home: MainShell(initialIndex: 1)),
        ),
      ),
    );
    await tester.pump();

    expect(find.byKey(const Key('main-bottom-navigation')), findsOneWidget);
    expect(find.text('Screenshots'), findsOneWidget);
    expect(find.text('Photos & Videos'), findsWidgets);
    expect(find.text('Sync'), findsOneWidget);
    expect(find.byType(MediaScreen), findsOneWidget);
  });
}

void _noop() {}
