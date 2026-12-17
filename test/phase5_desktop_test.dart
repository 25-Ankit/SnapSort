// Phase 4 hardware polish + Phase 5 Windows desktop power features.

import 'dart:ffi';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:snap_index/core/constants.dart';
import 'package:snap_index/core/platform_utils.dart';
import 'package:snap_index/data/database_service.dart';
import 'package:snap_index/data/models/screenshot_item.dart';
import 'package:snap_index/services/desktop/clipboard_service.dart';
import 'package:snap_index/services/desktop/watched_folders_service.dart';
import 'package:snap_index/services/storage/screenshot_storage.dart';
import 'package:snap_index/state/screenshot_provider.dart';
import 'package:snap_index/state/settings_provider.dart';
import 'package:snap_index/ui/screens/home_screen.dart';
import 'package:snap_index/ui/screens/viewer_screen.dart';
import 'package:snap_index/ui/widgets/screenshot_tile.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqlite3/open.dart';
import 'package:shared_preferences/shared_preferences.dart';

void _ffiInit() {
  if (Platform.isLinux) {
    open.overrideFor(OperatingSystem.linux, () {
      return DynamicLibrary.open('libsqlite3.so.0');
    });
  }
}

class _FakeStorage extends ScreenshotStorage {
  _FakeStorage({required this.screenshots, this.fileBytes});

  final List<StorageScreenshot> screenshots;
  final Uint8List? fileBytes;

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
  Future<Uint8List?> loadFileBytes(String id) async => fileBytes;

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

class _FakeClipboard implements ClipboardService {
  Uint8List? imageBytes;
  String? copiedText;
  String? mimeType;
  int imageCalls = 0;

  @override
  Future<bool> copyImage(
    Uint8List bytes, {
    String mimeType = 'image/png',
  }) async {
    imageCalls++;
    imageBytes = bytes;
    this.mimeType = mimeType;
    return true;
  }

  @override
  Future<bool> copyText(String text) async {
    copiedText = text;
    return true;
  }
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

ScreenshotItem _item({required String id, required int createdAt}) {
  return ScreenshotItem(
    assetId: id,
    createdAt: createdAt,
    width: 1080,
    height: 1920,
    sourceApp: 'Chrome',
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

Uint8List _pngBytes() {
  return Uint8List.fromList(const [
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
    0x00, 0x00, 0x00, 0x0D,
  ]);
}

Widget _homeApp(
  ScreenshotProvider provider, {
  ClipboardService? clipboard,
  ui.Size size = const ui.Size(400, 900),
}) {
  return MediaQuery(
    data: MediaQueryData(
      size: size,
      platformBrightness: Brightness.light,
    ),
    child: ChangeNotifierProvider.value(
      value: provider,
      child: MaterialApp(
        home: HomeScreen(clipboardService: clipboard),
      ),
    ),
  );
}

Widget _viewerApp(
  ScreenshotProvider provider, {
  required List<ScreenshotItem> items,
  required ClipboardService clipboard,
}) {
  return MediaQuery(
    data: const MediaQueryData(
      size: ui.Size(400, 900),
      platformBrightness: Brightness.light,
    ),
    child: ChangeNotifierProvider.value(
      value: provider,
      child: MaterialApp(
        home: ViewerScreen(
          initialIndex: 0,
          items: items,
          clipboardService: clipboard,
        ),
      ),
    ),
  );
}

void _focusHomeShortcuts(WidgetTester tester) {
  final focus = tester.widget<Focus>(
    find.byKey(const Key('home-shortcut-focus')),
  );
  focus.focusNode!.requestFocus();
}

void _focusViewerShortcuts(WidgetTester tester) {
  final focus = tester.widget<Focus>(
    find.byKey(const Key('viewer-shortcut-focus')),
  );
  focus.focusNode!.requestFocus();
}

Future<void> _sendCtrl(
  WidgetTester tester,
  LogicalKeyboardKey key,
) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(key);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pump();
}

void main() {
  setUpAll(() {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    databaseFactory = createDatabaseFactoryFfi(ffiInit: _ffiInit);
  });

  group('Platform hostname & LAN selection', () {
    test('localhost and empty hostnames fall back per platform', () {
      expect(
        PlatformUtils.deviceNameFrom(
          rawHostname: 'localhost',
          platform: 'android',
        ),
        'Android Device',
      );
      expect(
        PlatformUtils.deviceNameFrom(rawHostname: '', platform: 'android'),
        'Android Device',
      );
      expect(
        PlatformUtils.deviceNameFrom(
          rawHostname: 'LOCALHOST',
          platform: 'windows',
        ),
        'Windows PC',
      );
      expect(
        PlatformUtils.deviceNameFrom(
          rawHostname: '127.0.0.1',
          platform: 'windows',
        ),
        'Windows PC',
      );
      expect(
        PlatformUtils.deviceNameFrom(
          rawHostname: 'Galaxy-S24',
          platform: 'android',
        ),
        'Galaxy-S24',
      );
    });

    test('Wi-Fi and hotspot adapters outrank cellular and tunnel adapters', () {
      final wifi = PlatformUtils.resolveLanAdapters(const [
        LanAdapterInfo('rmnet0', ['10.0.0.5']),
        LanAdapterInfo('ccmni1', ['10.0.1.7']),
        LanAdapterInfo('tun0', ['10.8.0.2']),
        LanAdapterInfo('wlan0', ['192.168.43.105']),
      ]);
      expect(wifi.primary, '192.168.43.105');
      expect(
        wifi.all.indexOf('192.168.43.105'),
        lessThan(wifi.all.indexOf('10.0.0.5')),
      );

      final hotspot = PlatformUtils.resolveLanAdapters(const [
        LanAdapterInfo('rmnet0', ['192.168.0.5']),
        LanAdapterInfo('swlan0', ['10.0.0.9']),
      ]);
      expect(hotspot.primary, '10.0.0.9');
      expect(
        hotspot.all.indexOf('10.0.0.9'),
        lessThan(hotspot.all.indexOf('192.168.0.5')),
      );
    });
  });

  group('Watched folder persistence', () {
    test('adds, deduplicates, reloads, and removes folders', () async {
      final directory =
          await Directory.systemTemp.createTemp('snapsort_watched_');
      addTearDown(() => directory.delete(recursive: true));

      final service = WatchedFoldersService(storageDirectory: directory);
      expect(await service.load(), isEmpty);

      await service.add('/screens/extra-one');
      await service.add('/screens/extra-two');
      await service.add('/screens/extra-one');

      expect(
        await service.load(),
        ['/screens/extra-one', '/screens/extra-two'],
      );

      final reloaded = WatchedFoldersService(storageDirectory: directory);
      expect(
        await reloaded.load(),
        ['/screens/extra-one', '/screens/extra-two'],
      );

      await reloaded.remove('/screens/extra-one');
      expect(await service.load(), ['/screens/extra-two']);
    });
  });

  group('Clipboard abstraction', () {
    test('sniffs container formats and rejects empty images safely', () async {
      expect(imageMimeTypeForBytes(_pngBytes()), 'image/png');
      expect(
        imageMimeTypeForBytes(
          Uint8List.fromList(const [0xFF, 0xD8, 0xFF, 0xE0]),
        ),
        'image/jpeg',
      );

      final service = DesktopClipboardService();
      expect(service, isA<ClipboardService>());
      expect(await service.copyImage(Uint8List(0)), isFalse);
      expect(await service.copyText(''), isFalse);
    });
  });

  group('Home keyboard shortcuts', () {
    late Database db;
    late DatabaseService service;

    setUp(() async {
      service = DatabaseService.instance;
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

    Future<ScreenshotProvider> prepare(
      WidgetTester tester, {
      _FakeStorage? storage,
      List<ScreenshotItem>? items,
    }) async {
      final now = DateTime.now().millisecondsSinceEpoch;
      final seeded = items ??
          [
            for (var i = 0; i < 4; i++)
              _item(id: 'tile-$i', createdAt: now - i),
          ];
      late ScreenshotProvider provider;
      await _realAsync(tester, () async {
        await service.upsertScreenshots(seeded);
        final settings = SettingsProvider();
        await settings.load();
        await settings.setAutoIndexNewScreenshots(false);
        provider = ScreenshotProvider(
          storage: storage ?? _FakeStorage(screenshots: _storageFor(seeded)),
          settings: settings,
        );
        provider.useDatabaseForTesting(service);
        await provider.initialize();
      });
      return provider;
    }

    testWidgets('Ctrl+F focuses search and selects the existing query',
        (tester) async {
      final provider = await prepare(tester);
      await tester.pumpWidget(_homeApp(provider));
      await tester.pumpAndSettle();

      await tester.enterText(find.byKey(const Key('search-field')), 'receipt');
      await tester.pump();
      await _sendCtrl(tester, LogicalKeyboardKey.keyF);

      final field = tester.widget<TextField>(
        find.byKey(const Key('search-field')),
      );
      expect(field.focusNode!.hasFocus, isTrue);
      expect(
        field.controller!.selection,
        const TextSelection(baseOffset: 0, extentOffset: 'receipt'.length),
      );
    });

    testWidgets('Escape clears the active search', (tester) async {
      final provider = await prepare(tester);
      await tester.pumpWidget(_homeApp(provider));
      await tester.pumpAndSettle();

      await tester.enterText(find.byKey(const Key('search-field')), 'invoice');
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();

      final field = tester.widget<TextField>(
        find.byKey(const Key('search-field')),
      );
      expect(field.controller!.text, isEmpty);
      expect(field.focusNode!.hasFocus, isFalse);

      await _realAsync(tester, () async {});
      expect(provider.searchQuery, isEmpty);
    });

    testWidgets('arrow keys move the focused tile and clamp at the edges',
        (tester) async {
      final provider = await prepare(tester);
      await tester.pumpWidget(_homeApp(provider));
      await tester.pumpAndSettle();
      _focusHomeShortcuts(tester);
      await tester.pump();

      bool focused(int index) => tester
          .widget<ScreenshotTile>(
            find.byKey(ValueKey('screenshot-tile-$index')),
          )
          .focused;
      expect(focused(0), isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(focused(1), isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(focused(3), isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(focused(3), isTrue, reason: 'last item stays focused');

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      expect(focused(2), isTrue);
    });

    testWidgets('Delete opens the confirmation dialog for the focused item',
        (tester) async {
      final provider = await prepare(tester);
      await tester.pumpWidget(_homeApp(provider));
      await tester.pumpAndSettle();
      _focusHomeShortcuts(tester);
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('delete-screenshot-dialog')), findsOneWidget);
      expect(find.text('Delete Screenshot?'), findsOneWidget);

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('delete-screenshot-dialog')), findsNothing);
    });

    testWidgets('Ctrl+C sends raw image bytes to the clipboard abstraction',
        (tester) async {
      final bytes = _pngBytes();
      final clipboard = _FakeClipboard();
      final provider = await prepare(
        tester,
        storage: _FakeStorage(
          screenshots: _storageFor([
            _item(
                id: 'tile-0', createdAt: DateTime.now().millisecondsSinceEpoch),
          ]),
          fileBytes: bytes,
        ),
        items: [
          _item(id: 'tile-0', createdAt: DateTime.now().millisecondsSinceEpoch),
        ],
      );

      await tester.pumpWidget(
        _homeApp(provider, clipboard: clipboard),
      );
      await tester.pumpAndSettle();
      _focusHomeShortcuts(tester);
      await tester.pump();

      await _sendCtrl(tester, LogicalKeyboardKey.keyC);
      await tester.pump();

      expect(clipboard.imageCalls, 1);
      expect(clipboard.imageBytes, bytes);
      expect(clipboard.mimeType, 'image/png');
      expect(find.text('Screenshot image copied to clipboard'), findsOneWidget);
    });

    testWidgets('viewer Ctrl+C copies image bytes and arrows change pages',
        (tester) async {
      final bytes = _pngBytes();
      final now = DateTime.now().millisecondsSinceEpoch;
      final items = [
        _item(id: 'viewer-0', createdAt: now),
        _item(id: 'viewer-1', createdAt: now - 1),
      ];
      final clipboard = _FakeClipboard();
      final provider = await prepare(
        tester,
        storage: _FakeStorage(
          screenshots: _storageFor(items),
          fileBytes: bytes,
        ),
        items: items,
      );

      await tester.pumpWidget(
        _viewerApp(provider, items: items, clipboard: clipboard),
      );
      await tester.pumpAndSettle();
      _focusViewerShortcuts(tester);
      await tester.pump();

      await _sendCtrl(tester, LogicalKeyboardKey.keyC);
      await tester.pump();
      expect(clipboard.imageBytes, bytes);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(find.text('2 / 2'), findsOneWidget);
    });

    testWidgets('wide desktop cards reveal hover copy/delete actions',
        (tester) async {
      final provider = await prepare(tester);
      await tester.pumpWidget(
        _homeApp(provider, size: const ui.Size(1200, 900)),
      );
      await tester.pumpAndSettle();

      // The keyboard-focused tile exposes the actions immediately.
      expect(find.byTooltip('Copy Image'), findsOneWidget);

      final gesture = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
      );
      await gesture.addPointer(location: Offset.zero);
      addTearDown(gesture.removePointer);
      await tester.pump();

      await gesture.moveTo(
        tester.getCenter(find.byKey(const ValueKey('screenshot-tile-1'))),
      );
      await tester.pump();

      // Focused tile + hovered tile now both show copy/delete.
      expect(find.byTooltip('Copy Image'), findsNWidgets(2));
      expect(find.byTooltip('Delete'), findsNWidgets(2));
    });
  });
}
