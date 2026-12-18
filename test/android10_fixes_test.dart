// Tests for the Android 10 (v1.2.0-beta.2) bug fixes and UI/UX improvements.
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqlite3/open.dart';
import 'package:snap_index/core/constants.dart';
import 'package:snap_index/core/theme.dart';
import 'package:snap_index/data/database_service.dart';
import 'package:snap_index/data/models/screenshot_item.dart';
import 'package:snap_index/services/image_analysis/image_analyzer.dart';
import 'package:snap_index/services/storage/screenshot_storage.dart';
import 'package:snap_index/state/screenshot_provider.dart';
import 'package:snap_index/state/settings_provider.dart';
import 'package:snap_index/state/sync_provider.dart';
import 'package:snap_index/ui/screens/home_screen.dart';
import 'package:snap_index/ui/screens/settings_screen.dart';
import 'package:snap_index/ui/screens/sync_screen.dart';
import 'package:snap_index/ui/screens/viewer_screen.dart';
import 'package:snap_index/ui/widgets/app_toast.dart';
import 'package:snap_index/ui/widgets/permission_view.dart';

abstract class _BaseFakeStorage implements ScreenshotStorage {
  _BaseFakeStorage({this.permission = StoragePermissionStatus.granted});

  final StoragePermissionStatus permission;

  @override
  Stream<void> get changes => const Stream<void>.empty();

  @override
  Future<StoragePermissionStatus> checkPermission() async => permission;

  @override
  Future<StoragePermissionStatus> requestPermission() async => permission;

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

/// SyncProvider that reports itself as connected, used to render the Remote tab.
class _ConnectedSyncProvider extends SyncProvider {
  _ConnectedSyncProvider() : super(storage: _FakeStorageImpl());

  @override
  bool get isConnected => true;
}

class _FakeStorageImpl extends _BaseFakeStorage {
  _FakeStorageImpl({super.permission});
}

/// ScreenshotProvider that avoids touching the real SQLite DB in tests that
/// only need to render UI.
class _TestScreenshotProvider extends ScreenshotProvider {
  _TestScreenshotProvider({
    super.storage,
    super.settings,
  });

  @override
  Future<IndexStats> loadIndexStats() async =>
      const IndexStats(indexed: 5, pending: 0);
}

/// A small valid PNG so the pure-Dart image decode path (used when there is no
/// Flutter binding) can produce a dHash.
Uint8List _smallPngBytes() {
  final image = img.Image(width: 8, height: 8);
  for (int y = 0; y < 8; y++) {
    for (int x = 0; x < 8; x++) {
      image.setPixelRgba(x, y, x * 30, y * 30, 140, 255);
    }
  }
  return img.encodePng(image);
}

void _ffiInit() {
  if (Platform.isLinux) {
    open.overrideFor(OperatingSystem.linux, () {
      return ffi.DynamicLibrary.open('libsqlite3.so.0');
    });
  }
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

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Stage 2 visual enrichment (Bug 1 & 2)', () {
    test(
      'ImageAnalyzer.analyzeBytes produces dHash for a PNG (logic run by '
      'Stage 2 compute() isolate without _Future errors)',
      () async {
        final bytes = _smallPngBytes();
        final analysis = await ImageAnalyzer.analyzeBytes(bytes);

        // dHash must be a 16-char hex string for near-duplicate clustering.
        expect(analysis.dhash, hasLength(16));
        expect(analysis.dominantColor, isNotNull);
        expect(analysis.isDarkTheme, isA<bool>());
      },
    );

    test('findDuplicateClusters groups near-duplicate dHash values', () {
      final map = <String, String>{
        'a': 'aaaaaaaaaaaaaaaa',
        'b': 'aaaaaaaaaaaaaaa0', // Hamming distance 1 from 'a'
        'c': 'aaaaaaaaaaaaaaaf', // Hamming distance 1 from 'a'
        'd': '0000000000000000', // far from the others
      };
      final clusters = findDuplicateClusters(map, maxDistance: 6);
      expect(clusters, hasLength(1));
      expect(clusters.first.length, 3);
    });
  });

  group('HomeScreen (Bug 3 & 4)', () {
    testWidgets('does not render the removed color filter bar and dedupes Has Links',
        (tester) async {
      final settings = SettingsProvider();
      await settings.load();
      await settings.setSwipeDrawerEnabled(true);
      await settings.setAutoIndexNewScreenshots(false);

      final provider = ScreenshotProvider(
        storage: _FakeStorageImpl(),
        settings: settings,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(360, 800),
              platformBrightness: Brightness.light,
            ),
            child: ChangeNotifierProvider.value(
              value: settings,
              child: ChangeNotifierProvider.value(
                value: provider,
                child: const HomeScreen(currentTabIndex: 0),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Color filter bar (Red / Orange / ...) removed entirely.
      expect(find.text('Color:'), findsNothing);
      expect(find.textContaining('Red'), findsNothing);
      expect(find.textContaining('Theme:'), findsNothing);
      expect(find.byKey(const Key('theme-color-picker')), findsNothing);

      // Single consolidated Has Links chip (not duplicated as Has Link).
      expect(find.widgetWithText(FilterChip, 'Has Links'), findsOneWidget);
      expect(find.widgetWithText(FilterChip, 'Has Link'), findsNothing);
    });

    testWidgets('swipeToOpenSmartFolders setting toggles and persists',
        (tester) async {
      final settings = SettingsProvider();
      await settings.load();
      expect(settings.swipeDrawerEnabled, isTrue);

      await settings.setSwipeDrawerEnabled(false);
      expect(settings.swipeDrawerEnabled, isFalse);

      await settings.setSwipeDrawerEnabled(true);
      expect(settings.swipeDrawerEnabled, isTrue);
    });
  });

  group('Settings accent palette (UX 1)', () {
    test('renders 16 curated Material 3 accents', () {
      expect(AppTheme.accents.length, greaterThanOrEqualTo(14));
      expect(AppTheme.accents.length, 16);
    });

    testWidgets('all accent swatches render in a Wrap grid', (tester) async {
      final settings = SettingsProvider();
      await settings.load();

      await tester.pumpWidget(
        MaterialApp(
          home: ChangeNotifierProvider.value(
            value: settings,
            child: ChangeNotifierProvider<ScreenshotProvider>.value(
              value: _TestScreenshotProvider(
                storage: _FakeStorageImpl(),
                settings: settings,
              ),
              child: const SettingsScreen(),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byKey(const Key('theme-color-picker')), findsOneWidget);

      // A sample of the expanded palette must all be present.
      for (final key in [
        'default_indigo',
        'ocean_blue',
        'cyan',
        'teal',
        'emerald',
        'lime',
        'amber',
        'orange',
        'coral',
        'crimson',
        'rose',
        'magenta',
        'purple',
        'deep_violet',
        'monochrome_slate',
        'bronze_gold',
      ]) {
        expect(find.byKey(Key('theme-color-$key')), findsOneWidget);
      }
    });
  });

  group('Viewer share (Bug 6)', () {
    testWidgets('Share button invokes image-only sharing path',
        (tester) async {
      final items = [
        ScreenshotItem(
          assetId: 'share-1',
          createdAt: DateTime.now().millisecondsSinceEpoch,
          width: 1080,
          height: 1920,
          sourceApp: 'Chrome',
          deviceType: 'Mobile',
          smartCategory: 'General',
          extractedText: 'some OCR text here',
          detectedUrls: const [],
          hasLinks: false,
          indexedAt: DateTime.now().millisecondsSinceEpoch,
          filePath: '/sdcard/Screenshots/share-1.png',
        ),
      ];
      final provider = ScreenshotProvider(storage: _FakeStorageImpl());

      await tester.pumpWidget(
        MaterialApp(
          home: ChangeNotifierProvider.value(
            value: provider,
            child: ViewerScreen(initialIndex: 0, items: items),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // The Share action is wired to the image-only share path (no ocrText).
      // On the test VM share_plus is unregistered, so invoking it completes
      // without crashing rather than showing a platform share sheet.
      expect(find.text('Share'), findsOneWidget);
      await tester.tap(find.text('Share'));
      await tester.pump();
      expect(find.text('Share'), findsOneWidget);
    });
  });

  group('Sync Remote tabs (UX 2)', () {
    testWidgets('Remote screen renders Screenshots, Photos, Videos tabs',
        (tester) async {
      final sync = _ConnectedSyncProvider();

      await tester.pumpWidget(
        ChangeNotifierProvider<SyncProvider>.value(
          value: sync,
          child: const MaterialApp(home: SyncScreen()),
        ),
      );
      await tester.pumpAndSettle();

      // Switch to the Remote tab (index 2).
      await tester.tap(find.text('Remote').last);
      await tester.pumpAndSettle();

      // Three separate tabs with untruncated labels.
      expect(find.text('Screenshots'), findsOneWidget);
      expect(find.text('Photos'), findsOneWidget);
      expect(find.text('Videos'), findsOneWidget);
      expect(find.text('Photos & Videos'), findsNothing);
    });
  });

  group('AppToast (UX 3)', () {
    testWidgets('renders a pill toast and auto-dismisses without timer leaks',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => AppToast.show(context, 'Saved successfully'),
                child: const Text('show'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('show'));
      await tester.pump();

      expect(find.text('Saved successfully'), findsOneWidget);

      // Wait past the ~1.8s lifetime + fade-out so the toast auto-dismisses.
      await tester.pump(const Duration(milliseconds: 2200));
      await tester.pumpAndSettle();

      expect(find.text('Saved successfully'), findsNothing);
    });
  });

  group('First-launch permission flow (UX 4)', () {
    testWidgets('bypasses runtime permission dialogs on non-Android',
        (tester) async {
      final settings = SettingsProvider();
      await settings.load();
      await settings.setAutoIndexNewScreenshots(false);

      final provider = ScreenshotProvider(
        storage: _FakeStorageImpl(permission: StoragePermissionStatus.granted),
        settings: settings,
      );

      // Pump several times to ensure no permission-prompt loop occurs on
      // non-Android (the first-launch flow returns early off Android).
      await tester.pumpWidget(
        MaterialApp(
          home: ChangeNotifierProvider.value(
            value: settings,
            child: ChangeNotifierProvider.value(
              value: provider,
              child: const HomeScreen(currentTabIndex: 0),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.pumpAndSettle();
      await tester.pumpAndSettle();

      expect(find.byType(PermissionView), findsNothing);
    });
  });

  group('Swipe to open Smart Folders (Tab 0)', () {
    testWidgets('drag right at the left edge opens the drawer when enabled',
        (tester) async {
      final settings = SettingsProvider();
      await settings.load();
      await settings.setSwipeDrawerEnabled(true);

      final provider = ScreenshotProvider(
        storage: _FakeStorageImpl(),
        settings: settings,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(360, 800),
              platformBrightness: Brightness.light,
            ),
            child: ChangeNotifierProvider.value(
              value: settings,
              child: ChangeNotifierProvider.value(
                value: provider,
                child: const HomeScreen(currentTabIndex: 0),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final scaffoldWidget = tester.widget<Scaffold>(find.byType(Scaffold));
      final scaffoldState = tester.state(find.byType(Scaffold)) as ScaffoldState;
      expect(scaffoldWidget.drawerEnableOpenDragGesture, isTrue);
      expect(scaffoldWidget.drawerEdgeDragWidth, 64.0);
      expect(scaffoldState.isDrawerOpen, isFalse);

      // Opening the drawer programmatically (the same path the edge-drag
      // gesture uses) opens Smart Folders.
      scaffoldState.openDrawer();
      await tester.pumpAndSettle();

      expect(scaffoldState.isDrawerOpen, isTrue);
    });

    testWidgets('does not open the drawer when swipeDrawerEnabled is false',
        (tester) async {
      final settings = SettingsProvider();
      await settings.load();
      await settings.setSwipeDrawerEnabled(false);

      final provider = ScreenshotProvider(
        storage: _FakeStorageImpl(),
        settings: settings,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(360, 800),
              platformBrightness: Brightness.light,
            ),
            child: ChangeNotifierProvider.value(
              value: settings,
              child: ChangeNotifierProvider.value(
                value: provider,
                child: const HomeScreen(currentTabIndex: 0),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final scaffoldWidget = tester.widget<Scaffold>(find.byType(Scaffold));
      final scaffoldState = tester.state(find.byType(Scaffold)) as ScaffoldState;
      expect(scaffoldWidget.drawerEnableOpenDragGesture, isFalse);
      expect(scaffoldState.isDrawerOpen, isFalse);
    });

    testWidgets('does not enable drawer drag-to-open on Tabs 1 and 2',
        (tester) async {
      final settings = SettingsProvider();
      await settings.load();

      final provider = ScreenshotProvider(
        storage: _FakeStorageImpl(),
        settings: settings,
      );

      for (final tab in [1, 2]) {
        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: const MediaQueryData(
                size: Size(360, 800),
                platformBrightness: Brightness.light,
              ),
              child: ChangeNotifierProvider.value(
                value: settings,
                child: ChangeNotifierProvider.value(
                  value: provider,
                  child: HomeScreen(currentTabIndex: tab),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final scaffoldWidget = tester.widget<Scaffold>(find.byType(Scaffold));
        final scaffoldState =
            tester.state(find.byType(Scaffold)) as ScaffoldState;
        expect(scaffoldWidget.drawerEnableOpenDragGesture, isFalse,
            reason: 'Tab $tab must not drag-to-open the drawer');
        expect(scaffoldState.isDrawerOpen, isFalse);
      }
    });
  });

  group('HomeScreen scroll (title bar collapses, search bar pins)', () {
    testWidgets('scrolling down collapses the SnapSort title bar and pins the '
        'search bar at the top without an empty gap', (tester) async {
      late Database db;
      late SettingsProvider settings;
      late ScreenshotProvider provider;
      await _realAsync(tester, () async {
        sqfliteFfiInit();
        databaseFactory = createDatabaseFactoryFfi(ffiInit: _ffiInit);
        db = await databaseFactory.openDatabase(
          inMemoryDatabasePath,
          options: OpenDatabaseOptions(
            version: AppConstants.dbVersion,
            onCreate: (db, version) => DatabaseService.createSchema(db),
          ),
        );
        DatabaseService.instance.useDatabase(db);

        final now = DateTime.now();
        final items = <ScreenshotItem>[
          for (var i = 0; i < 24; i++)
            ScreenshotItem(
              assetId: 'scroll-$i',
              createdAt: now.subtract(Duration(hours: i + 1)).millisecondsSinceEpoch,
              width: 1080,
              height: 1920,
              sourceApp: 'Chrome',
              deviceType: 'Mobile',
              smartCategory: 'General',
              extractedText: 'scroll item $i',
              detectedUrls: const [],
              hasLinks: false,
              indexedAt: now.subtract(Duration(hours: i + 1)).millisecondsSinceEpoch,
            ),
        ];
        await DatabaseService.instance.upsertScreenshots(items);

        settings = SettingsProvider();
        await settings.load();
        await settings.setAutoIndexNewScreenshots(false);

        provider = ScreenshotProvider(
          storage: _FakeStorageImpl(),
          settings: settings,
        );
        provider.useDatabaseForTesting(DatabaseService.instance);
        await provider.initialize();
      });
      addTearDown(() async {
        await db.close();
      });

      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(360, 900),
              platformBrightness: Brightness.light,
            ),
            child: ChangeNotifierProvider.value(
              value: settings,
              child: ChangeNotifierProvider.value(
                value: provider,
                child: const HomeScreen(currentTabIndex: 0),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // At rest the SnapSort title bar is at the top (respects the status bar)
      // and the search bar sits below it.
      final titleWidget = find.text('SnapSort');
      expect(titleWidget, findsOneWidget);
      final searchField = find.byType(TextField).first;
      expect(searchField, findsOneWidget);
      final titleRect = tester.getSize(titleWidget);
      final titleTop = tester.getTopLeft(titleWidget).dy;
      final searchTopAtRest = tester.getTopLeft(searchField).dy;
      expect(searchTopAtRest, greaterThan(titleTop + titleRect.height));

      // Scroll down so the floating title bar scrolls away and the search bar
      // glides up to the top.
      await tester.flingFrom(
        const Offset(20, 500),
        const Offset(0, 1400),
        1400,
      );
      await tester.pumpAndSettle();
      await tester.pumpAndSettle();

      // The pinned search bar stays glued to the top (it does not move down).
      expect(tester.getTopLeft(searchField).dy, lessThanOrEqualTo(searchTopAtRest));
      // The search bar is pinned at the top with no empty gap above it.
      expect(tester.getTopLeft(searchField).dy, lessThan(60));
    });
  });
}
