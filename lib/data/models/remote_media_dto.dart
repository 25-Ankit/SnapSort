// DTO for media items returned by the /api/media endpoint (Phase 3).

import 'package:snap_index/data/models/media_item.dart';

class RemoteMediaDto {
  final String id;
  final String mediaType;
  final int createdAt;
  final int fileSize;
  final int width;
  final int height;
  final int durationMs;
  final String mimeType;
  final String cameraModel;

  const RemoteMediaDto({
    required this.id,
    required this.mediaType,
    required this.createdAt,
    required this.fileSize,
    required this.width,
    required this.height,
    required this.durationMs,
    required this.mimeType,
    required this.cameraModel,
  });

  factory RemoteMediaDto.fromJson(Map<String, dynamic> json) {
    return RemoteMediaDto(
      id: json['id']?.toString() ?? '',
      mediaType: json['media_type']?.toString() ?? 'image',
      createdAt: _asInt(json['created_at']) ?? 0,
      fileSize: _asInt(json['file_size']) ?? 0,
      width: _asInt(json['width']) ?? 0,
      height: _asInt(json['height']) ?? 0,
      durationMs: _asInt(json['duration_ms']) ?? 0,
      mimeType: json['mime_type']?.toString() ?? '',
      cameraModel: json['camera_model']?.toString() ?? '',
    );
  }

  bool get isVideo => mediaType == 'video';

  MediaItem toMediaItem({String? sha256}) {
    return MediaItem(
      id: id,
      mediaType: isVideo ? MediaType.video : MediaType.image,
      createdAt: createdAt,
      fileSize: fileSize,
      width: width,
      height: height,
      durationMs: durationMs,
      cameraModel: cameraModel,
      mimeType: mimeType,
      sha256: sha256,
    );
  }

  static int? _asInt(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }
}