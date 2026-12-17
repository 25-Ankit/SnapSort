// Phase 1 UI: date headers and the visual 3-column category grid.

import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqlite3/open.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:snap_index/core/constants.dart';
import 'package:snap_index/data/database_service.dart';
import 'package:snap_index/data/models/screenshot_item.dart';
import 'package:snap_index/services/storage/screenshot_storage.dart';
import 'package:snap_index/state/screenshot_provider.dart';
import 'package:snap_index/state/settings_provider.dart';
import 'package:snap_index/ui/screens/categories_screen.dart';
import 'package:snap_index/ui/screens/home_screen.dart';
import 'package:snap_index/ui/widgets/category_card.dart';
import 'package:snap_index/ui/widgets/date_header.dart';

class _ProviderAndSettings {
  _ProviderAndSettings(this.provider, this.settings);
  final ScreenshotProvider provider;
  final SettingsProvider settings;
}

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

List<StorageScreenshot> _storageFor(List<ScreenshotItem> items) {
  return items
      .map(
        (item) => StorageScreenshot(
          id: item.assetId,
          filePath: item.filePath,
          createdAt: DateTime.fromMillisecondsSinceEpoch(item.createdAt),
          width: item.width,
          height: item.height,
        ),
      )
      .toList();
}

ScreenshotItem _item({
  required String id,
  required DateTime createdAt,
  String smartCategory = 'General',
}) {
  return ScreenshotItem(
    assetId: id,
    createdAt: createdAt.millisecondsSinceEpoch,
    smartCategory: smartCategory,
    extractedText: '',
    detectedUrls: const [],
    hasLinks: false,
    indexedAt: createdAt.millisecondsSinceEpoch,
  );
}

Widget _wrap(Widget child, ScreenshotProvider provider, SettingsProvider settings) {
  return MediaQuery(
    data: const MediaQueryData(
      size: ui.Size(360, 800),
      platformBrightness: Brightness.light,
    ),
    child: MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: provider),
        ChangeNotifierProvider.value(value: settings),
      ],
      child: MaterialApp(home: child),
    ),
  );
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

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = createDatabaseFactoryFfi(ffiInit: _ffiInit);
    SharedPreferences.setMockInitialValues({});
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

Future<_ProviderAndSettings> prepareProvider(
    WidgetTester tester,
    List<ScreenshotItem> items,
  ) async {
    late SettingsProvider settings;
    late ScreenshotProvider provider;
    await _realAsync(tester, () async {
      await service.upsertScreenshots(items);
      settings = SettingsProvider();
      await settings.load();
      await settings.setAutoIndexNewScreenshots(false);
      provider = ScreenshotProvider(
        storage: _FakeStorage(_storageFor(items)),
        settings: settings,
      );
      provider.useDatabaseForTesting(service);
      await provider.initialize();
    });
    return _ProviderAndSettings(provider, settings);
  }

  testWidgets('home groups tiles under Today and Yesterday headers',
      (tester) async {
    final now = DateTime.now();
    final items = [
      _item(id: 'today', createdAt: now.subtract(const Duration(minutes: 3))),
      _item(
        id: 'yesterday',
        createdAt: now.subtract(const Duration(days: 1)),
      ),
    ];
    final result = await prepareProvider(tester, items);

    await tester.pumpWidget(_wrap(const HomeScreen(), result.provider, result.settings));
    await tester.pumpAndSettle(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byType(DateHeader), findsNWidgets(2));
    expect(find.text('Today'), findsOneWidget);
    expect(find.text('Yesterday'), findsOneWidget);
    
    // Clean up
    result.provider.dispose();
  });

  testWidgets('categories screen is a 3-column grid with counts and covers',
      (tester) async {
    final now = DateTime.now();
    final items = [
      _item(
        id: 'receipt-new',
        createdAt: now,
        smartCategory: 'Receipts',
      ),
      _item(
        id: 'receipt-old',
        createdAt: now.subtract(const Duration(hours: 2)),
        smartCategory: 'Receipts',
      ),
      _item(
        id: 'general-only',
        createdAt: now.subtract(const Duration(hours: 4)),
        smartCategory: 'General',
      ),
    ];
    final result = await prepareProvider(tester, items);

    await tester.pumpWidget(_wrap(const CategoriesScreen(), result.provider, result.settings));
    await _realAsync(tester, () async {});
    await tester.pumpAndSettle(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 100));

    final grid = tester.widget<GridView>(
      find.byKey(const Key('categories-grid')),
    );
    final delegate =
        grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
    expect(delegate.crossAxisCount, 3);

    expect(find.byType(CategoryCard), findsNWidgets(5));
    expect(find.text('All · 3'), findsOneWidget);
    expect(find.text('Receipts · 2'), findsOneWidget);
    expect(find.text('General · 1'), findsOneWidget);
    
    // Clean up
    result.provider.dispose();
  });
}
