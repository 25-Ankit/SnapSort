// Viewer UX regression tests: drag-to-dismiss, PageView paging, OCR selection
// and link copying, plus Tags & Note persistence across close/reopen.

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqlite3/open.dart';
import 'package:snap_index/core/constants.dart';
import 'package:snap_index/data/database_service.dart';
import 'package:snap_index/data/models/screenshot_item.dart';
import 'package:snap_index/data/models/sync_session.dart';
import 'package:snap_index/services/storage/screenshot_storage.dart';
import 'package:snap_index/state/screenshot_provider.dart';
import 'package:snap_index/state/sync_provider.dart';
import 'package:snap_index/ui/screens/sync_screen.dart';
import 'package:snap_index/ui/screens/viewer_screen.dart';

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

class _FakeSyncProvider extends SyncProvider {
  _FakeSyncProvider() : super(storage: _FakeStorage());

  @override
  Future<Uint8List> fetchRemoteFile(String assetId) async => _onePixelPng;
}

final Uint8List _onePixelPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk'
  '+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);

ScreenshotItem _item({
  required String id,
  required String text,
  String note = '',
  List<String> tags = const [],
}) {
  final now = DateTime.now().millisecondsSinceEpoch;
  return ScreenshotItem(
    assetId: id,
    createdAt: now,
    width: 1080,
    height: 1920,
    sourceApp: 'Chrome',
    deviceType: 'Mobile',
    smartCategory: 'General',
    extractedText: text,
    detectedUrls: const [],
    hasLinks: false,
    tags: tags,
    note: note,
    indexedAt: now,
  );
}

Widget _viewerApp(
  ScreenshotProvider provider, {
  required List<ScreenshotItem> items,
  int initialIndex = 0,
}) {
  return MediaQuery(
    data: const MediaQueryData(
      size: ui.Size(400, 900),
      platformBrightness: Brightness.light,
    ),
    child: ChangeNotifierProvider.value(
      value: provider,
      child: MaterialApp(
        home: ViewerScreen(initialIndex: initialIndex, items: items),
      ),
    ),
  );
}

Future<void> _realAsync(
  WidgetTester tester,
  Future<void> Function() body,
) async {
  await tester.runAsync(() async {
    await body();
    await Future<void>.delayed(const Duration(milliseconds: 250));
  });
  await tester.pump();
}

Future<void> _openDetails(WidgetTester tester) async {
  await tester.tap(find.byType(FloatingActionButton));
  await tester.pumpAndSettle();
}

Future<void> _openTagsTab(WidgetTester tester) async {
  await tester.tap(find.text('Tags & Note'));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() {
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

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      return null;
    });
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
    await db.close();
  });

  testWidgets('PageView swipes between photos and updates details state',
      (tester) async {
    final items = [
      _item(id: 'first', text: 'first alpha', note: 'first note'),
      _item(id: 'second', text: 'second beta', note: 'second note'),
    ];
    final provider = ScreenshotProvider(storage: _FakeStorage());

    await tester.pumpWidget(_viewerApp(provider, items: items));
    await tester.pumpAndSettle();

    expect(find.text('1 / 2'), findsOneWidget);

    await _openDetails(tester);
    expect(find.byKey(const Key('ocr-selectable-text')), findsOneWidget);
    expect(find.textContaining('first alpha'), findsOneWidget);

    // Horizontal swipe must page, not dismiss the viewer.
    await tester.flingFrom(
      const Offset(200, 200),
      const Offset(-300, 0),
      1000,
    );
    await tester.pumpAndSettle();

    expect(find.byType(ViewerScreen), findsOneWidget);
    expect(find.text('2 / 2'), findsOneWidget);
    expect(find.textContaining('second beta'), findsOneWidget);

    // Tags & Note controller must follow the newly selected page.
    await _openTagsTab(tester);
    final noteField = tester.widget<TextField>(
      find.byKey(const Key('tag-note-field')),
    );
    expect(noteField.controller!.text, 'second note');
  });

  testWidgets('dragging down more than 120px dismisses the viewer',
      (tester) async {
    final items = [_item(id: 'drag', text: 'drag me')];
    final provider = ScreenshotProvider(storage: _FakeStorage());

    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(
          size: ui.Size(400, 900),
          platformBrightness: Brightness.light,
        ),
        child: ChangeNotifierProvider.value(
          value: provider,
          child: MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => ViewerScreen(
                          initialIndex: 0,
                          items: items,
                        ),
                      ),
                    ),
                    child: const Text('Open viewer'),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open viewer'));
    await tester.pumpAndSettle();
    expect(find.byType(ViewerScreen), findsOneWidget);

    await tester.dragFrom(
      const Offset(200, 200),
      const Offset(0, 300),
    );
    await tester.pumpAndSettle();

    expect(find.byType(ViewerScreen), findsNothing);
  });

  testWidgets('remote viewer pages from tapped index and drags to dismiss',
      (tester) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final remoteItems = [
      for (var i = 0; i < 3; i++)
        RemoteScreenshotDto(
          assetId: 'remote-$i',
          createdAt: now - i,
          sourceApp: 'Chrome',
          smartCategory: 'General',
          extractedText: 'remote text $i',
          indexedAt: now,
        ),
    ];
    final sync = _FakeSyncProvider();

    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(
          size: ui.Size(400, 900),
          platformBrightness: Brightness.light,
        ),
        child: ChangeNotifierProvider<SyncProvider>.value(
          value: sync,
          child: MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => RemoteViewerScreen(
                          items: remoteItems,
                          initialIndex: 1,
                        ),
                      ),
                    ),
                    child: const Text('Open remote viewer'),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open remote viewer'));
    await tester.pumpAndSettle();

    expect(find.byType(RemoteViewerScreen), findsOneWidget);
    expect(find.text('2 / 3'), findsOneWidget);

    await tester.flingFrom(
      const Offset(200, 200),
      const Offset(-300, 0),
      1000,
    );
    await tester.pumpAndSettle();
    expect(find.text('3 / 3'), findsOneWidget);

    await tester.dragFrom(
      const Offset(200, 200),
      const Offset(0, 300),
    );
    await tester.pumpAndSettle();
    expect(find.byType(RemoteViewerScreen), findsNothing);
  });

  testWidgets('OCR text is selectable and extracted links can be copied',
      (tester) async {
    final items = [
      _item(
        id: 'links',
        text: 'Visit https://example.com/page for more details.',
      ),
    ];
    final provider = ScreenshotProvider(storage: _FakeStorage());

    await tester.pumpWidget(_viewerApp(provider, items: items));
    await tester.pumpAndSettle();
    await _openDetails(tester);

    expect(find.byType(SelectableText), findsWidgets);
    expect(find.text('Copy All'), findsOneWidget);
    expect(
      find.byKey(
        const ValueKey('ocr-link-https://example.com/page'),
      ),
      findsOneWidget,
    );

    await tester.tap(
      find.byKey(
        const ValueKey('copy-link-https://example.com/page'),
      ),
    );
    await tester.pump();

    expect(find.textContaining('Link copied'), findsOneWidget);
  });

  testWidgets('saving a note persists to SQLite and survives reopening',
      (tester) async {
    final seeded = _item(id: 'note-item', text: 'note text');
    late ScreenshotProvider provider;

    await _realAsync(tester, () async {
      await DatabaseService.instance.upsertScreenshot(seeded);
      provider = ScreenshotProvider(storage: _FakeStorage());
      provider.useDatabaseForTesting(DatabaseService.instance);
      await provider.initialize();
    });

    await tester.pumpWidget(
      _viewerApp(provider, items: provider.items),
    );
    await tester.pumpAndSettle();

    await _openDetails(tester);
    await _openTagsTab(tester);

    final noteField = find.byKey(const Key('tag-note-field'));
    await tester.ensureVisible(noteField);
    await tester.enterText(noteField, 'remember this screenshot');
    await tester.pump();

    await tester.tap(find.byKey(const Key('save-note')));
    await tester.pump();
    await _realAsync(tester, () async {});

    late ScreenshotItem? stored;
    await tester.runAsync(() async {
      stored = await DatabaseService.instance.getScreenshotById('note-item');
    });
    expect(stored, isNotNull);
    expect(stored!.note, 'remember this screenshot');
    expect(provider.items.single.note, 'remember this screenshot');

    // Close and reopen the viewer from the provider's refreshed item list.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await tester.pumpWidget(
      _viewerApp(provider, items: provider.items),
    );
    await tester.pumpAndSettle();

    await _openDetails(tester);
    await _openTagsTab(tester);
    final reopenedField = tester.widget<TextField>(
      find.byKey(const Key('tag-note-field')),
    );
    expect(reopenedField.controller!.text, 'remember this screenshot');
  });
}
