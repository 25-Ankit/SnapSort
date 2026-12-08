// Chronological date buckets and exact timestamp formatting for gallery UI.
//
// Buckets are built from the already-sorted (newest-first) item list so the UI
// only needs one pass and never reorders the user's screenshots.

import 'package:snap_index/data/models/screenshot_item.dart';

const List<String> _shortMonths = <String>[
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

/// `6 Dec 2026 · 7:55 PM`
String formatFullTimestamp(DateTime date) {
  final local = date.toLocal();
  final hour12 = local.hour % 12 == 0 ? 12 : local.hour % 12;
  final minute = local.minute.toString().padLeft(2, '0');
  final period = local.hour < 12 ? 'AM' : 'PM';
  return '${local.day} ${_shortMonths[local.month - 1]} ${local.year}'
      ' · $hour12:$minute $period';
}

/// Header label for a gallery date: `Today`, `Yesterday`, `6 Dec`, or
/// `6 Dec 2025` for prior years.
String dateHeaderLabel(DateTime date, {DateTime? now}) {
  final local = date.toLocal();
  final reference = (now ?? DateTime.now()).toLocal();
  final day = DateTime(local.year, local.month, local.day);
  final today = DateTime(reference.year, reference.month, reference.day);
  final yesterday = DateTime(today.year, today.month, today.day - 1);

  if (_isSameDate(day, today)) return 'Today';
  if (_isSameDate(day, yesterday)) return 'Yesterday';
  if (local.year == reference.year) {
    return '${local.day} ${_shortMonths[local.month - 1]}';
  }
  return '${local.day} ${_shortMonths[local.month - 1]} ${local.year}';
}

bool _isSameDate(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

/// One gallery date section with its items and their indexes in the original
/// newest-first list (needed for viewer navigation and focus state).
class DatedScreenshotBucket {
  DatedScreenshotBucket({
    required this.date,
    required this.label,
    required this.entries,
  });

  final DateTime date;
  final String label;
  final List<DatedScreenshotEntry> entries;

  String get key => '${date.year}-${date.month}-${date.day}';
}

class DatedScreenshotEntry {
  const DatedScreenshotEntry({required this.item, required this.index});

  final ScreenshotItem item;
  final int index;
}

List<DatedScreenshotBucket> groupScreenshotsByDate(
  List<ScreenshotItem> items, {
  DateTime? now,
}) {
  final bucketsByKey = <String, DatedScreenshotBucket>{};
  final buckets = <DatedScreenshotBucket>[];

  for (var index = 0; index < items.length; index++) {
    final item = items[index];
    final local = DateTime.fromMillisecondsSinceEpoch(item.createdAt).toLocal();
    final key = '${local.year}-${local.month}-${local.day}';
    var bucket = bucketsByKey[key];
    if (bucket == null) {
      bucket = DatedScreenshotBucket(
        date: local,
        label: dateHeaderLabel(local, now: now),
        entries: <DatedScreenshotEntry>[],
      );
      bucketsByKey[key] = bucket;
      buckets.add(bucket);
    }
    bucket.entries.add(DatedScreenshotEntry(item: item, index: index));
  }

  return buckets;
}
