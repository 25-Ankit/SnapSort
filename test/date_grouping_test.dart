// Date bucket labels, exact timestamps, and newest-first grouping.

import 'package:flutter_test/flutter_test.dart';
import 'package:snap_index/core/date_grouping.dart';
import 'package:snap_index/data/models/screenshot_item.dart';

ScreenshotItem _item(String id, DateTime createdAt) {
  return ScreenshotItem(
    assetId: id,
    createdAt: createdAt.millisecondsSinceEpoch,
    extractedText: '',
    detectedUrls: const [],
    hasLinks: false,
    indexedAt: createdAt.millisecondsSinceEpoch,
  );
}

void main() {
  group('dateHeaderLabel', () {
    final now = DateTime(2026, 12, 8, 15, 30);

    test('labels today and yesterday', () {
      expect(
        dateHeaderLabel(DateTime(2026, 12, 8, 0, 5), now: now),
        'Today',
      );
      expect(
        dateHeaderLabel(DateTime(2026, 12, 7, 23, 59), now: now),
        'Yesterday',
      );
    });

    test('omits the year for earlier dates in the same year', () {
      expect(dateHeaderLabel(DateTime(2026, 12, 6), now: now), '6 Dec');
      expect(dateHeaderLabel(DateTime(2026, 1, 3), now: now), '3 Jan');
    });

    test('includes the year for prior years', () {
      expect(
        dateHeaderLabel(DateTime(2025, 12, 6), now: now),
        '6 Dec 2025',
      );
    });
  });

  group('formatFullTimestamp', () {
    test('renders day, month, year, and 12-hour time', () {
      expect(
        formatFullTimestamp(DateTime(2026, 12, 6, 19, 55)),
        '6 Dec 2026 · 7:55 PM',
      );
    });

    test('handles midnight and noon', () {
      expect(
        formatFullTimestamp(DateTime(2026, 12, 6, 0, 5)),
        '6 Dec 2026 · 12:05 AM',
      );
      expect(
        formatFullTimestamp(DateTime(2026, 12, 6, 12, 0)),
        '6 Dec 2026 · 12:00 PM',
      );
    });
  });

  group('groupScreenshotsByDate', () {
    test('keeps newest-first order and original indexes', () {
      final now = DateTime(2026, 12, 8, 15, 30);
      final items = [
        _item('today-new', DateTime(2026, 12, 8, 14, 0)),
        _item('today-old', DateTime(2026, 12, 8, 9, 0)),
        _item('yesterday', DateTime(2026, 12, 7, 20, 0)),
        _item('last-year', DateTime(2025, 12, 6, 20, 0)),
      ];

      final buckets = groupScreenshotsByDate(items, now: now);

      expect(buckets.map((b) => b.label), ['Today', 'Yesterday', '6 Dec 2025']);
      expect(buckets[0].entries.map((e) => e.index), [0, 1]);
      expect(buckets[0].entries.map((e) => e.item.assetId),
          ['today-new', 'today-old']);
      expect(buckets[1].entries.single.index, 2);
      expect(buckets[2].entries.single.index, 3);
    });

    test('returns no buckets for an empty list', () {
      expect(groupScreenshotsByDate(const [], now: DateTime(2026)), isEmpty);
    });
  });
}
