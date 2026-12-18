// Phase 0 verification: accent/AMOLED persistence, theme generation, the
// shared zoomable viewer, and the reusable pinch-to-resize grid detector.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:snap_index/core/theme.dart';
import 'package:snap_index/state/screenshot_provider.dart';
import 'package:snap_index/state/settings_provider.dart';
import 'package:snap_index/ui/screens/settings_screen.dart';
import 'package:snap_index/ui/widgets/pinch_to_resize_grid.dart';
import 'package:snap_index/ui/widgets/zoomable_image.dart';

class _StubScreenshotProvider extends ScreenshotProvider {
  _StubScreenshotProvider({required SettingsProvider settings})
      : super(settings: settings);

  @override
  Future<IndexStats> loadIndexStats() async =>
      const IndexStats(indexed: 12, pending: 3);
}

class _PinchHarness extends StatefulWidget {
  const _PinchHarness({required this.initialColumns});

  final int initialColumns;

  @override
  State<_PinchHarness> createState() => _PinchHarnessState();
}

class _PinchHarnessState extends State<_PinchHarness> {
  late int columns = widget.initialColumns;
  final List<int> changes = <int>[];
  bool pinchActive = false;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        body: PinchToResizeGrid(
          detectorKey: const Key('pinch-test-detector'),
          columns: columns,
          minColumns: 2,
          maxColumns: 5,
          onColumnsChanged: (next) {
            changes.add(next);
            setState(() => columns = next);
          },
          onPinchActiveChanged: (active) => pinchActive = active,
          child: const SizedBox.expand(),
        ),
      ),
    );
  }
}

void _pinch(
  WidgetTester tester, {
  required double scale,
}) {
  final listener = tester.widget<Listener>(
    find.byKey(const Key('pinch-test-detector')),
  );
  listener.onPointerDown!(
    const PointerDownEvent(pointer: 1, position: Offset(100, 400)),
  );
  listener.onPointerDown!(
    const PointerDownEvent(pointer: 2, position: Offset(300, 400)),
  );
  final movedX = 100 + 200 * scale;
  listener.onPointerMove!(
    PointerMoveEvent(pointer: 2, position: Offset(movedX, 400)),
  );
  listener.onPointerUp!(
    const PointerUpEvent(pointer: 1, position: Offset(100, 400)),
  );
  listener.onPointerUp!(
    PointerUpEvent(pointer: 2, position: Offset(movedX, 400)),
  );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('SettingsProvider accent + AMOLED persistence', () {
    test('defaults to Default Indigo with AMOLED disabled', () async {
      final settings = SettingsProvider();
      await settings.load();

      expect(settings.themeColorKey, AppTheme.defaultThemeColorKey);
      expect(settings.themeAccent.label, 'Default Indigo');
      expect(settings.amoledDark, isFalse);
    });

    test('persists accent and AMOLED across provider instances', () async {
      final settings = SettingsProvider();
      await settings.load();
      await settings.setThemeColorKey('emerald');
      await settings.setAmoledDark(true);

      final reloaded = SettingsProvider();
      await reloaded.load();
      expect(reloaded.themeColorKey, 'emerald');
      expect(reloaded.themeAccent.label, 'Emerald');
      expect(reloaded.amoledDark, isTrue);
    });

    test('unknown persisted accents fall back to Default Indigo', () async {
      SharedPreferences.setMockInitialValues({
        'snapsort.theme_color': 'not_a_preset',
        'snapsort.amoled_dark': true,
      });
      final settings = SettingsProvider();
      await settings.load();

      expect(settings.themeColorKey, AppTheme.defaultThemeColorKey);
      expect(settings.amoledDark, isTrue);
    });
  });

  group('Settings appearance controls', () {
    testWidgets('swatches and AMOLED toggle repaint the live themes',
        (tester) async {
      tester.view.physicalSize = const Size(900, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final settings = SettingsProvider();
      await settings.load();
      final ScreenshotProvider screenshots =
          _StubScreenshotProvider(settings: settings);
      addTearDown(screenshots.dispose);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: settings),
            ChangeNotifierProvider.value(value: screenshots),
          ],
          child: Consumer<SettingsProvider>(
            builder: (context, value, _) {
              return MaterialApp(
                theme: AppTheme.buildTheme(
                  brightness: Brightness.light,
                  themeColorKey: value.themeColorKey,
                ),
                darkTheme: AppTheme.buildTheme(
                  brightness: Brightness.dark,
                  themeColorKey: value.themeColorKey,
                  amoledDark: value.amoledDark,
                ),
                themeMode: value.themeMode,
                home: const SettingsScreen(),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('theme-color-picker')), findsOneWidget);
      expect(find.byKey(const Key('amoled-pure-black-switch')), findsOneWidget);

      await tester.tap(find.byKey(const Key('theme-color-rose')));
      await tester.pump();
      expect(settings.themeColorKey, 'rose');

      final themed = tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(
        themed.theme!.colorScheme.primary,
        AppTheme.buildTheme(
          brightness: Brightness.light,
          themeColorKey: 'rose',
        ).colorScheme.primary,
      );

      await tester.tap(find.byKey(const Key('amoled-pure-black-switch')));
      await tester.pump();
      expect(settings.amoledDark, isTrue);

      final amoled = tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(amoled.darkTheme!.colorScheme.surface, Colors.black);
    });
  });

  group('AppTheme', () {
    test('ships sixteen curated accent presets', () {
      final keys = AppTheme.accents.map((accent) => accent.key).toSet();
      expect(AppTheme.accents, hasLength(16));
      expect(keys, hasLength(16));
      expect(
        AppTheme.accents.map((accent) => accent.label),
        containsAll(<String>[
          'Default Indigo',
          'Ocean Blue',
          'Cyan',
          'Teal',
          'Emerald',
          'Lime',
          'Amber',
          'Orange',
          'Coral',
          'Crimson',
          'Rose',
          'Magenta',
          'Purple',
          'Deep Violet',
          'Monochrome Slate',
          'Bronze/Gold',
        ]),
      );
    });

    test('accent presets produce different primary colors', () {
      final ocean = AppTheme.buildTheme(
        brightness: Brightness.light,
        themeColorKey: 'ocean_blue',
      );
      final rose = AppTheme.buildTheme(
        brightness: Brightness.light,
        themeColorKey: 'rose',
      );

      expect(ocean.colorScheme.primary, isNot(rose.colorScheme.primary));
    });

    test('AMOLED dark mode uses pure black surfaces', () {
      final amoled = AppTheme.buildTheme(
        brightness: Brightness.dark,
        amoledDark: true,
      );
      final standard = AppTheme.buildTheme(brightness: Brightness.dark);

      expect(amoled.colorScheme.surface, Colors.black);
      expect(amoled.scaffoldBackgroundColor, Colors.black);
      expect(standard.colorScheme.surface, isNot(Colors.black));
      expect(standard.scaffoldBackgroundColor, isNot(Colors.black));
    });

    test('AMOLED flag does not affect light mode', () {
      final light = AppTheme.buildTheme(
        brightness: Brightness.light,
        amoledDark: true,
      );
      expect(light.colorScheme.surface, isNot(Colors.black));
      expect(light.scaffoldBackgroundColor, isNot(Colors.black));
    });
  });

  group('ZoomableImage', () {
    testWidgets('double tap zooms to 2.5x and back to identity',
        (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 300,
                height: 300,
                child: ZoomableImage(
                  child: SizedBox.expand(
                    child: ColoredBox(color: Colors.blue),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      final center = tester.getCenter(find.byType(ZoomableImage));
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tapAt(center);
      await tester.pumpAndSettle();

      final state = tester.state<ZoomableImageState>(
        find.byType(ZoomableImage),
      );
      expect(state.scale, closeTo(2.5, 0.01));

      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tapAt(center);
      await tester.pumpAndSettle();
      expect(state.scale, closeTo(1.0, 0.01));
    });

    testWidgets('reset token returns the image to 1.0x', (tester) async {
      Widget build(int token) {
        return MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 300,
                height: 300,
                child: ZoomableImage(
                  resetToken: token,
                  child: const SizedBox.expand(
                    child: ColoredBox(color: Colors.blue),
                  ),
                ),
              ),
            ),
          ),
        );
      }

      await tester.pumpWidget(build(0));
      final center = tester.getCenter(find.byType(ZoomableImage));
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tapAt(center);
      await tester.pumpAndSettle();

      final state = tester.state<ZoomableImageState>(
        find.byType(ZoomableImage),
      );
      expect(state.scale, greaterThan(1.0));

      await tester.pumpWidget(build(1));
      await tester.pumpAndSettle();
      expect(state.scale, closeTo(1.0, 0.01));
    });
  });

  group('PinchToResizeGrid', () {
    testWidgets('pinch in increments one step and reports pinch activity',
        (tester) async {
      await tester.pumpWidget(const _PinchHarness(initialColumns: 2));
      await tester.pump();

      final state = tester.state<_PinchHarnessState>(
        find.byType(_PinchHarness),
      );
      _pinch(tester, scale: 0.5);
      await tester.pump();

      expect(state.columns, 3);
      expect(state.changes, [3]);
      expect(state.pinchActive, isFalse, reason: 'all pointers lifted');
    });

    testWidgets('pinch out decrements toward the two-column floor',
        (tester) async {
      await tester.pumpWidget(const _PinchHarness(initialColumns: 3));
      await tester.pump();

      final state = tester.state<_PinchHarnessState>(
        find.byType(_PinchHarness),
      );

      _pinch(tester, scale: 1.5);
      await tester.pump();
      expect(state.columns, 2);

      _pinch(tester, scale: 1.5);
      await tester.pump();
      expect(state.columns, 2, reason: 'clamped at two columns');
      expect(state.changes, [2]);
    });

    testWidgets('pinch in clamps at five columns', (tester) async {
      await tester.pumpWidget(const _PinchHarness(initialColumns: 5));
      await tester.pump();

      final state = tester.state<_PinchHarnessState>(
        find.byType(_PinchHarness),
      );
      _pinch(tester, scale: 0.5);
      await tester.pump();

      expect(state.columns, 5);
      expect(state.changes, isEmpty);
    });

    testWidgets('a single pointer never changes columns', (tester) async {
      await tester.pumpWidget(const _PinchHarness(initialColumns: 2));
      await tester.pump();

      final state = tester.state<_PinchHarnessState>(
        find.byType(_PinchHarness),
      );
      final listener = tester.widget<Listener>(
        find.byKey(const Key('pinch-test-detector')),
      );
      listener.onPointerDown!(
        const PointerDownEvent(pointer: 1, position: Offset(100, 400)),
      );
      listener.onPointerMove!(
        const PointerMoveEvent(pointer: 1, position: Offset(300, 400)),
      );
      listener.onPointerUp!(
        const PointerUpEvent(pointer: 1, position: Offset(300, 400)),
      );
      await tester.pump();

      expect(state.columns, 2);
      expect(state.changes, isEmpty);
    });
  });
}
