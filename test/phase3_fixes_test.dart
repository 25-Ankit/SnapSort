// Phase 3 regression tests: permission hand-off, Has Links/Recent filters, and
// clearing individual or stacked filters.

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
import 'package:snap_index/data/models/screenshot_item.dart';
import 'package:snap_index/services/storage/screenshot_storage.dart';
import 'package:snap_index/state/screenshot_provider.dart';
import 'package:snap_index/ui/screens/home_screen.dart';
import 'package:snap_index/ui/widgets/empty_state.dart';
import 'package:snap_index/ui/widgets/permission_view.dart';
import 'package:snap_index/ui/widgets/screenshot_tile.dart';

/// Prefer the versioned soname, which exists on most Linux distributions even
/// when the `-dev` package (providing `libsqlite3.so`) is not installed.
void _ffiInit() {
  if (Platform.isLinux) {
    open.overrideFor(OperatingSystem.linux, () {
      return DynamicLibrary.open('libsqlite3.so.0');
    });
  }
}

class _FakeStorage extends ScreenshotStorage {
  _FakeStorage({
    required this.permission,
    this.requestedPermission = StoragePermissionStatus.granted,
    this.screenshots = const [],
  });

  StoragePermissionStatus permission;
  final StoragePermissionStatus requestedPermission;
  final List<StorageScreenshot> screenshots;
  int requestCount = 0;

  @override
  Stream<void> get changes => const Stream<void>.empty();

  @override
  Future<StoragePermissionStatus> checkPermission() async => permission;

  @override
  Future<StoragePermissionStatus> requestPermission() async {
    requestCount++;
    permission = requestedPermission;
    return permission;
  }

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

Widget _buildHome(ScreenshotProvider provider) {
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

/// Sqflite FFI futures need the real event loop, which widget tests otherwise
/// fake. Run database work through [WidgetTester.runAsync].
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

Future<void> _toggleFilterChip(WidgetTester tester, Finder finder) async {
  final chip = tester.widget<FilterChip>(finder);
  final nextSelected = !chip.selected;
  await _realAsync(tester, () async {
    chip.onSelected!(nextSelected);
  });
  await tester.pumpAndSettle();
}

/// Tall surface so lazily-built list sections are laid out during tests.
void _useLargeSurface(WidgetTester tester) {
  tester.view.physicalSize = const ui.Size(1200, 2600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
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

  ScreenshotItem item({
    required String id,
    required int createdAt,
    required bool hasLinks,
    String text = 'alpha',
  }) {
    return ScreenshotItem(
      assetId: id,
      createdAt: createdAt,
      sourceApp: 'Chrome',
      deviceType: 'Mobile',
      smartCategory: 'Receipts',
      extractedText: text,
      detectedUrls: hasLinks ? const ['https://example.com'] : const [],
      hasLinks: hasLinks,
      indexedAt: DateTime.now().millisecondsSinceEpoch,
    );
  }

  Future<ScreenshotProvider> prepareProvider(
    WidgetTester tester, {
    required _FakeStorage storage,
    required List<ScreenshotItem> items,
    bool index = true,
  }) async {
    late ScreenshotProvider provider;
    await _realAsync(tester, () async {
      if (items.isNotEmpty) await service.upsertScreenshots(items);
      provider = ScreenshotProvider(storage: storage);
      provider.useDatabaseForTesting(service);
      await provider.initialize();
      if (index) await provider.startInitialIndexing();
    });
    return provider;
  }

  testWidgets('granting permission opens the gallery without a relaunch',
      (tester) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final seeded = item(id: 'permission-item', createdAt: now, hasLinks: true);

    final storage = _FakeStorage(
      permission: StoragePermissionStatus.denied,
      requestedPermission: StoragePermissionStatus.granted,
      screenshots: _storageFor([seeded]),
    );
    final provider = await prepareProvider(
      tester,
      storage: storage,
      items: [seeded],
      index: false,
    );

    await tester.pumpWidget(_buildHome(provider));
    await tester.pumpAndSettle();

    expect(find.byType(PermissionView), findsOneWidget);
    expect(provider.hasPermission, isFalse);

    late StoragePermissionStatus status;
    await _realAsync(tester, () async {
      status = await provider.requestPermission();
    });

    expect(status, StoragePermissionStatus.granted);
    expect(provider.hasPermission, isTrue);
    expect(provider.items.map((e) => e.assetId), contains('permission-item'));

    await tester.pumpAndSettle();

    expect(find.byType(PermissionView), findsNothing);
    expect(find.byType(ScreenshotTile), findsOneWidget);
  });

  testWidgets('resuming re-checks permission and opens the gallery',
      (tester) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final seeded = item(id: 'resume-item', createdAt: now, hasLinks: false);

    final storage = _FakeStorage(
      permission: StoragePermissionStatus.denied,
      screenshots: _storageFor([seeded]),
    );
    final provider = await prepareProvider(
      tester,
      storage: storage,
      items: [seeded],
      index: false,
    );

    await tester.pumpWidget(_buildHome(provider));
    await tester.pumpAndSettle();
    expect(find.byType(PermissionView), findsOneWidget);

    // Simulate the user granting access in Android settings and returning.
    await _realAsync(tester, () async {
      storage.permission = StoragePermissionStatus.granted;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });
    await tester.pumpAndSettle();

    expect(find.byType(PermissionView), findsNothing);
    expect(find.byType(ScreenshotTile), findsOneWidget);
  });

  testWidgets('Has Links and Recent chips filter rows and toggle back off',
      (tester) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final items = [
      item(id: 'links-new', createdAt: now, hasLinks: true),
      item(
        id: 'plain-new',
        createdAt: now - const Duration(hours: 1).inMilliseconds,
        hasLinks: false,
      ),
      item(
        id: 'links-old',
        createdAt: now - const Duration(days: 30).inMilliseconds,
        hasLinks: true,
      ),
      item(
        id: 'plain-old',
        createdAt: now - const Duration(days: 30).inMilliseconds,
        hasLinks: false,
      ),
    ];

    final storage = _FakeStorage(
      permission: StoragePermissionStatus.granted,
      screenshots: _storageFor(items),
    );
    // Disable auto-indexing to avoid competing FakeAsync timers
    final provider = await prepareProvider(
      tester,
      storage: storage,
      items: items,
    );

    await tester.pumpWidget(_buildHome(provider));
    _useLargeSurface(tester);
    await tester.pumpAndSettle();

    expect(find.byType(ScreenshotTile), findsNWidgets(4));

    // Has Links on.
    await _toggleFilterChip(
      tester,
      find.widgetWithText(FilterChip, AppConstants.filterHasLinks),
    );
    expect(provider.smartFilter.hasLinks, isTrue);
    expect(provider.items, hasLength(2));
    expect(provider.items.every((e) => e.hasLinks), isTrue);
    expect(find.byType(ScreenshotTile), findsNWidgets(2));

    // Has Links off again.
    await _toggleFilterChip(
      tester,
      find.widgetWithText(FilterChip, AppConstants.filterHasLinks),
    );
    expect(provider.smartFilter.hasLinks, isFalse);
    expect(provider.items, hasLength(4));

    // Recent on: only the two rows from the last 7 days remain.
    await _toggleFilterChip(
      tester,
      find.widgetWithText(FilterChip, AppConstants.filterRecent),
    );
    expect(provider.smartFilter.recentOnly, isTrue);
    expect(
      provider.items.map((e) => e.assetId).toSet(),
      {'links-new', 'plain-new'},
    );
    expect(find.byType(ScreenshotTile), findsNWidgets(2));

    // Stacked Has Links + Recent.
    await _toggleFilterChip(
      tester,
      find.widgetWithText(FilterChip, AppConstants.filterHasLinks),
    );
    expect(provider.smartFilter.hasLinks, isTrue);
    expect(provider.smartFilter.recentOnly, isTrue);
    expect(provider.items.map((e) => e.assetId).toList(), ['links-new']);

    // Recent off leaves only the Has Links filter.
    await _toggleFilterChip(
      tester,
      find.widgetWithText(FilterChip, AppConstants.filterRecent),
    );
    expect(provider.smartFilter.recentOnly, isFalse);
    expect(provider.smartFilter.hasLinks, isTrue);
    expect(provider.items, hasLength(2));
  });

  testWidgets('active chips can be dismissed individually and cleared at once',
      (tester) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final items = [
      item(id: 'links-new', createdAt: now, hasLinks: true),
      item(
        id: 'plain-new',
        createdAt: now - const Duration(hours: 1).inMilliseconds,
        hasLinks: false,
      ),
      item(
        id: 'links-old',
        createdAt: now - const Duration(days: 30).inMilliseconds,
        hasLinks: true,
      ),
    ];

    final storage = _FakeStorage(
      permission: StoragePermissionStatus.granted,
      screenshots: _storageFor(items),
    );
    final provider = await prepareProvider(
      tester,
      storage: storage,
      items: items,
    );

    await tester.pumpWidget(_buildHome(provider));
    await tester.pumpAndSettle();

    await _toggleFilterChip(
      tester,
      find.widgetWithText(FilterChip, AppConstants.filterHasLinks),
    );
    await _toggleFilterChip(
      tester,
      find.widgetWithText(FilterChip, AppConstants.filterRecent),
    );

    expect(provider.smartFilter.hasLinks, isTrue);
    expect(provider.smartFilter.recentOnly, isTrue);

    // Remove only the Has Links chip via its onDeleted close icon.
    final hasLinksChip = tester.widget<InputChip>(
      find.widgetWithText(InputChip, AppConstants.filterHasLinks),
    );
    await _realAsync(tester, () async {
      hasLinksChip.onDeleted!();
    });
    await tester.pumpAndSettle();

    expect(provider.smartFilter.hasLinks, isFalse);
    expect(provider.smartFilter.recentOnly, isTrue);
    expect(
      find.widgetWithText(InputChip, AppConstants.filterHasLinks),
      findsNothing,
    );

    // Clear all removes the remaining Recent filter in one tap.
    final clearAll = tester.widget<TextButton>(
      find.ancestor(
        of: find.text('Clear all'),
        matching: find.byWidgetPredicate((widget) => widget is TextButton),
      ),
    );
    await _realAsync(tester, () async {
      clearAll.onPressed!();
    });
    await tester.pumpAndSettle();

    expect(provider.smartFilter.hasActiveFilters, isFalse);
    expect(provider.smartFilter.recentOnly, isFalse);
    expect(find.text('Clear all'), findsNothing);
    expect(find.byType(ScreenshotTile), findsNWidgets(3));
  });

  testWidgets('no-results state offers Clear Filters when filters are active',
      (tester) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final items = [
      item(id: 'only-item', createdAt: now, hasLinks: true),
    ];

    final storage = _FakeStorage(
      permission: StoragePermissionStatus.granted,
      screenshots: _storageFor(items),
    );
    final provider = await prepareProvider(
      tester,
      storage: storage,
      items: items,
    );

    await tester.pumpWidget(_buildHome(provider));
    await tester.pumpAndSettle();

    await _realAsync(tester, () async {
      await provider.setHasLinks(true);
      provider.setSearchQuery('no-such-text');
    });
    await tester.pumpAndSettle();

    expect(provider.smartFilter.hasActiveFilters, isTrue);
    expect(find.byType(EmptyState), findsOneWidget);
    expect(find.text('Clear Filters'), findsOneWidget);

    final clearFilters = tester.widget<FilledButton>(
      find.ancestor(
        of: find.text('Clear Filters'),
        matching: find.byWidgetPredicate((widget) => widget is FilledButton),
      ),
    );
    await _realAsync(tester, () async {
      clearFilters.onPressed!();
    });
    await tester.pumpAndSettle();

    expect(provider.smartFilter.hasActiveFilters, isFalse);
    expect(find.text('Clear Filters'), findsNothing);
  });
}
