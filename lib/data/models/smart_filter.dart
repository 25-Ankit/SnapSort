// Smart filter state combining FTS4 search with category/app/device filters.

import 'package:equatable/equatable.dart';

/// Represents the active smart folder filter state.
class SmartFilter extends Equatable {
  const SmartFilter({
    this.query = '',
    this.smartCategory = SmartCategory.all,
    this.deviceType = DeviceType.all,
    this.sourceApp = SourceAppFilter.all,
    this.hasLinks = false,
    this.recentOnly = false,
  });

  /// FTS4 search query (debounced, prefix-matched).
  final String query;

  /// Smart category filter (All, Receipts, Code & Links, OTPs & Codes, General).
  final SmartCategory smartCategory;

  /// Device type filter (All, Mobile, Desktop, Square).
  final DeviceType deviceType;

  /// Source app filter (All, or specific app name).
  final SourceAppFilter sourceApp;

  /// Whether to filter only screenshots with detected links.
  final bool hasLinks;

  /// Whether to restrict results to screenshots from the last 7 days.
  final bool recentOnly;

  SmartFilter copyWith({
    String? query,
    SmartCategory? smartCategory,
    DeviceType? deviceType,
    SourceAppFilter? sourceApp,
    bool? hasLinks,
    bool? recentOnly,
  }) {
    return SmartFilter(
      query: query ?? this.query,
      smartCategory: smartCategory ?? this.smartCategory,
      deviceType: deviceType ?? this.deviceType,
      sourceApp: sourceApp ?? this.sourceApp,
      hasLinks: hasLinks ?? this.hasLinks,
      recentOnly: recentOnly ?? this.recentOnly,
    );
  }

  /// Whether any filter besides the text query is active.
  bool get hasActiveFilters =>
      smartCategory != SmartCategory.all ||
      deviceType != DeviceType.all ||
      sourceApp != SourceAppFilter.all ||
      hasLinks ||
      recentOnly;

  /// Whether the filter state is completely empty (default).
  bool get isDefault =>
      query.isEmpty &&
      smartCategory == SmartCategory.all &&
      deviceType == DeviceType.all &&
      sourceApp == SourceAppFilter.all &&
      !hasLinks &&
      !recentOnly;

  @override
  List<Object?> get props => [
        query,
        smartCategory,
        deviceType,
        sourceApp,
        hasLinks,
        recentOnly,
      ];
}

/// Smart category enum matching the deterministic rule engine categories.
enum SmartCategory {
  all('All'),
  receipts('Receipts'),
  codeLinks('Code & Links'),
  otpsCodes('OTPs & Codes'),
  general('General');

  const SmartCategory(this.label);
  final String label;

  /// Maps to the database column value (null for 'All').
  String? get dbValue {
    switch (this) {
      case SmartCategory.all:
        return null;
      case SmartCategory.receipts:
        return 'Receipts';
      case SmartCategory.codeLinks:
        return 'Code & Links';
      case SmartCategory.otpsCodes:
        return 'OTPs & Codes';
      case SmartCategory.general:
        return 'General';
    }
  }

  /// Creates from database string value.
  static SmartCategory fromDbValue(String? value) {
    switch (value) {
      case 'Receipts':
        return SmartCategory.receipts;
      case 'Code & Links':
        return SmartCategory.codeLinks;
      case 'OTPs & Codes':
        return SmartCategory.otpsCodes;
      case 'General':
        return SmartCategory.general;
      default:
        return SmartCategory.all;
    }
  }

  static const List<SmartCategory> filterableValues = [
    SmartCategory.all,
    SmartCategory.receipts,
    SmartCategory.codeLinks,
    SmartCategory.otpsCodes,
    SmartCategory.general,
  ];
}

/// Device type enum matching the deterministic rule engine device types.
enum DeviceType {
  all('All'),
  mobile('Mobile'),
  desktop('Desktop'),
  square('Square');

  const DeviceType(this.label);
  final String label;

  String? get dbValue {
    switch (this) {
      case DeviceType.all:
        return null;
      case DeviceType.mobile:
        return 'Mobile';
      case DeviceType.desktop:
        return 'Desktop';
      case DeviceType.square:
        return 'Square';
    }
  }

  static DeviceType fromDbValue(String? value) {
    switch (value) {
      case 'Mobile':
        return DeviceType.mobile;
      case 'Desktop':
        return DeviceType.desktop;
      case 'Square':
        return DeviceType.square;
      default:
        return DeviceType.all;
    }
  }

  static const List<DeviceType> filterableValues = [
    DeviceType.all,
    DeviceType.mobile,
    DeviceType.desktop,
    DeviceType.square,
  ];
}

/// Source app filter: either "All" or a specific app name with its count.
class SourceAppFilter extends Equatable {
  const SourceAppFilter._(this.value, this.count);

  /// Special instance representing "All apps".
  static const SourceAppFilter all = SourceAppFilter._(null, 0);

  /// Creates a filter for a specific app.
  static SourceAppFilter app(String name, int count) =>
      SourceAppFilter._(name, count);

  final String? value;
  final int count;

  bool get isAll => value == null;

  String get label => isAll ? 'All Apps' : '$value ($count)';

  String get shortLabel => isAll ? 'All' : value!;

  @override
  List<Object?> get props => [value, count];

  @override
  bool get stringify => true;
}
