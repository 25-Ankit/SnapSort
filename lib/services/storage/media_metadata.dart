// Lightweight media metadata helpers that do not require native video plugins.
//
// Windows cannot ask photo_manager for a video's duration, so we read the
// ISO-BMFF `moov/mvhd` box directly. This keeps the grid badge populated for
// the common phone formats (MP4/MOV/M4V) without starting a player per tile.

import 'dart:io';
import 'dart:typed_data';

/// Reads a video duration in milliseconds from an MP4/MOV/M4V file.
///
/// Returns 0 when the container is unsupported or malformed.
Future<int> readMp4DurationMs(File file) async {
  RandomAccessFile? handle;
  try {
    handle = await file.open();
    final length = await handle.length();
    var offset = 0;

    while (offset + 8 <= length) {
      await handle.setPosition(offset);
      final header = await handle.read(8);
      if (header.length < 8) break;
      final data = ByteData.sublistView(header);
      var boxSize = data.getUint32(0);
      final type = String.fromCharCodes(header.sublist(4, 8));
      var headerSize = 8;

      if (boxSize == 1) {
        if (offset + 16 > length) break;
        final extended = await handle.read(8);
        if (extended.length < 8) break;
        boxSize = ByteData.sublistView(extended).getUint64(0);
        headerSize = 16;
      } else if (boxSize == 0) {
        boxSize = length - offset;
      }

      if (boxSize < headerSize || offset + boxSize > length) break;

      if (type == 'moov') {
        final content = await handle.read(boxSize - headerSize);
        return _durationFromMoov(content);
      }
      offset += boxSize;
    }
  } catch (_) {
    // Unsupported container or unreadable file.
  } finally {
    await handle?.close();
  }
  return 0;
}

int _durationFromMoov(Uint8List content) {
  final data = ByteData.sublistView(content);
  var offset = 0;
  while (offset + 8 <= content.length) {
    var size = data.getUint32(offset);
    final type = String.fromCharCodes(
      content.sublist(offset + 4, offset + 8),
    );
    var headerSize = 8;
    if (size == 1) {
      if (offset + 16 > content.length) break;
      size = data.getUint64(offset + 8);
      headerSize = 16;
    } else if (size == 0) {
      size = content.length - offset;
    }
    if (size < headerSize || offset + size > content.length) break;

    if (type == 'mvhd') {
      return _durationFromMvhd(
        content,
        offset + headerSize,
        offset + size,
      );
    }
    offset += size;
  }
  return 0;
}

int _durationFromMvhd(Uint8List content, int start, int end) {
  if (start + 4 > end) return 0;
  final version = content[start];
  final data = ByteData.sublistView(content);
  try {
    if (version == 1) {
      if (start + 32 > end) return 0;
      final timescale = data.getUint32(start + 20);
      final duration = data.getUint64(start + 24);
      if (timescale == 0) return 0;
      return (duration * 1000 / timescale).round();
    }
    if (start + 20 > end) return 0;
    final timescale = data.getUint32(start + 12);
    final duration = data.getUint32(start + 16);
    if (timescale == 0) return 0;
    return (duration * 1000 / timescale).round();
  } catch (_) {
    return 0;
  }
}
