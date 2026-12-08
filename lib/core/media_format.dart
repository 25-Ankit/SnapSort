// Human-readable media labels shared by the Photos & Videos grid and viewer.

/// Formats a video duration as `▶ 2:08:52` / `▶ 2:08`.
///
/// Unknown durations still render the play glyph so stock video files always
/// carry a clear video badge.
String formatVideoDuration(int durationMs) {
  if (durationMs <= 0) return '▶';
  final totalSeconds = (durationMs / 1000).round();
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  final twoDigitSeconds = seconds.toString().padLeft(2, '0');
  if (hours > 0) {
    final twoDigitMinutes = minutes.toString().padLeft(2, '0');
    return '▶ $hours:$twoDigitMinutes:$twoDigitSeconds';
  }
  return '▶ $minutes:$twoDigitSeconds';
}

/// Formats a playback position without the play glyph.
String formatPlaybackPosition(Duration position) {
  final totalSeconds = position.inSeconds;
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  final twoDigitSeconds = seconds.toString().padLeft(2, '0');
  if (hours > 0) {
    final twoDigitMinutes = minutes.toString().padLeft(2, '0');
    return '$hours:$twoDigitMinutes:$twoDigitSeconds';
  }
  return '$minutes:$twoDigitSeconds';
}

/// Compact file size for metadata sheets (for example `51.2 MB`).
String formatFileSize(int bytes) {
  if (bytes <= 0) return '—';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  final decimals = unit == 0 ? 0 : 1;
  return '${value.toStringAsFixed(decimals)} ${units[unit]}';
}
