// The custom sync device name must reach the host session, /ping, and QR data.
//
// Kept in its own pure-Dart suite: `TestWidgetsFlutterBinding` (initialized by
// the widget tests in the other Phase 6 file) stubs all HttpClient calls to
// status 400, which would make this loopback server test impossible.

import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:snap_index/core/constants.dart';
import 'package:snap_index/data/database_service.dart';
import 'package:snap_index/data/models/sync_session.dart';
import 'package:snap_index/services/storage/screenshot_storage.dart';
import 'package:snap_index/services/sync/local_sync_client.dart';
import 'package:snap_index/state/settings_provider.dart';
import 'package:snap_index/state/sync_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqlite3/open.dart';

void _ffiInit() {
  if (Platform.isLinux) {
    open.overrideFor(OperatingSystem.linux, () {
      return DynamicLibrary.open('libsqlite3.so.0');
    });
  }
}

class _FakeStorage extends ScreenshotStorage {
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
  Future<Uint8List?> loadThumbnail(String id, {int size = 300}) async => null;

  @override
  Future<Uint8List?> loadFileBytes(String id) async => null;

  @override
  Future<String?> getFilePath(String id) async => null;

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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = createDatabaseFactoryFfi(ffiInit: _ffiInit);
  });

  late Database db;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    // shared_preferences' mock initializer brings up the test binding, which
    // stubs HttpClient to 400. Restore real loopback networking for this suite.
    HttpOverrides.global = null;
    db = await databaseFactory.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: AppConstants.dbVersion,
        onCreate: (db, version) => DatabaseService.createSchema(db),
      ),
    );
    DatabaseService.instance.useDatabase(db);
  });

  tearDown(() async {
    await db.close();
  });

  test('custom name appears in the host session and /ping', () async {
    final settings = SettingsProvider();
    await settings.load();
    await settings.setCustomDeviceName("Ankit's Phone");

    final sync = SyncProvider(
      storage: _FakeStorage(),
      database: DatabaseService.instance,
      settings: settings,
    );
    final session = await sync.startHosting();
    addTearDown(() async {
      await sync.stopHosting();
      sync.dispose();
    });

    expect(session, isNotNull);
    expect(session!.device, "Ankit's Phone");

    final client = LocalSyncClient(
      session: SyncSession(
        device: 'test-client',
        platform: 'linux',
        ip: '127.0.0.1',
        port: session.port,
        token: session.token,
      ),
    );
    addTearDown(client.close);
    final pong = await client.ping();
    expect(pong['device'], "Ankit's Phone");
  });
}
