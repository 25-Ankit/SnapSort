// Widget tests for responsive layout rendering at phone and desktop widths.
// Core filtering/tag/note logic is covered by unit tests in database_service_test.dart
// and smart_filter_test.dart.

import 'dart:ui' as ui;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:snap_index/data/models/screenshot_item.dart';
import 'package:snap_index/state/screenshot_provider.dart';
import 'package:snap_index/services/storage/screenshot_storage.dart';
import 'package:snap_index/ui/screens/home_screen.dart';
import 'package:snap_index/ui/screens/viewer_screen.dart';
import 'package:snap_index/ui/widgets/smart_sidebar.dart';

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
  Future<List<StorageScreenshot>> listScreenshots() async => [];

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

ScreenshotProvider buildTestProvider() {
  return ScreenshotProvider(storage: _FakeStorage());
}

Widget buildTestApp(
  Widget child, {
  required double width,
  required double height,
  required ScreenshotProvider provider,
}) {
  return MediaQuery(
    data: MediaQueryData(
      size: ui.Size(width, height),
      platformBrightness: Brightness.light,
    ),
    child: ChangeNotifierProvider.value(
      value: provider,
      child: MaterialApp(
        home: Scaffold(body: child),
      ),
    ),
  );
}

void main() {
  testWidgets('SmartSidebar renders at wide screen (1280px)', (tester) async {
    final provider = buildTestProvider();
    await tester.pumpWidget(
      buildTestApp(
        const SmartSidebar(),
        width: 1280,
        height: 800,
        provider: provider,
      ),
    );
    expect(find.byType(SmartSidebar), findsOneWidget);
  });

  testWidgets('SmartSidebar renders at compact screen (360px)', (tester) async {
    final provider = buildTestProvider();
    await tester.pumpWidget(
      buildTestApp(
        const SmartSidebar(),
        width: 360,
        height: 640,
        provider: provider,
      ),
    );
    expect(find.byType(SmartSidebar), findsOneWidget);
  });

  testWidgets('HomeScreen renders at wide screen (1280px)', (tester) async {
    final provider = buildTestProvider();
    await tester.pumpWidget(
      buildTestApp(
        const HomeScreen(),
        width: 1280,
        height: 800,
        provider: provider,
      ),
    );
    expect(find.byType(HomeScreen), findsOneWidget);
  });

  testWidgets('HomeScreen renders at compact screen (360px)', (tester) async {
    final provider = buildTestProvider();
    await tester.pumpWidget(
      buildTestApp(
        const HomeScreen(),
        width: 360,
        height: 640,
        provider: provider,
      ),
    );
    expect(find.byType(HomeScreen), findsOneWidget);
  });

  testWidgets('ViewerScreen renders category and app badge', (tester) async {
    final items = [
      ScreenshotItem(
        assetId: 'badge-1',
        createdAt: DateTime.now().millisecondsSinceEpoch,
        width: 1080,
        height: 1920,
        sourceApp: 'WhatsApp',
        deviceType: 'Mobile',
        smartCategory: 'Receipts',
        extractedText: 'Total ₹500',
        detectedUrls: const [],
        hasLinks: false,
        tags: const [],
        note: '',
        indexedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    ];
    final provider = buildTestProvider();
    await tester.pumpWidget(
      buildTestApp(
        ViewerScreen(initialIndex: 0, items: items),
        width: 1280,
        height: 800,
        provider: provider,
      ),
    );
    expect(find.byType(ViewerScreen), findsOneWidget);
    expect(find.text('WhatsApp'), findsOneWidget);
  });
}