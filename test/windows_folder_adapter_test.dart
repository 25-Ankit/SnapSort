// Tests for the Windows folder adapter using a temp directory.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:snap_index/services/storage/windows_folder_adapter.dart';

void main() {
  late Directory dir;
  late WindowsFolderAdapter adapter;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('snapsort_win_');
    adapter = WindowsFolderAdapter(
      screenshotsFolder: dir.path,
      watchDebounce: const Duration(milliseconds: 50),
    );
  });

  tearDown(() async {
    await adapter.dispose();
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  Future<File> writePng(
    Directory folder,
    String name, {
    int width = 40,
    int height = 20,
  }) async {
    final file = File('${folder.path}/$name');
    await file.writeAsBytes(
      img.encodePng(img.Image(width: width, height: height)),
    );
    return file;
  }

  test('lists images, decodes dimensions, and ignores non-images', () async {
    await writePng(dir, 'Screenshot_20260101-120000_Chrome.png');
    await File('${dir.path}/notes.txt').writeAsString('not an image');

    final results = await adapter.listScreenshots();

    expect(results, hasLength(1));
    final item = results.single;
    expect(item.id, item.filePath);
    expect(item.filePath, endsWith('Screenshot_20260101-120000_Chrome.png'));
    expect(item.width, 40);
    expect(item.height, 20);
    expect(item.createdAt, isA<DateTime>());
  });

  test('loads a thumbnail and deletes the underlying file', () async {
    final file = await writePng(dir, 'shot.png', width: 64, height: 32);
    final results = await adapter.listScreenshots();
    final id = results.single.id;

    final thumbnail = await adapter.loadThumbnail(id, size: 16);
    expect(thumbnail, isNotNull);
    expect(thumbnail!.isNotEmpty, isTrue);

    expect(await adapter.getFilePath(id), file.path);
    expect(await adapter.delete(id), isTrue);
    expect(await file.exists(), isFalse);
    expect(await adapter.delete(id), isFalse);
  });

  test('includes extra folders without duplicating results', () async {
    final extra = await Directory.systemTemp.createTemp('snapsort_extra_');
    addTearDown(() async {
      if (await extra.exists()) await extra.delete(recursive: true);
    });
    final adapterWithExtra = WindowsFolderAdapter(
      screenshotsFolder: dir.path,
      extraFolders: [extra.path, dir.path],
    );
    addTearDown(adapterWithExtra.dispose);

    await writePng(dir, 'main.png');
    await writePng(extra, 'extra.png', width: 10, height: 10);

    final results = await adapterWithExtra.listScreenshots();
    expect(
      results.map((e) => e.filePath),
      contains(endsWith('extra.png')),
    );
    expect(
      results.where((e) => e.filePath.endsWith('main.png')),
      hasLength(1),
    );
  });

  test('emits a debounced change when a file is added', () async {
    await adapter.listScreenshots(); // Starts the directory watchers.
    await Future.delayed(const Duration(milliseconds: 100));

    final change = adapter.changes.first;
    await writePng(dir, 'new.png');
    await change.timeout(const Duration(seconds: 5));
  });
}
