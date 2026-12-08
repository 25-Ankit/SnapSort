// Phase 2 model/format unit tests: no Flutter plugin or database needed.

import 'package:flutter_test/flutter_test.dart';
import 'package:snap_index/core/media_format.dart';
import 'package:snap_index/data/models/media_item.dart';

void main() {
  group('MediaItem', () {
    test('round-trips all metadata columns through toMap/fromMap', () {
      const item = MediaItem(
        id: 'asset-1',
        path: '/camera/IMG_0001.MOV',
        mediaType: MediaType.video,
        createdAt: 1764800000000,
        fileSize: 73400320,
        width: 3840,
        height: 2160,
        durationMs: 7732000,
        cameraModel: 'Apple iPhone 15',
        mimeType: 'video/quicktime',
        sha256: null,
      );

      final restored = MediaItem.fromMap(item.toMap());

      expect(restored.id, item.id);
      expect(restored.path, item.path);
      expect(restored.mediaType, MediaType.video);
      expect(restored.isVideo, isTrue);
      expect(restored.createdAt, item.createdAt);
      expect(restored.fileSize, item.fileSize);
      expect(restored.width, 3840);
      expect(restored.height, 2160);
      expect(restored.durationMs, 7732000);
      expect(restored.cameraModel, 'Apple iPhone 15');
      expect(restored.mimeType, 'video/quicktime');
      expect(restored.sha256, isNull);
      expect(restored.isHighResolution, isTrue);
      expect(restored.isLargeFile, isTrue);
    });

    test('unknown media_type falls back to image', () {
      final item = MediaItem.fromMap({
        'id': 'image-1',
        'created_at': 1,
        'media_type': 'gif',
      });
      expect(item.mediaType, MediaType.image);
      expect(item.isVideo, isFalse);
    });
  });

  group('media formatting', () {
    test('renders the roadmap duration badge example', () {
      expect(formatVideoDuration(7732000), '▶ 2:08:52');
      expect(formatVideoDuration(128000), '▶ 2:08');
      expect(formatVideoDuration(0), '▶');
    });

    test('formats playback positions and file sizes', () {
      expect(formatPlaybackPosition(const Duration(seconds: 7732)), '2:08:52');
      expect(formatPlaybackPosition(const Duration(seconds: 128)), '2:08');
      expect(formatFileSize(50 * 1024 * 1024 + 1), '50.0 MB');
      expect(formatFileSize(0), '—');
    });
  });
}
