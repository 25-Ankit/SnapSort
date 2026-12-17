// Immutable data model for an indexed screenshot (schema v5).
//
// v5 adds typed entities, offline QR/barcode payloads, and visual/storage
// metadata columns used by the v1.2 retrieval and hygiene phases. The
// `searchSnippet` / `searchRank` fields are transient: they are computed by a
// query and never written back to SQLite.

import 'dart:convert';

import 'package:snap_index/data/models/extracted_entity.dart';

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

  /// Values extracted from [extractedText] for one-tap actions.
  final List<ExtractedEntity> entities;

  /// Offline-decoded QR/barcode payload (empty when none was found).
  final String qrPayload;

  /// Reserved for Phase 3 visual filters.
  final String? dominantColor;
  final bool isDarkTheme;
  final String? dhash;

  /// Reserved for Phase 2.3 expiry reminders.
  final int? expiresAt;

  /// Transient one-line search preview with highlight markers.
  final String searchSnippet;

  /// Transient relevance score (higher is better) for FTS4 fallback ranking.
  final double searchRank;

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
    this.entities = const [],
    this.qrPayload = '',
    this.dominantColor,
    this.isDarkTheme = false,
    this.dhash,
    this.expiresAt,
    this.searchSnippet = '',
    this.searchRank = 0,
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
      entities: _decodeEntities(map['entities_json']),
      qrPayload: map['qr_payload'] as String? ?? '',
      dominantColor: map['dominant_color'] as String?,
      isDarkTheme: (map['is_dark_theme'] as int? ?? 0) == 1,
      dhash: map['dhash'] as String?,
      expiresAt: map['expires_at'] as int?,
      searchSnippet: map['search_snippet'] as String? ?? '',
      searchRank: (map['search_rank'] as num?)?.toDouble() ?? 0,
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
      'entities_json': jsonEncode(entities.map((e) => e.toJson()).toList()),
      'qr_payload': qrPayload,
      'dominant_color': dominantColor,
      'is_dark_theme': isDarkTheme ? 1 : 0,
      'dhash': dhash,
      'expires_at': expiresAt,
    };
  }

  /// Values exposed to the legacy FTS map helper. External-content FTS5 reads
  /// these directly from the screenshots table; FTS4 triggers copy them.
  Map<String, dynamic> toFtsMap() {
    return {
      'asset_id': assetId,
      'extracted_text': extractedText,
      'tags': jsonEncode(tags),
      'note': note,
      'source_app': sourceApp,
      'qr_payload': qrPayload,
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
    List<ExtractedEntity>? entities,
    String? qrPayload,
    String? dominantColor,
    bool? isDarkTheme,
    String? dhash,
    int? expiresAt,
    String? searchSnippet,
    double? searchRank,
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
      entities: entities ?? this.entities,
      qrPayload: qrPayload ?? this.qrPayload,
      dominantColor: dominantColor ?? this.dominantColor,
      isDarkTheme: isDarkTheme ?? this.isDarkTheme,
      dhash: dhash ?? this.dhash,
      expiresAt: expiresAt ?? this.expiresAt,
      searchSnippet: searchSnippet ?? this.searchSnippet,
      searchRank: searchRank ?? this.searchRank,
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
    List<ExtractedEntity> entities = const [],
    String qrPayload = '',
    int? indexedAt,
    String? dominantColor,
    bool? isDarkTheme,
    String? dhash,
    int? expiresAt,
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
      entities: entities,
      qrPayload: qrPayload,
      dominantColor: dominantColor,
      isDarkTheme: isDarkTheme ?? false,
      dhash: dhash,
      expiresAt: expiresAt,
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

  static List<ExtractedEntity> _decodeEntities(Object? raw) {
    if (raw is List) {
      return raw
          .map(ExtractedEntity.fromJson)
          .whereType<ExtractedEntity>()
          .toList();
    }
    if (raw is! String || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return decoded
          .map(ExtractedEntity.fromJson)
          .whereType<ExtractedEntity>()
          .toList();
    } catch (_) {
      return const [];
    }
  }

  @override
  String toString() {
    return 'ScreenshotItem(assetId: $assetId, createdAt: $createdAt, '
        'sourceApp: $sourceApp, smartCategory: $smartCategory, '
        'hasLinks: $hasLinks, tags: $tags, indexedAt: $indexedAt, '
        'entities: ${entities.length}, qrPayload: $qrPayload)';
  }
}
