// Immutable data model for an indexed screenshot (schema v3).

import 'dart:convert';

class ScreenshotItem {
  final String assetId;
  final String filePath;
  final int createdAt;
  final int width;
  final int height;
  final String sourceApp;
  final String deviceType;
  final String smartCategory;
  final String extractedText;
  final List<String> detectedUrls;
  final bool hasLinks;
  final List<String> tags;
  final String note;
  final int indexedAt;

  const ScreenshotItem({
    required this.assetId,
    this.filePath = '',
    required this.createdAt,
    this.width = 0,
    this.height = 0,
    this.sourceApp = 'Other',
    this.deviceType = 'Mobile',
    this.smartCategory = 'General',
    required this.extractedText,
    required this.detectedUrls,
    required this.hasLinks,
    this.tags = const [],
    this.note = '',
    required this.indexedAt,
  });

  factory ScreenshotItem.fromMap(Map<String, dynamic> map) {
    return ScreenshotItem(
      assetId: map['asset_id'] as String,
      filePath: map['file_path'] as String? ?? '',
      createdAt: map['created_at'] as int,
      width: map['width'] as int? ?? 0,
      height: map['height'] as int? ?? 0,
      sourceApp: map['source_app'] as String? ?? 'Other',
      deviceType: map['device_type'] as String? ?? 'Mobile',
      smartCategory: map['smart_category'] as String? ?? 'General',
      extractedText: map['extracted_text'] as String? ?? '',
      detectedUrls: _decodeStringList(map['detected_urls']),
      hasLinks: (map['has_links'] as int? ?? 0) == 1,
      tags: _decodeStringList(map['tags']),
      note: map['note'] as String? ?? '',
      indexedAt: map['indexed_at'] as int,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'asset_id': assetId,
      'file_path': filePath,
      'created_at': createdAt,
      'width': width,
      'height': height,
      'source_app': sourceApp,
      'device_type': deviceType,
      'smart_category': smartCategory,
      'extracted_text': extractedText,
      'detected_urls': jsonEncode(detectedUrls),
      'has_links': hasLinks ? 1 : 0,
      'tags': jsonEncode(tags),
      'note': note,
      'indexed_at': indexedAt,
    };
  }

  /// Values used by the FTS4 index. Tags/note are searchable alongside OCR.
  Map<String, dynamic> toFtsMap() {
    return {
      'asset_id': assetId,
      'extracted_text': extractedText,
      'tags': jsonEncode(tags),
      'note': note,
    };
  }

  ScreenshotItem copyWith({
    String? assetId,
    String? filePath,
    int? createdAt,
    int? width,
    int? height,
    String? sourceApp,
    String? deviceType,
    String? smartCategory,
    String? extractedText,
    List<String>? detectedUrls,
    bool? hasLinks,
    List<String>? tags,
    String? note,
    int? indexedAt,
  }) {
    return ScreenshotItem(
      assetId: assetId ?? this.assetId,
      filePath: filePath ?? this.filePath,
      createdAt: createdAt ?? this.createdAt,
      width: width ?? this.width,
      height: height ?? this.height,
      sourceApp: sourceApp ?? this.sourceApp,
      deviceType: deviceType ?? this.deviceType,
      smartCategory: smartCategory ?? this.smartCategory,
      extractedText: extractedText ?? this.extractedText,
      detectedUrls: detectedUrls ?? this.detectedUrls,
      hasLinks: hasLinks ?? this.hasLinks,
      tags: tags ?? this.tags,
      note: note ?? this.note,
      indexedAt: indexedAt ?? this.indexedAt,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ScreenshotItem &&
          runtimeType == other.runtimeType &&
          assetId == other.assetId;

  @override
  int get hashCode => assetId.hashCode;

  /// Factory used by the indexing pipeline with platform-neutral metadata.
  factory ScreenshotItem.create({
    required String assetId,
    String filePath = '',
    required int createdAt,
    int width = 0,
    int height = 0,
    String sourceApp = 'Other',
    String deviceType = 'Mobile',
    String smartCategory = 'General',
    required String extractedText,
    required List<String> detectedUrls,
    List<String> tags = const [],
    String note = '',
    int? indexedAt,
  }) {
    return ScreenshotItem(
      assetId: assetId,
      filePath: filePath,
      createdAt: createdAt,
      width: width,
      height: height,
      sourceApp: sourceApp,
      deviceType: deviceType,
      smartCategory: smartCategory,
      extractedText: extractedText,
      detectedUrls: detectedUrls,
      hasLinks: detectedUrls.isNotEmpty,
      tags: tags,
      note: note,
      indexedAt: indexedAt ?? DateTime.now().millisecondsSinceEpoch,
    );
  }

  static List<String> _decodeStringList(Object? raw) {
    if (raw is List) {
      return raw.map((e) => e.toString()).toList();
    }
    if (raw is! String || raw.isEmpty) return const [];
    try {
      return (jsonDecode(raw) as List<dynamic>)
          .map((e) => e.toString())
          .toList();
    } catch (_) {
      // Fallback for any legacy/corrupt value.
      return const [];
    }
  }

  @override
  String toString() {
    return 'ScreenshotItem(assetId: $assetId, createdAt: $createdAt, '
        'sourceApp: $sourceApp, smartCategory: $smartCategory, '
        'hasLinks: $hasLinks, tags: $tags, indexedAt: $indexedAt)';
  }
}
