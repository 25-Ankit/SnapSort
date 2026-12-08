// Immutable metadata for an item in the Photos & Videos camera roll.
//
// These rows are intentionally separate from `screenshots`: the Photos &
// Videos tab never runs OCR, it only indexes lightweight file metadata.

import 'package:snap_index/core/constants.dart';

enum MediaType {
  image,
  video;

  String get dbValue => name;

  static MediaType fromDbValue(Object? value) {
    return value == MediaType.video.dbValue ? MediaType.video : MediaType.image;
  }
}

class MediaItem {
  final String id;
  final String path;
  final MediaType mediaType;
  final int createdAt;
  final int fileSize;
  final int width;
  final int height;
  final int durationMs;
  final String cameraModel;
  final String mimeType;
  final String? sha256;

  const MediaItem({
    required this.id,
    this.path = '',
    required this.mediaType,
    required this.createdAt,
    this.fileSize = 0,
    this.width = 0,
    this.height = 0,
    this.durationMs = 0,
    this.cameraModel = '',
    this.mimeType = '',
    this.sha256,
  });

  bool get isVideo => mediaType == MediaType.video;

  bool get isHighResolution =>
      width >= AppConstants.mediaHighResMinWidth ||
      height >= AppConstants.mediaHighResMinHeight;

  bool get isLargeFile => fileSize > AppConstants.mediaLargeFileBytes;

  factory MediaItem.fromMap(Map<String, dynamic> map) {
    return MediaItem(
      id: map['id'] as String,
      path: map['path'] as String? ?? '',
      mediaType: MediaType.fromDbValue(map['media_type']),
      createdAt: map['created_at'] as int? ?? 0,
      fileSize: map['file_size'] as int? ?? 0,
      width: map['width'] as int? ?? 0,
      height: map['height'] as int? ?? 0,
      durationMs: map['duration_ms'] as int? ?? 0,
      cameraModel: map['camera_model'] as String? ?? '',
      mimeType: map['mime_type'] as String? ?? '',
      sha256: map['sha256'] as String?,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'path': path,
      'media_type': mediaType.dbValue,
      'created_at': createdAt,
      'file_size': fileSize,
      'width': width,
      'height': height,
      'duration_ms': durationMs,
      'camera_model': cameraModel,
      'mime_type': mimeType,
      'sha256': sha256,
    };
  }

  MediaItem copyWith({
    String? id,
    String? path,
    MediaType? mediaType,
    int? createdAt,
    int? fileSize,
    int? width,
    int? height,
    int? durationMs,
    String? cameraModel,
    String? mimeType,
    String? sha256,
  }) {
    return MediaItem(
      id: id ?? this.id,
      path: path ?? this.path,
      mediaType: mediaType ?? this.mediaType,
      createdAt: createdAt ?? this.createdAt,
      fileSize: fileSize ?? this.fileSize,
      width: width ?? this.width,
      height: height ?? this.height,
      durationMs: durationMs ?? this.durationMs,
      cameraModel: cameraModel ?? this.cameraModel,
      mimeType: mimeType ?? this.mimeType,
      sha256: sha256 ?? this.sha256,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MediaItem &&
          runtimeType == other.runtimeType &&
          id == other.id;

  @override
  int get hashCode => id.hashCode;

  @override
  String toString() {
    return 'MediaItem(id: $id, type: ${mediaType.dbValue}, '
        'width: $width, height: $height, durationMs: $durationMs)';
  }
}
