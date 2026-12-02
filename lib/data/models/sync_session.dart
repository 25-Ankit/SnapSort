// Pairing payload exchanged by QR code / manual entry, plus the remote
// screenshot DTO shared by the embedded server and LAN client.

import 'dart:convert';

import 'package:snap_index/data/models/screenshot_item.dart';

/// Pairing session rendered as a QR code by Host Mode.
class SyncSession {
  const SyncSession({
    this.v = protocolVersion,
    this.app = appId,
    required this.device,
    required this.platform,
    required this.ip,
    required this.port,
    required this.token,
  });

  static const int protocolVersion = 1;
  static const String appId = 'snapsort';

  final int v;
  final String app;
  final String device;
  final String platform;
  final String ip;
  final int port;
  final String token;

  /// Validates the protocol version, app marker, address, port, and token.
  bool get isValid {
    return v == protocolVersion &&
        app == appId &&
        device.trim().isNotEmpty &&
        platform.trim().isNotEmpty &&
        ip.trim().isNotEmpty &&
        port > 0 &&
        port <= 65535 &&
        token.trim().length >= 16;
  }

  String get baseUrl => 'http://$ip:$port';

  Map<String, dynamic> toJson() {
    return {
      'v': v,
      'app': app,
      'device': device,
      'platform': platform,
      'ip': ip,
      'port': port,
      'token': token,
    };
  }

  String toJsonString() => jsonEncode(toJson());

  factory SyncSession.fromJson(Map<String, dynamic> json) {
    return SyncSession(
      v: _asInt(json['v']) ?? 0,
      app: (json['app'] ?? '').toString(),
      device: (json['device'] ?? '').toString(),
      platform: (json['platform'] ?? '').toString(),
      ip: (json['ip'] ?? '').toString().trim(),
      port: _asInt(json['port']) ?? 0,
      token: (json['token'] ?? '').toString().trim(),
    );
  }

  /// Parses a QR / pasted payload. Returns null for malformed JSON or an
  /// invalid pairing payload instead of throwing.
  static SyncSession? tryParse(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is! Map) return null;
      final session = SyncSession.fromJson(
        decoded.map((key, value) => MapEntry(key.toString(), value)),
      );
      return session.isValid ? session : null;
    } catch (_) {
      return null;
    }
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SyncSession &&
          v == other.v &&
          app == other.app &&
          device == other.device &&
          platform == other.platform &&
          ip == other.ip &&
          port == other.port &&
          token == other.token;

  @override
  int get hashCode => Object.hash(v, app, device, platform, ip, port, token);

  @override
  String toString() =>
      'SyncSession(device: $device, ip: $ip, port: $port)';
}

/// Screenshot metadata returned by `GET /screenshots`.
class RemoteScreenshotDto {
  const RemoteScreenshotDto({
    required this.assetId,
    this.filePath = '',
    required this.createdAt,
    this.width = 0,
    this.height = 0,
    this.sourceApp = 'Other',
    this.deviceType = 'Mobile',
    this.smartCategory = 'General',
    this.extractedText = '',
    this.detectedUrls = const [],
    this.hasLinks = false,
    this.tags = const [],
    this.note = '',
    required this.indexedAt,
  });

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

  factory RemoteScreenshotDto.fromScreenshotItem(ScreenshotItem item) {
    return RemoteScreenshotDto(
      assetId: item.assetId,
      filePath: item.filePath,
      createdAt: item.createdAt,
      width: item.width,
      height: item.height,
      sourceApp: item.sourceApp,
      deviceType: item.deviceType,
      smartCategory: item.smartCategory,
      extractedText: item.extractedText,
      detectedUrls: item.detectedUrls,
      hasLinks: item.hasLinks,
      tags: item.tags,
      note: item.note,
      indexedAt: item.indexedAt,
    );
  }

  factory RemoteScreenshotDto.fromJson(Map<String, dynamic> json) {
    return RemoteScreenshotDto(
      assetId: (json['assetId'] ?? json['asset_id'] ?? '').toString(),
      filePath: (json['filePath'] ?? json['file_path'] ?? '').toString(),
      createdAt: _asInt(json['createdAt'] ?? json['created_at']) ?? 0,
      width: _asInt(json['width']) ?? 0,
      height: _asInt(json['height']) ?? 0,
      sourceApp: (json['sourceApp'] ?? json['source_app'] ?? 'Other').toString(),
      deviceType:
          (json['deviceType'] ?? json['device_type'] ?? 'Mobile').toString(),
      smartCategory:
          (json['smartCategory'] ?? json['smart_category'] ?? 'General')
              .toString(),
      extractedText:
          (json['extractedText'] ?? json['extracted_text'] ?? '').toString(),
      detectedUrls: _decodeStringList(
        json['detectedUrls'] ?? json['detected_urls'],
      ),
      hasLinks: _asBool(json['hasLinks'] ?? json['has_links']),
      tags: _decodeStringList(json['tags']),
      note: (json['note'] ?? '').toString(),
      indexedAt: _asInt(json['indexedAt'] ?? json['indexed_at']) ?? 0,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'assetId': assetId,
      'filePath': filePath,
      'createdAt': createdAt,
      'width': width,
      'height': height,
      'sourceApp': sourceApp,
      'deviceType': deviceType,
      'smartCategory': smartCategory,
      'extractedText': extractedText,
      'detectedUrls': detectedUrls,
      'hasLinks': hasLinks,
      'tags': tags,
      'note': note,
      'indexedAt': indexedAt,
    };
  }

  ScreenshotItem toScreenshotItem({String? assetId, String? filePath}) {
    return ScreenshotItem(
      assetId: assetId ?? this.assetId,
      filePath: filePath ?? this.filePath,
      createdAt: createdAt,
      width: width,
      height: height,
      sourceApp: sourceApp,
      deviceType: deviceType,
      smartCategory: smartCategory,
      extractedText: extractedText,
      detectedUrls: detectedUrls,
      hasLinks: hasLinks,
      tags: tags,
      note: note,
      indexedAt: indexedAt,
    );
  }

  static int? _asInt(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }

  static bool _asBool(Object? value) {
    if (value is bool) return value;
    if (value is num) return value != 0;
    if (value is String) {
      final lower = value.toLowerCase();
      return lower == 'true' || lower == '1';
    }
    return false;
  }

  static List<String> _decodeStringList(Object? raw) {
    if (raw is List) return raw.map((e) => e.toString()).toList();
    if (raw is String && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          return decoded.map((e) => e.toString()).toList();
        }
      } catch (_) {
        // Ignore malformed legacy JSON.
      }
    }
    return const [];
  }
}

int? _asInt(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value);
  return null;
}
