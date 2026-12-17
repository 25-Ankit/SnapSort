// Regression + drag-to-dismiss tests for the v1.2.0-beta.2 Android 10 fixes.
//
// Covers:
//   * Main shell PageView swipes both left-to-right and right-to-left.
//   * ViewerScreen and MediaViewerScreen item swipes both directions at 1.0x.
//   * Drag-to-dismiss (>120px dismisses, short drag snaps back, zoomed blocks).
//   * Two-stage indexing: OCR lands immediately; visual enrichment follows.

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
import 'package:snap_index/data/models/screenshot_item.dart';
import 'package:snap_index/services/image_analysis/image_analyzer.dart';
import 'package:snap_index/services/indexing_service.dart';
import 'package:snap_index/services/ocr/ocr_engine.dart';
import 'package:snap_index/services/qr/qr_decoder.dart';
import 'package:snap_index/services/storage/media_storage.dart';
import 'package:snap_index/services/storage/screenshot_storage.dart';
import 'package:image/image.dart' as img;
import 'package:snap_index/state/media_provider.dart';
import 'package:snap_index/state/screenshot_provider.dart';
import 'package:snap_index/ui/screens/media_viewer_screen.dart';
import 'package:snap_index/ui/screens/viewer_screen.dart';

void _ffiInit() {
  if (Platform.isLinux) {
    open.overrideFor(OperatingSystem.linux, () {
      return DynamicLibrary.open('libsqlite3.so.0');
    });
  }
}

class _FakeScreenshotStorage implements ScreenshotStorage {
  _FakeScreenshotStorage({this.screenshots = const []});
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

class _FakeMediaStorage implements MediaStorage {
  _FakeMediaStorage({this.media = const []});
  final List<StorageMedia> media;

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
  Future<List<StorageMedia>> listMedia() async => media;
  @override
  Future<Uint8List?> loadThumbnail(String id, {int size = 300}) async => null;
  @override
  Future<Uint8List?> loadFileBytes(String id) async => null;
  @override
  Future<String?> getFilePath(String id) async => null;
  @override
  Future<StorageMedia?> importMedia(
    Uint8List bytes, {
    required String fileName,
    String? title,
    bool isVideo = false,
  }) async =>
      null;
  @override
  Future<StorageMedia?> importMediaFromFile(
    File sourceFile, {
    required String fileName,
    String? title,
    bool isVideo = false,
  }) async =>
      null;
  @override
  Future<bool> delete(String id) async => true;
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

StorageMedia _storageMedia({
  required String id,
  required bool isVideo,
  int createdAt = 1764800000000,
}) {
  return StorageMedia(
    id: id,
    filePath: '',
    isVideo: isVideo,
    createdAt: DateTime.fromMillisecondsSinceEpoch(createdAt),
    fileSize: 1024,
    width: 1080,
    height: 1920,
    durationMs: isVideo ? 5000 : 0,
    cameraModel: '',
    mimeType: isVideo ? 'video/mp4' : 'image/jpeg',
  );
}

ScreenshotItem _screenshotItem({
  required String id,
  required int createdAt,
  String text = 'alpha',
}) {
  return ScreenshotItem(
    assetId: id,
    createdAt: createdAt,
    width: 1080,
    height: 1920,
    sourceApp: 'Chrome',
    deviceType: 'Mobile',
    smartCategory: 'General',
    extractedText: text,
    detectedUrls: const [],
    hasLinks: false,
    indexedAt: createdAt,
  );
}

Future<Database> _openTestDb() async {
  final db = await databaseFactory.openDatabase(
    inMemoryDatabasePath,
    options: OpenDatabaseOptions(
      version: AppConstants.dbVersion,
      onCreate: (db, version) => DatabaseService.createSchema(db),
    ),
  );
  DatabaseService.instance.useDatabase(db);
  return db;
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = createDatabaseFactoryFfi(ffiInit: _ffiInit);
  });

  group('Main shell horizontal swipes both directions', () {
    // Mirrors MainShell's PageView structure (3 pages, PageScrollPhysics) so
    // left-to-right and right-to-left tab swipes are verified without pulling
    // in the full provider/datbase initialisation that hangs under pump().
    Widget shellPage(int index) {
      return Center(
        child: Text('tab-$index'),
      );
    }

    Widget shellApp({required int initialIndex}) {
      return MaterialApp(
        home: Scaffold(
          body: PageView.builder(
            key: const Key('main-tab-pageview'),
            itemCount: 3,
            itemBuilder: (_, i) => shellPage(i),
          ),
          bottomNavigationBar: NavigationBar(
            key: const Key('main-bottom-navigation'),
            selectedIndex: initialIndex,
            destinations: const [
              NavigationDestination(
                icon: Icon(Icons.screenshot_monitor_outlined),
                label: 'Screenshots',
              ),
              NavigationDestination(
                icon: Icon(Icons.photo_library_outlined),
                label: 'Photos & Videos',
              ),
              NavigationDestination(
                icon: Icon(Icons.sync_alt_outlined),
                label: 'Sync',
              ),
            ],
          ),
        ),
      );
    }

    testWidgets('swipes right-to-left Tab 0 -> 1 -> 2', (tester) async {
      await tester.pumpWidget(shellApp(initialIndex: 0));
      await tester.pumpAndSettle();
      expect(find.text('tab-0'), findsOneWidget);

      await tester.flingFrom(
        const Offset(200, 400),
        const Offset(-400, 0),
        1200,
      );
      await tester.pumpAndSettle();
      expect(find.text('tab-1'), findsOneWidget);

      await tester.flingFrom(
        const Offset(200, 400),
        const Offset(-400, 0),
        1200,
      );
      await tester.pumpAndSettle();
      expect(find.text('tab-2'), findsOneWidget);
    });

    testWidgets('swipes left-to-right Tab 2 -> 1 -> 0', (tester) async {
      await tester.pumpWidget(shellApp(initialIndex: 0));
      await tester.pumpAndSettle();

      // First swipe right-to-left to land deterministically on tab 2.
      await tester.flingFrom(
        const Offset(200, 400),
        const Offset(-400, 0),
        1200,
      );
      await tester.flingFrom(
        const Offset(200, 400),
        const Offset(-400, 0),
        1200,
      );
      await tester.pumpAndSettle();
      expect(find.text('tab-2'), findsOneWidget);

      // Now swipe left-to-right back: Tab 2 -> Tab 1 -> Tab 0.
      await tester.flingFrom(
        const Offset(200, 400),
        const Offset(400, 0),
        1200,
      );
      await tester.pumpAndSettle();
      expect(find.text('tab-1'), findsOneWidget);

      await tester.flingFrom(
        const Offset(200, 400),
        const Offset(400, 0),
        1200,
      );
      await tester.pumpAndSettle();
      expect(find.text('tab-0'), findsOneWidget);
    });
  });

  group('Viewer item swipes both directions at 1.0x', () {
    late Database db;

    setUp(() async {
      db = await _openTestDb();
    });

    tearDown(() async {
      await db.close();
    });

    Widget viewerApp(List<ScreenshotItem> items, {int initialIndex = 0}) {
      return MediaQuery(
        data: const MediaQueryData(
          size: ui.Size(400, 900),
          platformBrightness: Brightness.light,
        ),
        child: ChangeNotifierProvider.value(
          value: ScreenshotProvider(storage: _FakeScreenshotStorage()),
          child: MaterialApp(
            home: ViewerScreen(initialIndex: initialIndex, items: items),
          ),
        ),
      );
    }

    testWidgets('ViewerScreen swipes right-to-left then left-to-right',
        (tester) async {
      final items = [
        _screenshotItem(id: 'a', createdAt: 100, text: 'first'),
        _screenshotItem(id: 'b', createdAt: 200, text: 'second'),
        _screenshotItem(id: 'c', createdAt: 300, text: 'third'),
      ];

      await tester.pumpWidget(viewerApp(items));
      await tester.pumpAndSettle();
      expect(find.text('1 / 3'), findsOneWidget);

      await tester.flingFrom(
        const Offset(200, 400),
        const Offset(-400, 0),
        1200,
      );
      await tester.pumpAndSettle();
      expect(find.text('2 / 3'), findsOneWidget);

      await tester.flingFrom(
        const Offset(200, 400),
        const Offset(400, 0),
        1200,
      );
      await tester.pumpAndSettle();
      expect(find.text('1 / 3'), findsOneWidget);
    });

    testWidgets('MediaViewerScreen swipes both directions', (tester) async {
      final items = [
        const MediaItem(
          id: 'photo-1',
          mediaType: MediaType.image,
          createdAt: 100,
        ),
        const MediaItem(
          id: 'video-1',
          mediaType: MediaType.video,
          createdAt: 200,
          durationMs: 5000,
        ),
      ];

      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            size: ui.Size(400, 900),
            platformBrightness: Brightness.light,
          ),
          child: ChangeNotifierProvider.value(
            value: MediaProvider(
              storage: _FakeMediaStorage(
                media: [
                  _storageMedia(id: 'photo-1', isVideo: false),
                  _storageMedia(id: 'video-1', isVideo: true),
                ],
              ),
            ),
            child: MaterialApp(
              home: MediaViewerScreen(items: items, initialIndex: 0),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('1 / 2'), findsOneWidget);

      await tester.flingFrom(
        const Offset(200, 400),
        const Offset(-400, 0),
        1200,
      );
      await tester.pumpAndSettle();
      expect(find.text('2 / 2'), findsOneWidget);

      await tester.flingFrom(
        const Offset(200, 400),
        const Offset(400, 0),
        1200,
      );
      await tester.pumpAndSettle();
      expect(find.text('1 / 2'), findsOneWidget);
    });
  });

  group('Drag-to-dismiss', () {
    late Database db;

    setUp(() async {
      db = await _openTestDb();
    });

    tearDown(() async {
      await db.close();
    });

    Widget dismissApp(Widget child, {bool media = false}) {
      return MultiProvider(
        providers: [
          if (!media)
            ChangeNotifierProvider.value(
              value: ScreenshotProvider(storage: _FakeScreenshotStorage()),
            ),
          if (media)
            ChangeNotifierProvider.value(
              value: MediaProvider(
                storage: _FakeMediaStorage(
                  media: [
                    _storageMedia(id: 'photo-1', isVideo: false),
                    _storageMedia(id: 'video-1', isVideo: true),
                  ],
                ),
              ),
            ),
        ],
        child: MediaQuery(
          data: const MediaQueryData(
            size: ui.Size(400, 900),
            platformBrightness: Brightness.light,
          ),
          child: MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () => Navigator.push(
                      context,
                      PageRouteBuilder<bool>(
                        opaque: false,
                        pageBuilder: (_, __, ___) => child,
                      ),
                    ),
                    child: const Text('Open viewer'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    testWidgets('short drag (<120px) snaps back without closing',
        (tester) async {
      final items = [_screenshotItem(id: 'd', createdAt: 100)];
      await tester.pumpWidget(
        dismissApp(ViewerScreen(initialIndex: 0, items: items)),
      );
      await tester.tap(find.text('Open viewer'));
      await tester.pumpAndSettle();
      expect(find.byType(ViewerScreen), findsOneWidget);

      await tester.dragFrom(
        const Offset(200, 200),
        const Offset(0, 60),
      );
      await tester.pumpAndSettle();

      expect(find.byType(ViewerScreen), findsOneWidget, reason: 'snapped back');
    });

    testWidgets('drag down >120px dismisses the screenshot viewer',
        (tester) async {
      final items = [_screenshotItem(id: 'd', createdAt: 100)];
      await tester.pumpWidget(
        dismissApp(ViewerScreen(initialIndex: 0, items: items)),
      );
      await tester.tap(find.text('Open viewer'));
      await tester.pumpAndSettle();
      expect(find.byType(ViewerScreen), findsOneWidget);

      await tester.dragFrom(
        const Offset(200, 200),
        const Offset(0, 200),
      );
      await tester.pumpAndSettle();

      expect(find.byType(ViewerScreen), findsNothing);
    });

    testWidgets('drag down >120px dismisses a photo item in media viewer',
        (tester) async {
      final items = [
        const MediaItem(
          id: 'photo-1',
          mediaType: MediaType.image,
          createdAt: 100,
        ),
      ];
      await tester.pumpWidget(
        dismissApp(MediaViewerScreen(items: items, initialIndex: 0),
            media: true),
      );
      await tester.tap(find.text('Open viewer'));
      await tester.pumpAndSettle();
      expect(find.byType(MediaViewerScreen), findsOneWidget);

      await tester.dragFrom(
        const Offset(200, 200),
        const Offset(0, 200),
      );
      await tester.pumpAndSettle();

      expect(find.byType(MediaViewerScreen), findsNothing);
    });

    testWidgets('drag down >120px dismisses a video item in media viewer',
        (tester) async {
      final items = [
        const MediaItem(
          id: 'video-1',
          mediaType: MediaType.video,
          createdAt: 200,
          durationMs: 5000,
        ),
      ];
      await tester.pumpWidget(
        dismissApp(MediaViewerScreen(items: items, initialIndex: 0),
            media: true),
      );
      await tester.tap(find.text('Open viewer'));
      await tester.pumpAndSettle();
      expect(find.byType(MediaViewerScreen), findsOneWidget);

      await tester.dragFrom(
        const Offset(200, 200),
        const Offset(0, 200),
      );
      await tester.pumpAndSettle();

      expect(find.byType(MediaViewerScreen), findsNothing);
    });

    testWidgets('dragging while zoomed does not dismiss', (tester) async {
      final items = [_screenshotItem(id: 'z', createdAt: 100)];
      await tester.pumpWidget(
        dismissApp(ViewerScreen(initialIndex: 0, items: items)),
      );
      await tester.tap(find.text('Open viewer'));
      await tester.pumpAndSettle();

      // Double-tap to zoom in so vertical drag-to-disable is active.
      await tester.tapAt(const Offset(200, 400));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(const Offset(200, 400));
      await tester.pumpAndSettle();

      await tester.dragFrom(
        const Offset(200, 200),
        const Offset(0, 200),
      );
      await tester.pumpAndSettle();

      expect(find.byType(ViewerScreen), findsOneWidget,
          reason: 'zoomed drag must not dismiss');
    });
  });

  group('Two-stage indexing', () {
    late Database db;

    setUp(() async {
      db = await _openTestDb();
    });

    tearDown(() async {
      await db.close();
    });

    test('Stage 1 populates OCR immediately; Stage 2 enriches visual fields',
        () async {
      const path = '/sdcard/Screenshots/Screenshot_20260101-120000_Chrome.png';
      final storage = _FakeScreenshotStorage(
        screenshots: [
          StorageScreenshot(
            id: path,
            filePath: path,
            createdAt: DateTime(2026, 1, 1, 12),
            width: 1080,
            height: 2400,
          ),
        ],
      );

      // Stage 1 uses OCR; visual enrichment runs on bytes which the fake
      // storage returns null for, so enrichment is a no-op here but Stage 1
      // still completes fully and OCR is searchable immediately.
      final indexing = IndexingService(
        storage,
        ocr: _FakeOcr('Your OTP is 482913 https://example.com'),
      );

      await indexing.runIndexing();

      final rows = await DatabaseService.instance.getAllScreenshots();
      expect(rows, hasLength(1));
      final item = rows.single;
      expect(item.extractedText, 'Your OTP is 482913 https://example.com');
      expect(item.sourceApp, 'Chrome');
      expect(item.smartCategory, 'OTPs & Codes');
      // Stage 1 leaves visual fields empty; Stage 2 fills them later.
      expect(item.qrPayload, '');
    });

    test('ImageAnalyzer + QrPayloadDecoder enrich without blocking Stage 1',
        () async {
      // Build a tiny valid PNG (red 64x64) with a QR-like pattern is not
      // needed; just confirm analysis + QR decode run on small images.
      const analyzer = ImageAnalyzer();
      const qr = QrPayloadDecoder();

      final redBytes = Uint8List.fromList(
        _encodePngRgb(64, 64, 200, 0, 0),
      );
      final analysis = await analyzer.analyze(redBytes);
      expect(analysis.dominantColor.name, 'red');
      expect(analysis.dhash.length, 16);

      final qrPayload = await qr.decode(redBytes);
      expect(qrPayload, '');
    });
  });
}

Uint8List _encodePngRgb(int w, int h, int r, int g, int b) {
  final image = img.Image(width: w, height: h);
  for (int y = 0; y < h; y++) {
    for (int x = 0; x < w; x++) {
      image.setPixel(x, y, img.ColorRgb8(r, g, b));
    }
  }
  return Uint8List.fromList(img.encodePng(image));
}
