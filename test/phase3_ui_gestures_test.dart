// Phase 3 UI fixes: expandable source apps, drawer Has Links, pinch columns.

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
import 'package:shared_preferences/shared_preferences.dart';
import 'package:snap_index/data/database_service.dart';
import 'package:snap_index/data/models/screenshot_item.dart';
import 'package:snap_index/services/storage/screenshot_storage.dart';
import 'package:snap_index/state/screenshot_provider.dart';
import 'package:snap_index/state/settings_provider.dart';
import 'package:snap_index/ui/screens/home_screen.dart';
import 'package:snap_index/ui/widgets/smart_sidebar.dart';

void _ffiInit() {
  if (Platform.isLinux) {
    open.overrideFor(OperatingSystem.linux, () {
      return DynamicLibrary.open('libsqlite3.so.0');
    });
  }
}

class _FakeStorage extends ScreenshotStorage {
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

Future<void> _realAsync(
  WidgetTester tester,
  Future<void> Function() body,
) async {
  await tester.runAsync(() async {
    await body();
    await Future<void>.delayed(const Duration(milliseconds: 100));
  });
  await tester.pump();
}

ScreenshotItem _item({
  required String id,
  required int createdAt,
  String app = 'Chrome',
}) {
  return ScreenshotItem(
    assetId: id,
    createdAt: createdAt,
    width: 1080,
    height: 1920,
    sourceApp: app,
    deviceType: 'Mobile',
    smartCategory: 'General',
    extractedText: 'alpha',
    detectedUrls: const [],
    hasLinks: false,
    indexedAt: createdAt,
  );
}

List<StorageScreenshot> _storageFor(List<ScreenshotItem> items) {
  return items
      .map(
        (item) => StorageScreenshot(
          id: item.assetId,
          filePath: '',
          createdAt: DateTime.fromMillisecondsSinceEpoch(item.createdAt),
          width: item.width,
          height: item.height,
        ),
      )
      .toList();
}

Future<ScreenshotProvider> _prepareProvider(
  WidgetTester tester, {
  required List<ScreenshotItem> items,
  required _FakeStorage storage,
  bool autoIndex = false,
}) async {
  late ScreenshotProvider provider;
  await _realAsync(tester, () async {
    await DatabaseService.instance.upsertScreenshots(items);
    final settings = SettingsProvider();
    await settings.load();
    await settings.setAutoIndexNewScreenshots(autoIndex);
    provider = ScreenshotProvider(storage: storage, settings: settings);
    provider.useDatabaseForTesting(DatabaseService.instance);
    await provider.initialize();
  });
  return provider;
}

Widget _sidebarApp(ScreenshotProvider provider) {
  return MediaQuery(
    data: const MediaQueryData(
      size: ui.Size(360, 800),
      platformBrightness: Brightness.light,
    ),
    child: ChangeNotifierProvider.value(
      value: provider,
      child: const MaterialApp(
        home: Scaffold(body: SmartSidebar()),
      ),
    ),
  );
}

Widget _homeApp(ScreenshotProvider provider) {
  return MediaQuery(
    data: const MediaQueryData(
      size: ui.Size(360, 800),
      platformBrightness: Brightness.light,
    ),
    child: ChangeNotifierProvider.value(
      value: provider,
      child: const MaterialApp(home: HomeScreen()),
    ),
  );
}

int _gridColumns(WidgetTester tester) {
  final grid = tester.widget<SliverGrid>(find.byType(SliverGrid).first);
  final delegate =
      grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
  return delegate.crossAxisCount;
}

void _usePhoneSurface(WidgetTester tester) {
  tester.view.physicalSize = const ui.Size(360, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

void _pinch(
  WidgetTester tester, {
  required double scale,
  bool end = true,
}) {
  final listener = tester.widget<Listener>(
    find.byKey(const Key('gallery-pinch-detector')),
  );
  const mid = Offset(200, 400);
  const initialHalfDistance = 100.0;
  final halfDistance = initialHalfDistance * scale;

  listener.onPointerDown!(
    const PointerDownEvent(pointer: 1, position: Offset(100, 400)),
  );
  listener.onPointerDown!(
    const PointerDownEvent(pointer: 2, position: Offset(300, 400)),
  );
  listener.onPointerMove!(
    PointerMoveEvent(
      pointer: 1,
      position: mid - Offset(halfDistance, 0),
    ),
  );
  listener.onPointerMove!(
    PointerMoveEvent(
      pointer: 2,
      position: mid + Offset(halfDistance, 0),
    ),
  );

  if (end) {
    listener.onPointerUp!(
      const PointerUpEvent(pointer: 1, position: Offset(100, 400)),
    );
    listener.onPointerUp!(
      const PointerUpEvent(pointer: 2, position: Offset(300, 400)),
    );
  }
}

void main() {
  setUpAll(() {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    databaseFactory = createDatabaseFactoryFfi(ffiInit: _ffiInit);
  });

  late Database db;

  setUp(() async {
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

  testWidgets('source apps +N more expands and collapses in place',
      (tester) async {
    _usePhoneSurface(tester);
    final now = DateTime.now().millisecondsSinceEpoch;
    final items = [
      for (var i = 0; i < 15; i++)
        _item(
          id: 'app-$i',
          createdAt: now - i,
          app: 'App ${i.toString().padLeft(2, '0')}',
        ),
    ];
    final storage = _FakeStorage(_storageFor(items));
    final provider = await _prepareProvider(
      tester,
      items: items,
      storage: storage,
    );

    await tester.pumpWidget(_sidebarApp(provider));
    await tester.pumpAndSettle();

    expect(find.text('+5 more'), findsOneWidget);
    expect(find.text('App 14'), findsNothing);

    await tester.ensureVisible(find.text('+5 more'));
    await tester.pump();
    await tester.tap(find.text('+5 more'));
    await tester.pump();

    expect(find.text('Show less'), findsOneWidget);
    expect(find.text('App 14'), findsOneWidget);

    await tester.ensureVisible(find.text('Show less'));
    await tester.pump();
    await tester.tap(find.text('Show less'));
    await tester.pump();

    expect(find.text('+5 more'), findsOneWidget);
    expect(find.text('App 14'), findsNothing);
  });

  testWidgets('drawer Has Links tile toggles the provider filter',
      (tester) async {
    _usePhoneSurface(tester);
    final now = DateTime.now().millisecondsSinceEpoch;
    final items = [_item(id: 'links-item', createdAt: now)];
    final storage = _FakeStorage(_storageFor(items));
    final provider = await _prepareProvider(
      tester,
      items: items,
      storage: storage,
    );

    await tester.pumpWidget(_sidebarApp(provider));
    await tester.pumpAndSettle();

    expect(provider.smartFilter.hasLinks, isFalse);

    await tester.ensureVisible(find.text('Has Links'));
    await tester.pump();
    await tester.tap(find.text('Has Links'));
    await _realAsync(tester, () async {});

    expect(provider.smartFilter.hasLinks, isTrue);
  });

  testWidgets('pinch steps grid columns 2 -> 3 -> 4 -> 5 and back, clamped',
      (tester) async {
    _usePhoneSurface(tester);
    final now = DateTime.now().millisecondsSinceEpoch;
    final items = [
      for (var i = 0; i < 4; i++) _item(id: 'tile-$i', createdAt: now - i),
    ];
    final storage = _FakeStorage(_storageFor(items));
    final provider = await _prepareProvider(
      tester,
      items: items,
      storage: storage,
    );

    await tester.pumpWidget(_homeApp(provider));
    await tester.pumpAndSettle();

    expect(_gridColumns(tester), 2);

    // Pinch in: one step per gesture, 2 -> 3 -> 4, then clamped.
    _pinch(tester, scale: 0.5, end: false);
    await tester.pump();
    expect(_gridColumns(tester), 3);

    // A second move inside the same pinch must not jump again.
    final listener = tester.widget<Listener>(
      find.byKey(const Key('gallery-pinch-detector')),
    );
    listener.onPointerMove!(
      const PointerMoveEvent(pointer: 2, position: Offset(220, 400)),
    );
    await tester.pump();
    expect(_gridColumns(tester), 3);
    listener.onPointerUp!(
      const PointerUpEvent(pointer: 1, position: Offset(100, 400)),
    );
    listener.onPointerUp!(
      const PointerUpEvent(pointer: 2, position: Offset(220, 400)),
    );

    _pinch(tester, scale: 0.5);
    await tester.pump();
    expect(_gridColumns(tester), 4);

    _pinch(tester, scale: 0.5);
    await tester.pump();
    expect(_gridColumns(tester), 5);

    _pinch(tester, scale: 0.5);
    await tester.pump();
    expect(_gridColumns(tester), 5, reason: 'compact max is 5');

    // Pinch out: 5 -> 4 -> 3 -> 2, then clamped.
    _pinch(tester, scale: 1.5);
    await tester.pump();
    expect(_gridColumns(tester), 4);

    _pinch(tester, scale: 1.5);
    await tester.pump();
    expect(_gridColumns(tester), 3);

    _pinch(tester, scale: 1.5);
    await tester.pump();
    expect(_gridColumns(tester), 2);

    _pinch(tester, scale: 1.5);
    await tester.pump();
    expect(_gridColumns(tester), 2, reason: 'compact min is 2');
  });
}
