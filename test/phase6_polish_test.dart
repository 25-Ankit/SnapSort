// Phase 6 polish: settings persistence, theme switching, sync device name,
// smart-folder re-indexing, voice dictation, and platform guards.

import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:snap_index/core/constants.dart';
import 'package:snap_index/data/database_service.dart';
import 'package:snap_index/data/models/screenshot_item.dart';
import 'package:snap_index/services/storage/screenshot_storage.dart';
import 'package:snap_index/services/voice/voice_input_service.dart';
import 'package:snap_index/state/screenshot_provider.dart';
import 'package:snap_index/state/settings_provider.dart';
import 'package:snap_index/ui/screens/home_screen.dart';
import 'package:snap_index/ui/screens/settings_screen.dart';
import 'package:snap_index/ui/widgets/tag_note_editor.dart';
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
  _FakeStorage({this.screenshots = const []});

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

class _MockVoiceService implements VoiceInputService {
  _MockVoiceService({
    this.supported = true,
    this.locales = const [
      VoiceLocale('en_US', 'English (US)'),
      VoiceLocale('hi_IN', 'Hindi (India)'),
    ],
  });

  final bool supported;
  final List<VoiceLocale> locales;

  bool _listening = false;
  void Function(String text, bool isFinal)? _onResult;
  void Function(String message)? _onError;
  void Function()? _onDone;

  @override
  bool get isSupported => supported;

  @override
  bool get isListening => _listening;

  @override
  Future<bool> initialize() async => supported;

  @override
  Future<List<VoiceLocale>> availableLocales() async => locales;

  @override
  Future<VoiceStartResult> startListening({
    String? localeId,
    VoiceInputMode mode = VoiceInputMode.search,
    required void Function(String text, bool isFinal) onResult,
    void Function(String message)? onError,
    void Function()? onDone,
  }) async {
    if (!supported) return const VoiceStartResult.unavailable();
    _onResult = onResult;
    _onError = onError;
    _onDone = onDone;
    _listening = true;
    return const VoiceStartResult.started();
  }

  @override
  Future<void> stopListening() async {
    _listening = false;
  }

  @override
  Future<void> cancel() async {
    _listening = false;
  }

  @override
  Future<void> dispose() async {}

  void emit(String text, {bool isFinal = false}) {
    _onResult?.call(text, isFinal);
    if (isFinal) {
      _listening = false;
      _onDone?.call();
    }
  }

  void fail(String message) {
    _listening = false;
    _onError?.call(message);
  }
}

class _RecordingScreenshotProvider extends ScreenshotProvider {
  _RecordingScreenshotProvider({required SettingsProvider settings})
      : super(storage: _FakeStorage(), settings: settings);

  int reindexCalls = 0;
  int cacheClearCalls = 0;

  @override
  Future<IndexStats> loadIndexStats() async =>
      const IndexStats(indexed: 12, pending: 3);

  @override
  Future<int> reindexSmartFolders() async {
    reindexCalls++;
    return 4;
  }

  @override
  Future<void> clearThumbnailCache() async {
    cacheClearCalls++;
  }

  @override
  Future<String?> exportDatabaseBackup({String? destinationPath}) async =>
      '/tmp/snapsort-backup.db';
}

Future<void> _realAsync(
  WidgetTester tester,
  Future<void> Function() body,
) async {
  await tester.runAsync(() async {
    await body();
    await Future<void>.delayed(const Duration(milliseconds: 80));
  });
  await tester.pump();
}

ScreenshotItem _item({
  required String id,
  required int createdAt,
  String sourceApp = 'Chrome',
  String filePath = '',
  String text = 'alpha',
}) {
  return ScreenshotItem(
    assetId: id,
    filePath: filePath,
    createdAt: createdAt,
    width: 1080,
    height: 1920,
    sourceApp: sourceApp,
    deviceType: 'Mobile',
    smartCategory: 'General',
    extractedText: text,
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
          filePath: item.filePath,
          createdAt: DateTime.fromMillisecondsSinceEpoch(item.createdAt),
          width: item.width,
          height: item.height,
        ),
      )
      .toList();
}

Widget _homeApp(
  ScreenshotProvider provider,
  SettingsProvider settings,
  VoiceInputService voice, {
  ui.Size size = const ui.Size(400, 900),
}) {
  return MediaQuery(
    data: MediaQueryData(size: size, platformBrightness: Brightness.light),
    child: MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: provider),
      ],
      child: MaterialApp(
        home: HomeScreen(voiceInputService: voice),
      ),
    ),
  );
}

Widget _noteEditorApp(
  ScreenshotProvider provider,
  VoiceInputService voice,
) {
  return ChangeNotifierProvider.value(
    value: provider,
    child: MaterialApp(
      home: Scaffold(
        body: TagNoteEditor(
          item: _item(
            id: 'note-item',
            createdAt: DateTime.now().millisecondsSinceEpoch,
          ).copyWith(note: 'existing'),
          voiceInputService: voice,
        ),
      ),
    ),
  );
}

Widget _settingsApp(
  SettingsProvider settings,
  ScreenshotProvider provider,
  VoiceInputService voice,
) {
  return MultiProvider(
    providers: [
      ChangeNotifierProvider.value(value: settings),
      ChangeNotifierProvider.value(value: provider),
    ],
    child: MaterialApp(
      home: SettingsScreen(voiceInputService: voice),
    ),
  );
}

int _gridColumns(WidgetTester tester) {
  final grid = tester.widget<SliverGrid>(find.byType(SliverGrid).first);
  final delegate =
      grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
  return delegate.crossAxisCount;
}

/// Tall surface so lazily-built list sections are laid out during tests.
void _useLargeSurface(WidgetTester tester) {
  tester.view.physicalSize = const ui.Size(1000, 2600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = createDatabaseFactoryFfi(ffiInit: _ffiInit);
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('SettingsProvider persistence', () {
    test('writes and reloads every preference', () async {
      final settings = SettingsProvider();
      await settings.load();

      expect(settings.themeMode, ThemeMode.system);
      expect(settings.defaultGridColumns, 2);
      expect(settings.pinchToZoomEnabled, isTrue);
      expect(settings.swipeDrawerEnabled, isTrue);
      expect(settings.autoIndexNewScreenshots, isTrue);
      expect(settings.duplicateSavePrompt, isTrue);
      expect(settings.customDeviceName, isEmpty);
      expect(settings.voiceLocaleId, isNull);

      await settings.setThemeMode(ThemeMode.dark);
      await settings.setDefaultGridColumns(4);
      await settings.setPinchToZoomEnabled(false);
      await settings.setSwipeDrawerEnabled(false);
      await settings.setAutoIndexNewScreenshots(false);
      await settings.setCustomDeviceName("Ankit's Phone");
      await settings.setDuplicateSavePrompt(false);
      await settings.setVoiceLocaleId('hi_IN');

      final reloaded = SettingsProvider();
      await reloaded.load();
      expect(reloaded.themeMode, ThemeMode.dark);
      expect(reloaded.defaultGridColumns, 4);
      expect(reloaded.pinchToZoomEnabled, isFalse);
      expect(reloaded.swipeDrawerEnabled, isFalse);
      expect(reloaded.autoIndexNewScreenshots, isFalse);
      expect(reloaded.customDeviceName, "Ankit's Phone");
      expect(reloaded.duplicateSavePrompt, isFalse);
      expect(reloaded.voiceLocaleId, 'hi_IN');
    });

    test('device name falls back per platform when empty', () async {
      final settings = SettingsProvider();
      await settings.load();
      expect(settings.deviceNameFor('android'), 'Android Device');
      expect(settings.deviceNameFor('windows'), 'Windows PC');

      await settings.setCustomDeviceName('  Pixel 9  ');
      expect(settings.deviceNameFor('android'), 'Pixel 9');
      expect(settings.deviceNameFor('windows'), 'Pixel 9');
    });
  });

  testWidgets('MaterialApp follows the persisted ThemeMode', (tester) async {
    final settings = SettingsProvider();
    await settings.load();

    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: settings,
        child: Consumer<SettingsProvider>(
          builder: (context, value, _) => MaterialApp(
            themeMode: value.themeMode,
            home: Scaffold(
              body: TextButton(
                onPressed: () => value.setThemeMode(ThemeMode.dark),
                child: const Text('switch'),
              ),
            ),
          ),
        ),
      ),
    );

    expect(
      tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
      ThemeMode.system,
    );

    await tester.tap(find.text('switch'));
    await tester.pump();
    expect(
      tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
      ThemeMode.dark,
    );
  });

  group('Re-index / Smart Folder backfill', () {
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

    test('repairs Android 15 hex-hash source apps immediately', () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      final legacy = _item(
        id: 'legacy-hex',
        createdAt: now,
        sourceApp: 'a1b2c3d4e5f6a7b8',
        filePath:
            '/sdcard/Screenshots/Screenshot_20260101-120000_a1b2c3d4e5f6a7b8.png',
        text: 'Invoice total ₹499',
      );
      await DatabaseService.instance.upsertScreenshot(legacy);

      final settings = SettingsProvider();
      await settings.load();
      await settings.setAutoIndexNewScreenshots(false);
      final provider = ScreenshotProvider(
        storage: _FakeStorage(screenshots: _storageFor([legacy])),
        settings: settings,
      );
      provider.useDatabaseForTesting(DatabaseService.instance);
      await provider.initialize();

      final updated = await provider.reindexSmartFolders();
      expect(updated, 1);

      final stored =
          await DatabaseService.instance.getScreenshotById('legacy-hex');
      expect(stored, isNotNull);
      expect(stored!.sourceApp, 'Other');
      expect(stored.smartCategory, 'Receipts');
      expect(stored.deviceType, 'Mobile');

      provider.dispose();
    });

    testWidgets('Settings button triggers the re-index action', (tester) async {
      _useLargeSurface(tester);
      final settings = SettingsProvider();
      await settings.load();
      final provider = _RecordingScreenshotProvider(settings: settings);
      final voice = _MockVoiceService(supported: false);

      await tester.pumpWidget(_settingsApp(settings, provider, voice));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('index-stats')), findsOneWidget);
      expect(find.textContaining('12 indexed'), findsOneWidget);

      await tester.tap(find.byKey(const Key('reindex-button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(provider.reindexCalls, 1);
    });
  });

  group('Voice dictation', () {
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

    testWidgets('mock speech streams into the Home search field',
        (tester) async {
      final now = DateTime.now().millisecondsSinceEpoch;
      final items = [_item(id: 'voice-tile', createdAt: now)];
      final settings = SettingsProvider();
      await settings.load();
      await settings.setAutoIndexNewScreenshots(false);

      late ScreenshotProvider provider;
      await _realAsync(tester, () async {
        await DatabaseService.instance.upsertScreenshots(items);
        provider = ScreenshotProvider(
          storage: _FakeStorage(screenshots: _storageFor(items)),
          settings: settings,
        );
        provider.useDatabaseForTesting(DatabaseService.instance);
        await provider.initialize();
      });

      final voice = _MockVoiceService();
      await tester.pumpWidget(_homeApp(provider, settings, voice));
      await tester.pumpAndSettle(const Duration(seconds: 2));
      // Flush any pending microtasks from HomeScreen initState
      await tester.runAsync(() async {
        await Future<void>.delayed(Duration.zero);
      });

      expect(find.byKey(const Key('home-voice-button')), findsOneWidget);
      await tester.tap(find.byKey(const Key('home-voice-button')));
      await tester.pump();

      voice.emit('invoice total');
      await tester.pump();
      final field = tester.widget<TextField>(
        find.byKey(const Key('search-field')),
      );
      expect(field.controller!.text, 'invoice total');

      voice.emit('invoice total paid', isFinal: true);
      await tester.pump();
      expect(field.controller!.text, 'invoice total paid');

      await tester.pump(const Duration(milliseconds: 200));
      expect(provider.searchQuery, 'invoice total paid');
    });

    testWidgets('mock dictation appends text into the note field',
        (tester) async {
      final voice = _MockVoiceService();
      final provider = ScreenshotProvider(storage: _FakeStorage());

      await tester.pumpWidget(_noteEditorApp(provider, voice));
      await tester.pump();

      expect(find.byKey(const Key('note-voice-button')), findsOneWidget);
      await tester.tap(find.byKey(const Key('note-voice-button')));
      await tester.pump();

      voice.emit('call the landlord');
      await tester.pump();

      final field = tester.widget<TextField>(
        find.byKey(const Key('tag-note-field')),
      );
      expect(field.controller!.text, 'existing call the landlord');

      voice.emit('call the landlord tomorrow', isFinal: true);
      await tester.pump();
      expect(
        field.controller!.text,
        'existing call the landlord tomorrow',
      );
    });
  });

  group('Platform guards', () {
    test('concrete speech service is disabled off Android', () {
      expect(SpeechToTextVoiceInputService().isSupported, isFalse);
    });

    testWidgets('voice controls stay hidden when unsupported', (tester) async {
      final now = DateTime.now().millisecondsSinceEpoch;
      final settings = SettingsProvider();
      await settings.load();
      final provider = ScreenshotProvider(
        storage: _FakeStorage(screenshots: [
          StorageScreenshot(
            id: 'guard-item',
            filePath: '',
            createdAt: DateTime.fromMillisecondsSinceEpoch(now),
            width: 1080,
            height: 1920,
          ),
        ]),
        settings: settings,
      );
      final voice = _MockVoiceService(supported: false);

      await tester.pumpWidget(_homeApp(provider, settings, voice));
      await tester.pumpAndSettle(const Duration(seconds: 2));
      // Flush any pending microtasks from HomeScreen initState
      await tester.runAsync(() async {
        await Future<void>.delayed(Duration.zero);
      });
      expect(find.byKey(const Key('home-voice-button')), findsNothing);

      await tester.pumpWidget(_noteEditorApp(provider, voice));
      await tester.pump();
      expect(find.byKey(const Key('note-voice-button')), findsNothing);
    });

    testWidgets('Settings shows About and hides Windows/voice-only controls',
        (tester) async {
      _useLargeSurface(tester);
      final settings = SettingsProvider();
      await settings.load();
      final provider = _RecordingScreenshotProvider(settings: settings);
      final voice = _MockVoiceService(supported: false);

      await tester.pumpWidget(_settingsApp(settings, provider, voice));
      await tester.pumpAndSettle();

      expect(find.text('SnapSort v1.0.0'), findsOneWidget);
      expect(find.text('Built by Ankit Mishra'), findsOneWidget);
      expect(find.textContaining('100% offline'), findsOneWidget);
      expect(find.byKey(const Key('windows-watched-folders')), findsNothing);
      expect(find.byKey(const Key('voice-locale-picker')), findsNothing);
    });

    testWidgets('Settings voice language picker saves the locale',
        (tester) async {
      _useLargeSurface(tester);
      final settings = SettingsProvider();
      await settings.load();
      final provider = _RecordingScreenshotProvider(settings: settings);
      final voice = _MockVoiceService(
        locales: const [
          VoiceLocale('en_US', 'English (US)'),
          VoiceLocale('hi_IN', 'Hindi (India)'),
        ],
      );

      await tester.pumpWidget(_settingsApp(settings, provider, voice));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('voice-locale-picker')), findsOneWidget);
      await tester.tap(find.byKey(const Key('voice-locale-picker')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Hindi (India)').last);
      await tester.pumpAndSettle();

      expect(settings.voiceLocaleId, 'hi_IN');
    });
  });

  testWidgets('Home applies the persisted default grid columns on startup',
      (tester) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final items = [
      for (var i = 0; i < 4; i++) _item(id: 'grid-$i', createdAt: now - i),
    ];
    final settings = SettingsProvider();
    await settings.load();
    await settings.setDefaultGridColumns(4);
    await settings.setAutoIndexNewScreenshots(false);

    final provider = ScreenshotProvider(
      storage: _FakeStorage(screenshots: _storageFor(items)),
      settings: settings,
    );
    provider.useDatabaseForTesting(DatabaseService.instance);
    late Database db;
    await _realAsync(tester, () async {
      db = await databaseFactory.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(
          version: AppConstants.dbVersion,
          onCreate: (db, version) => DatabaseService.createSchema(db),
        ),
      );
      DatabaseService.instance.useDatabase(db);
      await DatabaseService.instance.upsertScreenshots(items);
      await provider.initialize();
    });
    addTearDown(() async {
      provider.dispose();
      await db.close();
    });

    await tester.pumpWidget(
      _homeApp(provider, settings, _MockVoiceService(supported: false)),
    );
    await tester.pumpAndSettle(const Duration(seconds: 2));
    // Flush any pending microtasks from HomeScreen initState
    await tester.runAsync(() async {
      await Future<void>.delayed(Duration.zero);
    });

    expect(_gridColumns(tester), 4);
  });
}
