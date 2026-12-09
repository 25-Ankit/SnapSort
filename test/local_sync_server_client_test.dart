// End-to-end LocalSyncServer <-> LocalSyncClient over 127.0.0.1.

import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqlite3/open.dart';
import 'package:snap_index/core/constants.dart';
import 'package:snap_index/data/database_service.dart';
import 'package:snap_index/data/models/screenshot_item.dart';
import 'package:snap_index/data/models/sync_session.dart';
import 'package:snap_index/services/storage/media_storage.dart';
import 'package:snap_index/services/storage/screenshot_storage.dart';
import 'package:snap_index/services/sync/local_sync_client.dart';
import 'package:snap_index/services/sync/local_sync_server.dart';

void _ffiInit() {
  if (Platform.isLinux) {
    open.overrideFor(OperatingSystem.linux, () {
      return DynamicLibrary.open('libsqlite3.so.0');
    });
  }
}

class _MemoryStorage implements ScreenshotStorage {
  final Map<String, Uint8List> files = {};
  final Map<String, Uint8List> thumbnails = {};
  final Set<String> failDeletes = {};
  int _nextImport = 0;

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
  Future<List<StorageScreenshot>> listScreenshots() async => const [];

  @override
  Future<Uint8List?> loadThumbnail(String id, {int size = 300}) async =>
      thumbnails[id] ?? files[id];

  @override
  Future<Uint8List?> loadFileBytes(String id) async => files[id];

  @override
  Future<String?> getFilePath(String id) async => null;

  @override
  Future<StorageScreenshot?> importImage(
    Uint8List bytes, {
    required String fileName,
    String? title,
  }) async {
    final id = 'imported-${_nextImport++}';
    files[id] = bytes;
    thumbnails[id] = bytes;
    return StorageScreenshot(
      id: id,
      filePath: '/memory/$id/$fileName',
      createdAt: DateTime.now(),
      width: 1080,
      height: 1920,
    );
  }

  @override
  Future<bool> delete(String id) async {
    if (failDeletes.contains(id)) return false;
    files.remove(id);
    thumbnails.remove(id);
    return true;
  }

  @override
  Future<void> dispose() async {}
}

Uint8List _jpeg(int seed) {
  return Uint8List.fromList([0xFF, 0xD8, 0xFF, seed, 0xFF, 0xD9]);
}

/// In-memory MediaStorage used by the Phase 3 /api/media endpoints.
class _MemoryMediaStorage implements MediaStorage {
  final Map<String, Uint8List> files = {};
  final Map<String, Uint8List> thumbnails = {};
  final Map<String, String> paths = {};
  int _nextImport = 0;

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
  Future<List<StorageMedia>> listMedia() async => const [];

  @override
  Future<Uint8List?> loadThumbnail(String id, {int size = 300}) async =>
      thumbnails[id] ?? files[id];

  @override
  Future<Uint8List?> loadFileBytes(String id) async => files[id];

  @override
  Future<String?> getFilePath(String id) async => paths[id];

  @override
  Future<StorageMedia?> importMedia(
    Uint8List bytes, {
    required String fileName,
    String? title,
    bool isVideo = false,
  }) async {
    final id = 'media-${_nextImport++}';
    files[id] = bytes;
    thumbnails[id] = bytes;
    paths[id] = '/memory/$id/$fileName';
    return StorageMedia(
      id: id,
      filePath: paths[id]!,
      isVideo: isVideo,
      createdAt: DateTime.now(),
      fileSize: bytes.length,
      width: 1080,
      height: 1920,
      durationMs: isVideo ? 1000 : 0,
      mimeType: isVideo ? 'video/mp4' : 'image/jpeg',
    );
  }

  @override
  Future<bool> delete(String id) async {
    files.remove(id);
    thumbnails.remove(id);
    paths.remove(id);
    return true;
  }

  @override
  Future<void> dispose() async {}

  @override
  Future<StorageMedia?> importMediaFromFile(
    File sourceFile, {
    required String fileName,
    String? title,
    bool isVideo = false,
  }) async {
    final id = 'media-${_nextImport++}';
    final bytes = await sourceFile.readAsBytes();
    files[id] = bytes;
    thumbnails[id] = bytes;
    paths[id] = '/memory/$id/$fileName';
    return StorageMedia(
      id: id,
      filePath: paths[id]!,
      isVideo: isVideo,
      createdAt: DateTime.now(),
      fileSize: bytes.length,
      width: 1080,
      height: 1920,
      durationMs: isVideo ? 1000 : 0,
      mimeType: isVideo ? 'video/mp4' : 'image/jpeg',
    );
  }
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = createDatabaseFactoryFfi(ffiInit: _ffiInit);
  });

  late Database db;
  late _MemoryStorage storage;
  late _MemoryMediaStorage mediaStorage;
  late LocalSyncServer server;
  late LocalSyncClient client;
  late SyncSession hostSession;

  final now = DateTime.now().millisecondsSinceEpoch;
  final items = [
    ScreenshotItem(
      assetId: 'remote-a',
      filePath: '/remote/a.png',
      createdAt: now,
      width: 1080,
      height: 1920,
      sourceApp: 'Chrome',
      deviceType: 'Mobile',
      smartCategory: 'Receipts',
      extractedText: 'invoice total paid',
      detectedUrls: const ['https://example.com'],
      hasLinks: true,
      indexedAt: now,
    ),
    ScreenshotItem(
      assetId: 'remote-b',
      createdAt: now - 1000,
      width: 1080,
      height: 1920,
      sourceApp: 'WhatsApp',
      deviceType: 'Mobile',
      smartCategory: 'OTPs & Codes',
      extractedText: 'your otp verification code is 1234',
      detectedUrls: const [],
      hasLinks: false,
      indexedAt: now,
    ),
    ScreenshotItem(
      assetId: 'remote-c',
      createdAt: now - 2000,
      width: 1920,
      height: 1080,
      sourceApp: 'Chrome',
      deviceType: 'Desktop',
      smartCategory: 'Code & Links',
      extractedText: 'github.com exception stack trace',
      detectedUrls: const ['https://github.com'],
      hasLinks: true,
      indexedAt: now,
    ),
  ];

  setUp(() async {
    db = await databaseFactory.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: AppConstants.dbVersion,
        onCreate: (db, version) => DatabaseService.createSchema(db),
      ),
    );
    DatabaseService.instance.useDatabase(db);
    await DatabaseService.instance.upsertScreenshots(items);

    storage = _MemoryStorage();
    for (var i = 0; i < items.length; i++) {
      storage.files[items[i].assetId] = _jpeg(i + 1);
      storage.thumbnails[items[i].assetId] = _jpeg(20 + i);
    }

    mediaStorage = _MemoryMediaStorage();

    server = LocalSyncServer(
      storage: storage,
      mediaStorage: mediaStorage,
      database: DatabaseService.instance,
      deviceName: 'Test Host',
      platform: 'linux',
    );
    hostSession = await server.start(bindAddress: InternetAddress.loopbackIPv4);

    client = LocalSyncClient(
      session: SyncSession(
        device: 'Test Client',
        platform: 'linux',
        ip: '127.0.0.1',
        port: hostSession.port,
        token: hostSession.token,
      ),
    );
  });

  tearDown(() async {
    client.close();
    await server.close(force: true);
    await db.close();
  });

  test('rejects a missing or wrong bearer token with 401', () async {
    final badClient = LocalSyncClient(
      session: SyncSession(
        device: 'Test Client',
        platform: 'linux',
        ip: '127.0.0.1',
        port: hostSession.port,
        token: '0' * 64,
      ),
    );
    addTearDown(badClient.close);

    await expectLater(
      badClient.ping(),
      throwsA(
        isA<SyncClientException>()
            .having((error) => error.statusCode, 'statusCode', 401),
      ),
    );
  });

  test('ping returns device identity and indexed count', () async {
    final pong = await client.ping();
    expect(pong['ok'], isTrue);
    expect(pong['device'], 'Test Host');
    expect(pong['count'], 3);
  });

  test('screenshots list supports search, filters, and paging', () async {
    final all = await client.fetchScreenshots();
    expect(all.map((item) => item.assetId), ['remote-a', 'remote-b', 'remote-c']);

    final searched = await client.fetchScreenshots(query: 'invoice');
    expect(searched.map((item) => item.assetId), ['remote-a']);

    final category = await client.fetchScreenshots(category: 'OTPs & Codes');
    expect(category.map((item) => item.assetId), ['remote-b']);

    final byApp = await client.fetchScreenshots(app: 'Chrome');
    expect(byApp.map((item) => item.assetId), ['remote-a', 'remote-c']);

    final page = await client.fetchScreenshots(limit: 1, offset: 1);
    expect(page.map((item) => item.assetId), ['remote-b']);
  });

  test('thumbnail and full file are streamed from storage', () async {
    final thumb = await client.fetchThumbnail('remote-a', size: 120);
    expect(thumb, storage.thumbnails['remote-a']);

    final file = await client.fetchFile('remote-a');
    expect(file, storage.files['remote-a']);
  });

  test('fetchFile reports byte progress and honors cancellation', () async {
    final bytes = storage.files['remote-a']!;
    final updates = <List<int>>[];

    final fetched = await client.fetchFile(
      'remote-a',
      onProgress: (received, total) => updates.add([received, total]),
    );

    expect(fetched, bytes);
    expect(updates, isNotEmpty);
    expect(updates.last[0], bytes.length);
    expect(updates.last[1], bytes.length);

    final cancelled = TransferCancellationToken()..cancel();
    await expectLater(
      client.fetchFile('remote-a', cancellation: cancelled),
      throwsA(isA<TransferCancelledException>()),
    );
  });

  test('push reports upload progress and honors cancellation', () async {
    final pushed = ScreenshotItem(
      assetId: 'upload-progress-item',
      filePath: '/client/upload.png',
      createdAt: now + 7000,
      width: 1600,
      height: 1200,
      sourceApp: 'Telegram',
      deviceType: 'Desktop',
      smartCategory: 'General',
      extractedText: '',
      detectedUrls: const [],
      hasLinks: false,
      indexedAt: now,
    );
    final large = Uint8List.fromList([
      0xFF,
      0xD8,
      0xFF,
      ...List<int>.filled(400 * 1024, 7),
      0xFF,
      0xD9,
    ]);

    final updates = <int>[];
    await client.pushScreenshot(
      pushed,
      large,
      onProgress: updates.add,
    );
    expect(updates, isNotEmpty);
    expect(updates.last, greaterThan(large.length));

    final cancelled = TransferCancellationToken()..cancel();
    await expectLater(
      client.pushScreenshot(pushed, large, cancellation: cancelled),
      throwsA(isA<TransferCancelledException>()),
    );
  });

  test('push imports the uploaded image and metadata on the host', () async {    final pushed = ScreenshotItem(
      assetId: 'client-item',
      filePath: '/client/item.png',
      createdAt: now + 5000,
      width: 800,
      height: 600,
      sourceApp: 'Telegram',
      deviceType: 'Desktop',
      smartCategory: 'General',
      extractedText: 'pushed receipt text',
      detectedUrls: const [],
      hasLinks: false,
      tags: const ['pushed'],
      note: 'from client',
      indexedAt: now,
    );

    final newId = await client.pushScreenshot(pushed, _jpeg(99));
    expect(newId, isNotEmpty);
    expect(storage.files[newId], _jpeg(99));

    final stored = await DatabaseService.instance.getScreenshotById(newId);
    expect(stored, isNotNull);
    expect(stored!.extractedText, 'pushed receipt text');
    expect(stored.sourceApp, 'Telegram');
    expect(stored.tags, ['pushed']);
    expect(stored.note, 'from client');

    final listed = await client.fetchScreenshots();
    expect(listed.map((item) => item.assetId), contains(newId));
    expect(await DatabaseService.instance.getCount(), 4);
  });

  test('delete removes the remote row and file', () async {
    expect(await client.deleteRemoteScreenshot('remote-a'), isTrue);
    expect(await DatabaseService.instance.getScreenshotById('remote-a'), isNull);
    expect(storage.files.containsKey('remote-a'), isFalse);
  });

  test('delete reports 409 when the OS delete prompt is cancelled', () async {
    storage.failDeletes.add('remote-b');
    expect(await client.deleteRemoteScreenshot('remote-b'), isFalse);
    expect(
      await DatabaseService.instance.getScreenshotById('remote-b'),
      isNotNull,
    );
  });

  test('closing the server wipes the in-memory token immediately', () async {
    await server.close(force: true);
    expect(server.token, isNull);
    expect(server.session, isNull);
    expect(server.isRunning, isFalse);
  });
}
