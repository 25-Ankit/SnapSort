// Windows Photos & Videos adapter tests using a temp directory and generated
// ISO-BMFF metadata (no native video plugin needed).

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:snap_index/services/storage/media_metadata.dart';
import 'package:snap_index/services/storage/windows_media_adapter.dart';

Uint8List _box(String type, Uint8List payload) {
  final out = Uint8List(8 + payload.length);
  final data = ByteData.sublistView(out);
  data.setUint32(0, out.length);
  out.setRange(4, 8, type.codeUnits);
  out.setRange(8, out.length, payload);
  return out;
}

Uint8List _mp4Bytes({required int durationMs}) {
  final payload = Uint8List(20);
  final data = ByteData.sublistView(payload);
  // version 0 + flags, creation, modification, timescale, duration.
  data.setUint32(12, 1000);
  data.setUint32(16, durationMs);
  return _box('moov', _box('mvhd', payload));
}

void main() {
  late Directory dir;
  late WindowsMediaAdapter adapter;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('snapsort_media_');
    adapter = WindowsMediaAdapter(roots: [dir.path]);
  });

  tearDown(() async {
    await adapter.dispose();
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  test('lists images and videos recursively with metadata', () async {
    final nested = Directory('${dir.path}/Camera Roll')
      ..createSync(recursive: true);
    await File('${nested.path}/photo.png').writeAsBytes(
      img.encodePng(img.Image(width: 80, height: 40)),
    );
    final videoFile = File('${nested.path}/clip.mp4');
    await videoFile.writeAsBytes(_mp4Bytes(durationMs: 128000));
    await File('${dir.path}/notes.txt').writeAsString('ignored');

    final results = await adapter.listMedia();
    expect(results, hasLength(2));

    final photo = results.singleWhere((item) => !item.isVideo);
    expect(photo.width, 80);
    expect(photo.height, 40);
    expect(photo.mimeType, 'image/png');
    expect(photo.filePath, endsWith('photo.png'));

    final video = results.singleWhere((item) => item.isVideo);
    expect(video.durationMs, 128000);
    expect(video.mimeType, 'video/mp4');
    expect(video.fileSize, greaterThan(0));
    expect(video.filePath, endsWith('clip.mp4'));
  });

  test('probes mp4 duration directly', () async {
    final videoFile = File('${dir.path}/probe.mp4');
    await videoFile.writeAsBytes(_mp4Bytes(durationMs: 7732000));

    expect(await readMp4DurationMs(videoFile), 7732000);
  });

  test('loads image thumbnails, skips video posters, and deletes files',
      () async {
    final photoFile = File('${dir.path}/thumb.png');
    await photoFile.writeAsBytes(
      img.encodePng(img.Image(width: 64, height: 32)),
    );
    final videoFile = File('${dir.path}/delete.mp4');
    await videoFile.writeAsBytes(_mp4Bytes(durationMs: 1000));

    final results = await adapter.listMedia();
    final photo = results.singleWhere((item) => !item.isVideo);
    final video = results.singleWhere((item) => item.isVideo);

    final thumbnail = await adapter.loadThumbnail(photo.id, size: 16);
    expect(thumbnail, isNotNull);
    expect(thumbnail!.isNotEmpty, isTrue);
    expect(await adapter.loadThumbnail(video.id, size: 16), isNull);

    expect(await adapter.getFilePath(video.id), videoFile.path);
    expect(await adapter.delete(video.id), isTrue);
    expect(await videoFile.exists(), isFalse);
    expect(await adapter.delete(video.id), isFalse);
  });
}
