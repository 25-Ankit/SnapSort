// Unit tests for Smart Filter state and combined FTS4 + filter logic.

import 'package:flutter_test/flutter_test.dart';
import 'package:snap_index/data/models/smart_filter.dart';

void main() {
  group('SmartFilter', () {
    test('default filter is empty', () {
      const filter = SmartFilter();
      expect(filter.isDefault, isTrue);
      expect(filter.hasActiveFilters, isFalse);
    });

    test('query only does not count as active filter', () {
      const filter = SmartFilter(query: 'test');
      expect(filter.hasActiveFilters, isFalse);
      expect(filter.isDefault, isFalse);
    });

    test('smartCategory filter counts as active', () {
      const filter = SmartFilter(smartCategory: SmartCategory.receipts);
      expect(filter.hasActiveFilters, isTrue);
    });

    test('deviceType filter counts as active', () {
      const filter = SmartFilter(deviceType: DeviceType.mobile);
      expect(filter.hasActiveFilters, isTrue);
    });

    test('sourceApp filter counts as active', () {
      final filter = SmartFilter(sourceApp: SourceAppFilter.app('WhatsApp', 5));
      expect(filter.hasActiveFilters, isTrue);
    });

    test('hasLinks filter counts as active', () {
      const filter = SmartFilter(hasLinks: true);
      expect(filter.hasActiveFilters, isTrue);
    });

    test('recentOnly filter counts as active', () {
      const filter = SmartFilter(recentOnly: true);
      expect(filter.hasActiveFilters, isTrue);
      expect(filter.isDefault, isFalse);
    });

    test('copyWith updates individual fields', () {
      var filter = const SmartFilter();
      filter = filter.copyWith(query: 'test');
      expect(filter.query, 'test');
      expect(filter.smartCategory, SmartCategory.all);

      filter = filter.copyWith(smartCategory: SmartCategory.codeLinks);
      expect(filter.smartCategory, SmartCategory.codeLinks);

      filter = filter.copyWith(deviceType: DeviceType.desktop);
      expect(filter.deviceType, DeviceType.desktop);

      filter = filter.copyWith(sourceApp: SourceAppFilter.app('Chrome', 10));
      expect(filter.sourceApp.value, 'Chrome');
      expect(filter.sourceApp.count, 10);

      filter = filter.copyWith(hasLinks: true);
      expect(filter.hasLinks, isTrue);

      filter = filter.copyWith(recentOnly: true);
      expect(filter.recentOnly, isTrue);
    });

    test('copyWith toggles hasLinks and recentOnly back off', () {
      const filter = SmartFilter(hasLinks: true, recentOnly: true);
      final cleared = filter.copyWith(hasLinks: false, recentOnly: false);
      expect(cleared.hasLinks, isFalse);
      expect(cleared.recentOnly, isFalse);
      expect(cleared.hasActiveFilters, isFalse);
    });

    test('dbValue returns correct database column values', () {
      expect(SmartCategory.all.dbValue, isNull);
      expect(SmartCategory.receipts.dbValue, 'Receipts');
      expect(SmartCategory.codeLinks.dbValue, 'Code & Links');
      expect(SmartCategory.otpsCodes.dbValue, 'OTPs & Codes');
      expect(SmartCategory.general.dbValue, 'General');

      expect(DeviceType.all.dbValue, isNull);
      expect(DeviceType.mobile.dbValue, 'Mobile');
      expect(DeviceType.desktop.dbValue, 'Desktop');
      expect(DeviceType.square.dbValue, 'Square');
    });

    test('fromDbValue parses correctly', () {
      expect(SmartCategory.fromDbValue('Receipts'), SmartCategory.receipts);
      expect(
          SmartCategory.fromDbValue('Code & Links'), SmartCategory.codeLinks);
      expect(
          SmartCategory.fromDbValue('OTPs & Codes'), SmartCategory.otpsCodes);
      expect(SmartCategory.fromDbValue('General'), SmartCategory.general);
      expect(SmartCategory.fromDbValue(null), SmartCategory.all);
      expect(SmartCategory.fromDbValue('Unknown'), SmartCategory.all);

      expect(DeviceType.fromDbValue('Mobile'), DeviceType.mobile);
      expect(DeviceType.fromDbValue('Desktop'), DeviceType.desktop);
      expect(DeviceType.fromDbValue('Square'), DeviceType.square);
      expect(DeviceType.fromDbValue(null), DeviceType.all);
      expect(DeviceType.fromDbValue('Unknown'), DeviceType.all);
    });
  });

  group('SourceAppFilter', () {
    test('all filter has correct properties', () {
      expect(SourceAppFilter.all.isAll, isTrue);
      expect(SourceAppFilter.all.value, isNull);
      expect(SourceAppFilter.all.label, 'All Apps');
      expect(SourceAppFilter.all.shortLabel, 'All');
    });

    test('app filter has correct properties', () {
      final filter = SourceAppFilter.app('WhatsApp', 42);
      expect(filter.isAll, isFalse);
      expect(filter.value, 'WhatsApp');
      expect(filter.label, 'WhatsApp (42)');
      expect(filter.shortLabel, 'WhatsApp');
    });

    test('equatable works correctly', () {
      expect(SourceAppFilter.all, SourceAppFilter.all);
      expect(SourceAppFilter.app('A', 1), SourceAppFilter.app('A', 1));
      expect(SourceAppFilter.app('A', 1), isNot(SourceAppFilter.app('A', 2)));
      expect(SourceAppFilter.app('A', 1), isNot(SourceAppFilter.app('B', 1)));
    });
  });
}
