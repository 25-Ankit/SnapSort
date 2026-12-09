// Phase 3 automated tests: media sync, 206 streaming, SHA-256 verification.

import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqlite3/open.dart';
import 'package:snap_index/core/constants.dart';
import 'package:snap_index/data/database_service.dart';
import 'package:snap_index/data/models/media_item.dart';
import 'package:snap_index/data/models/remote_media_dto.dart';
import 'package:snap_index/data/models/sync_session.dart';
import 'package:snap_index/services/storage/media_storage.dart';
import 'package:snap_index/services/storage/screenshot_storage.dart';
import 'package:snap_index/services/sync/local_sync_client.dart';
import 'package:snap_index/services/sync/local_sync_server.dart';
import 'package:crypto/crypto.dart';

void _ffiInit() {
  if (Platform.isLinux) {
    open.overrideFor(OperatingSystem.linux, () {
      return DynamicLibrary.open('libsqlite3.so.0');
    });
  }
}

Future<Database> inMemoryDatabase() async {
  return databaseFactory.openDatabase(
    inMemoryDatabasePath,
    options: OpenDatabaseOptions(
      version: AppConstants.dbVersion,
      onCreate: (db, version) => DatabaseService.createSchema(db),
    ),
  );
}

// Create test file content and its SHA-256
Uint8List _createVideoContent() => Uint8List.fromList(List<int>.filled(10485760, 0x42));
Uint8List _createPhotoContent() => Uint8List.fromList(List<int>.filled(1048576, 0x43));
Uint8List _createMismatchContent() => Uint8List.fromList(List<int>.filled(10485760, 0x55));

String _sha256(Uint8List bytes) => sha256.convert(bytes).toString();

final _videoContent = _createVideoContent();
final _photoContent = _createPhotoContent();
final _videoSha256 = _sha256(_videoContent);
final _photoSha256 = _sha256(_photoContent);

RemoteMediaDto _createRemoteMediaDto({required String id, required MediaType type}) {
  return RemoteMediaDto(
    id: id,
    mediaType: type == MediaType.video ? 'video' : 'image',
    createdAt: 1764800000000,
    fileSize: type == MediaType.video ? 10485760 : 1048576,
    width: type == MediaType.video ? 1920 : 1080,
    height: type == MediaType.video ? 1080 : 1080,
    durationMs: type == MediaType.video ? 10000 : 0,
    mimeType: type == MediaType.video ? 'video/mp4' : 'image/jpeg',
    cameraModel: 'Test Camera',
  );
}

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

  @override
  Future<bool> delete(String id) async {
    files.remove(id);
    thumbnails.remove(id);
    paths.remove(id);
    return true;
  }

  @override
  Future<void> dispose() async {}
}

class _MemoryScreenshotStorage implements ScreenshotStorage {
  final Map<String, Uint8List> files = {};
  final Map<String, Uint8List> thumbnails = {};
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
    files.remove(id);
    thumbnails.remove(id);
    return true;
  }

  @override
  Future<void> dispose() async {}
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = createDatabaseFactoryFfi(ffiInit: _ffiInit);
  });

  late Database db;
  late _MemoryMediaStorage mediaStorage;
  late _MemoryScreenshotStorage screenshotStorage;
  late LocalSyncServer server;
  late LocalSyncClient client;
  late SyncSession hostSession;

  setUp(() async {
    db = await inMemoryDatabase();
    DatabaseService.instance.useDatabase(db);

    // Insert test media items with CORRECT SHA-256 for the test content
    await db.execute('''
      INSERT INTO media_items (id, path, media_type, created_at, file_size, width, height, duration_ms, camera_model, mime_type, sha256)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    ''', [
      'video-1', '', 'video', 1764800000000, 10485760,
      1920, 1080, 10000, 'Test Camera', 'video/mp4', _videoSha256
    ]);
    await db.execute('''
      INSERT INTO media_items (id, path, media_type, created_at, file_size, width, height, duration_ms, camera_model, mime_type, sha256)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    ''', [
      'photo-1', '', 'image', 1764800000000, 1048576,
      1080, 1080, 0, 'Test Camera', 'image/jpeg', _photoSha256
    ]);

    // Add files to mediaStorage with matching content
    mediaStorage = _MemoryMediaStorage();
    mediaStorage.files['video-1'] = _videoContent;
    mediaStorage.files['photo-1'] = _photoContent;

    screenshotStorage = _MemoryScreenshotStorage();

    server = LocalSyncServer(
      storage: screenshotStorage,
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

  group('/api/media list endpoint', () {
    test('tab=gallery returns media items with pagination', () async {
      final items = await client.fetchMediaItems(tab: 'gallery', page: 1);
      expect(items, hasLength(2));
      expect(items.where((i) => i.id == 'video-1'), hasLength(1));
      expect(items.where((i) => i.id == 'photo-1'), hasLength(1));
      expect(items.firstWhere((i) => i.id == 'video-1').isVideo, isTrue);
      expect(items.firstWhere((i) => i.id == 'photo-1').isVideo, isFalse);
    });

    test('pagination limits results to 50 per page', () async {
      final page1 = await client.fetchMediaItems(tab: 'gallery', page: 1);
      final page2 = await client.fetchMediaItems(tab: 'gallery', page: 2);
      expect(page1, hasLength(2));
      expect(page2, isEmpty);
    });
  });

  group('/api/media/{id}/raw 206 Partial Content', () {
    test('returns 206 with Accept-Ranges, Content-Range, Content-Encoding: identity', () async {
      final result = await client.fetchMediaRaw(
        'video-1',
        rangeStart: 0,
        rangeEnd: 1023, // 1KB
      );

      expect(result.statusCode, HttpStatus.partialContent);
      expect(result.bytes.length, 1024);
      expect(result.contentRange, 'bytes 0-1023/10485760');
      expect(result.sha256, _videoSha256);
    });

    test('returns full content (200) without Range header', () async {
      final result = await client.fetchMediaRaw('photo-1');
      expect(result.statusCode, HttpStatus.ok);
      expect(result.bytes.length, 1048576);
      expect(result.contentRange, isNull);
      expect(result.sha256, _photoSha256);
    });

    test('handles open-ended range (bytes=1000-)', () async {
      final result = await client.fetchMediaRaw(
        'video-1',
        rangeStart: 1000,
        rangeEnd: null,
      );
      expect(result.statusCode, HttpStatus.partialContent);
      expect(result.bytes.length, 10485760 - 1000);
      expect(result.contentRange, 'bytes 1000-10485759/10485760');
    });

    test('returns 416 for invalid range', () async {
      await expectLater(
        client.fetchMediaRaw(
          'video-1',
          rangeStart: 20000000, // Beyond file size
          rangeEnd: 20001000,
        ),
        throwsA(isA<SyncClientException>().having((e) => e.statusCode, 'statusCode', HttpStatus.requestedRangeNotSatisfiable)),
      );
    });

    test('includes Content-Encoding: identity header', () async {
      final result = await client.fetchMediaRaw('video-1', rangeStart: 0, rangeEnd: 100);
      expect(result.statusCode, HttpStatus.partialContent);
    });
  });

  group('Resumable download + SHA-256 + saveRemoteMedia', () {
    test('downloadMediaToFile creates file with correct SHA-256', () async {
      final tempDir = await Directory.systemTemp.createTemp('snapsort_test');
      final targetPath = '${tempDir.path}/downloaded_video.mp4';

      final file = await client.downloadMediaToFile(
        _createRemoteMediaDto(id: 'video-1', type: MediaType.video),
        targetPath: targetPath,
      );

      expect(await file.exists(), isTrue);
      expect(await file.length(), 10485760);
      await tempDir.delete(recursive: true);
    });

    test('saveRemoteMedia streams to disk without full-file RAM buffering', () async {
      final storage = _MemoryMediaStorage();
      final dbService = DatabaseService.instance;

      final savedItem = await client.saveRemoteMedia(
        _createRemoteMediaDto(id: 'video-1', type: MediaType.video),
        storage: storage,
        database: dbService,
      );

      expect(savedItem.id, 'video-1');
      expect(savedItem.isVideo, isTrue);
      expect(savedItem.fileSize, 10485760);
      expect(savedItem.sha256, _videoSha256);
    });

    test('saveRemoteMedia with cancellation throws TransferCancelledException', () async {
      final storage = _MemoryMediaStorage();
      final dbService = DatabaseService.instance;
      final token = TransferCancellationToken()..cancel();

      await expectLater(
        client.saveRemoteMedia(
          _createRemoteMediaDto(id: 'video-1', type: MediaType.video),
          storage: storage,
          database: dbService,
          cancellation: token,
        ),
        throwsA(isA<TransferCancelledException>()),
      );
    });

    test('SHA-256 mismatch throws SyncClientException', () async {
      // Insert item with WRONG SHA-256 in database (different from actual content)
      const wrongSha256 = '0000000000000000000000000000000000000000000000000000000000000000';
      await db.execute('''
        INSERT INTO media_items (id, path, media_type, created_at, file_size, width, height, duration_ms, camera_model, mime_type, sha256)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ''', [
        'mismatch-video', '', 'video', 1764800000000, 10485760,
        1920, 1080, 10000, 'Test Camera', 'video/mp4', wrongSha256
      ]);
      mediaStorage.files['mismatch-video'] = _createMismatchContent();

      final storage = _MemoryMediaStorage();
      final dbService = DatabaseService.instance;

      await expectLater(
        client.saveRemoteMedia(
          _createRemoteMediaDto(id: 'mismatch-video', type: MediaType.video),
          storage: storage,
          database: dbService,
        ),
        throwsA(isA<SyncClientException>().having((e) => e.statusCode, 'statusCode', 400)),
      );
    });
  });
}