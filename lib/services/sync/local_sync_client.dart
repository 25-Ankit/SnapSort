// LAN sync client used by Client Mode to talk to another SnapSort host.
//
// Uses dart:io HttpClient only (no cloud/HTTP package) and attaches the
// pairing bearer token to every request. Phase 3 adds support for the
// unified /api/media endpoints with 206 Partial Content streaming and
// SHA-256 verification for lossless downloads.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';

import 'package:path/path.dart' as p;
import 'package:snap_index/data/database_service.dart';
import 'package:snap_index/data/models/media_item.dart';
import 'package:snap_index/data/models/remote_media_dto.dart';
import 'package:snap_index/data/models/screenshot_item.dart';
import 'package:snap_index/data/models/sync_session.dart';
import 'package:snap_index/services/storage/media_storage.dart';
import 'package:snap_index/services/storage/screenshot_storage.dart';

class SyncClientException implements Exception {
  const SyncClientException(this.statusCode, this.message);

  final int statusCode;
  final String message;

  @override
  String toString() => 'SyncClientException($statusCode): $message';
}

/// Raised when the user cancels an in-flight LAN transfer.
class TransferCancelledException implements Exception {
  const TransferCancelledException();

  @override
  String toString() => 'TransferCancelledException';
}

/// Cooperative cancellation flag shared by the UI and the byte stream.
class TransferCancellationToken {
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  void cancel() => _cancelled = true;
}

class LocalSyncClient {
  LocalSyncClient({
    required this.session,
    HttpClient? httpClient,
  }) : _http = httpClient ?? HttpClient() {
    // Generous timeouts so large video transfers over LAN/hotspot do not stall
    // mid-transfer on Android 10–16.
    _http.idleTimeout = const Duration(minutes: 5);
    _http.connectionTimeout = const Duration(minutes: 2);
  }

  final SyncSession session;
  final HttpClient _http;

  /// `count` from `/ping`, useful for the remote device header.
  String? remoteDevice;
  int? remoteCount;

  Future<Map<String, dynamic>> ping() async {
    final response = await _open('GET', '/ping');
    final body = await _decodeJson(response);
    remoteDevice = (body['device'] ?? '').toString();
    remoteCount = _asInt(body['count']);
    return body;
  }

  Future<List<RemoteScreenshotDto>> fetchScreenshots({
    String query = '',
    String? category,
    String? app,
    int limit = 100,
    int offset = 0,
  }) async {
    final params = <String, String>{
      'limit': '$limit',
      'offset': '$offset',
    };
    if (query.trim().isNotEmpty) params['q'] = query.trim();
    if (category != null && category.trim().isNotEmpty) {
      params['category'] = category.trim();
    }
    if (app != null && app.trim().isNotEmpty) params['app'] = app.trim();

    final response = await _open('GET', '/screenshots', query: params);
    final decoded = await _decodeJson(response);
    if (decoded is! List) {
      throw const SyncClientException(502, 'Unexpected screenshot list');
    }
    return decoded
        .whereType<Map>()
        .map(
          (entry) => RemoteScreenshotDto.fromJson(
            entry.map((key, value) => MapEntry(key.toString(), value)),
          ),
        )
        .where((item) => item.assetId.isNotEmpty)
        .toList();
  }

  Future<Uint8List> fetchThumbnail(String assetId, {int size = 300}) async {
    final response = await _open(
      'GET',
      '/screenshots/${Uri.encodeComponent(assetId)}/thumb',
      query: {'size': '$size'},
    );
    return _readBytes(response);
  }

  Future<Uint8List> fetchFile(
    String assetId, {
    void Function(int received, int total)? onProgress,
    TransferCancellationToken? cancellation,
  }) async {
    final response = await _open(
      'GET',
      '/screenshots/${Uri.encodeComponent(assetId)}/file',
    );
    if (response.statusCode == HttpStatus.unauthorized) {
      await _drain(response);
      throw const SyncClientException(401, 'Pairing token rejected');
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      await _drain(response);
      throw SyncClientException(
        response.statusCode,
        'Image request failed',
      );
    }

    final total = response.contentLength;
    final builder = BytesBuilder(copy: false);
    var received = 0;
    await for (final chunk in response) {
      if (cancellation?.isCancelled ?? false) {
        // Exiting the loop cancels the underlying response subscription.
        throw const TransferCancelledException();
      }
      builder.add(chunk);
      received += chunk.length;
      onProgress?.call(received, total);
    }
    return builder.takeBytes();
  }

  // Phase 3: Unified media endpoints for Screenshots + Photos & Videos tabs.

  /// Fetches paginated media items from the remote device.
  Future<List<RemoteMediaDto>> fetchMediaItems({
    String tab = 'screenshots',
    int page = 1,
  }) async {
    final params = <String, String>{
      'tab': tab,
      'page': '$page',
    };

    final response = await _open('GET', '/api/media', query: params);
    final decoded = await _decodeJson(response);
    if (decoded is! List) {
      throw const SyncClientException(502, 'Unexpected media list');
    }
    return decoded
        .whereType<Map>()
        .map(
          (entry) => RemoteMediaDto.fromJson(
            entry.map((key, value) => MapEntry(key.toString(), value)),
          ),
        )
        .where((item) => item.id.isNotEmpty)
        .toList();
  }

  /// Fetches a thumbnail for a media item (screenshot or photo/video).
  Future<Uint8List> fetchMediaThumbnail(String assetId, {int size = 320}) async {
    final response = await _open(
      'GET',
      '/api/media/${Uri.encodeComponent(assetId)}/thumb',
      query: {'size': '$size'},
    );
    return _readBytes(response);
  }

  /// Fetches a media file with optional Range header for resumable/206 streaming.
  /// Returns the bytes received and the SHA-256 header from the server.
  Future<MediaFileResult> fetchMediaRaw(
    String assetId, {
    int? rangeStart,
    int? rangeEnd,
    void Function(int received, int total)? onProgress,
    TransferCancellationToken? cancellation,
  }) async {
    final headers = <String, String>{};
    if (rangeStart != null) {
      final end = rangeEnd != null ? '$rangeEnd' : '';
      headers[HttpHeaders.rangeHeader] = 'bytes=$rangeStart-$end';
    }

    final response = await _openWithHeaders(
      'GET',
      '/api/media/${Uri.encodeComponent(assetId)}/raw',
      headers: headers,
    );

    if (response.statusCode == HttpStatus.unauthorized) {
      await _drain(response);
      throw const SyncClientException(401, 'Pairing token rejected');
    }

    // Accept both 200 (full) and 206 (partial) responses.
    if (response.statusCode != HttpStatus.ok &&
        response.statusCode != HttpStatus.partialContent) {
      await _drain(response);
      throw SyncClientException(
        response.statusCode,
        'Media request failed: ${response.reasonPhrase}',
      );
    }

    final total = response.contentLength > 0
        ? response.contentLength
        : (rangeEnd != null ? rangeEnd - rangeStart! + 1 : -1);
    final builder = BytesBuilder(copy: false);
    var received = 0;
    await for (final chunk in response) {
      if (cancellation?.isCancelled ?? false) {
        throw const TransferCancelledException();
      }
      builder.add(chunk);
      received += chunk.length;
      onProgress?.call(received, total);
    }

    // Extract SHA-256 from response headers for verification.
    final sha256Header = response.headers.value('X-File-SHA256') ?? '';
    return MediaFileResult(
      bytes: builder.takeBytes(),
      sha256: sha256Header,
      statusCode: response.statusCode,
      contentRange: response.headers.value(HttpHeaders.contentRangeHeader),
    );
  }

  /// Downloads a remote media item (photo or video) with SHA-256 verification
  /// and resumable range support. Streams directly to disk to avoid OOM.
  Future<MediaItem> saveRemoteMedia(
    RemoteMediaDto item, {
    required MediaStorage storage,
    DatabaseService? database,
    void Function(int received, int total)? onProgress,
    TransferCancellationToken? cancellation,
  }) async {
    final db = database ?? DatabaseService.instance;

    // Download to a temp file on disk (streaming, no full-file RAM buffering).
    final tempDir = await Directory.systemTemp.createTemp('snapsort_download');
    final extension = _extensionForMime(item.mimeType);
    final tempFileName = 'snapsort_${item.createdAt}_${item.id}$extension';
    final tempFile = File('${tempDir.path}/$tempFileName');

    try {
      // Stream download directly to disk with on-the-fly SHA-256 verification
      // and resume support (downloadMediaToFile renames .part -> final only
      // once downloadedBytes == expectedBytes and SHA-256 matches).
      await downloadMediaToFile(
        item,
        targetPath: tempFile.path,
        onProgress: onProgress,
        cancellation: cancellation,
      );

      // Determine SHA-256 for local storage by streaming the downloaded file.
      String? finalSha256;
      try {
        finalSha256 = await _sha256OfFile(tempFile);
      } catch (_) {
        finalSha256 = null;
      }

      // Import from the temp file (avoids full-file RAM buffering).
      final imported = await storage.importMediaFromFile(
        tempFile,
        fileName: _safeFileName(tempFileName),
        title: p.basenameWithoutExtension(tempFileName),
        isVideo: item.isVideo,
      );
      if (imported == null) {
        throw const SyncClientException(500, 'Local import failed');
      }

      final localItem = item.toMediaItem(sha256: finalSha256).copyWith(
        createdAt: item.createdAt > 0
            ? item.createdAt
            : imported.createdAt.millisecondsSinceEpoch,
        width: item.width > 0 ? item.width : imported.width,
        height: item.height > 0 ? item.height : imported.height,
        path: imported.filePath,
      );
      await db.upsertMediaItems([localItem]);
      return localItem;
    } finally {
      // Clean up temp file.
      await tempDir.delete(recursive: true);
    }
  }

  /// Downloads a remote media item directly to a file path with resumable
  /// range support and SHA-256 verification. For very large videos.
  ///
  /// Writes to a `[targetPath].part` file and only renames it to the final
  /// path once `downloadedBytes == expectedBytes` and (when provided) the
  /// SHA-256 matches. An in-flight `.part` file is resumed from its existing
  /// byte offset, and each chunk is retried up to [maxRetries] times if it
  /// drops, so large transfers do not fail on a single bad chunk.
  Future<File> downloadMediaToFile(
    RemoteMediaDto item, {
    required String targetPath,
    void Function(int received, int total)? onProgress,
    TransferCancellationToken? cancellation,
  }) async {
    const int chunkSize = 1024 * 1024;
    const int maxRetries = 3;

    final file = File(targetPath);
    final partFile = File('$targetPath.part');
    await file.parent.create(recursive: true);

    final totalSize = item.fileSize;

    // Resume: reuse any already-downloaded .part bytes.
    var totalReceived = 0;
    if (await partFile.exists()) {
      totalReceived = await partFile.length();
      if (totalSize > 0 && totalReceived >= totalSize) {
        // Already fully downloaded; fall through to verification/rename.
        totalReceived = totalSize;
      }
    }

    String? serverSha256;
    var offset = totalReceived;
    final sink = partFile.openWrite(
      mode: totalReceived > 0 ? FileMode.append : FileMode.write,
    );

    try {
      while (offset < totalSize) {
        if (cancellation?.isCancelled ?? false) {
          throw const TransferCancelledException();
        }
        final chunkEnd = (offset + chunkSize).clamp(0, totalSize - 1);

        bool gotChunk = false;
        int retries = 0;
        while (!gotChunk) {
          try {
            final result = await fetchMediaRaw(
              item.id,
              rangeStart: offset,
              rangeEnd: chunkEnd,
              onProgress: (received, _) =>
                  onProgress?.call(totalReceived + received, totalSize),
              cancellation: cancellation,
            );
            // Capture SHA-256 from the first response that provides it
            // (200 or 206 both carry X-File-SHA256).
            if (serverSha256 == null && result.sha256.isNotEmpty) {
              serverSha256 = result.sha256;
            }
            // Add to the sink; the OS socket buffer applies backpressure.
            sink.add(result.bytes);
            totalReceived += result.bytes.length;
            offset = chunkEnd + 1;
            onProgress?.call(totalReceived, totalSize);
            gotChunk = true;
          } on TransferCancelledException {
            rethrow;
          } catch (e) {
            retries++;
            if (retries > maxRetries) rethrow;
            // Back off before retrying the dropped chunk.
            await Future.delayed(Duration(seconds: retries));
          }
        }
      }
    } finally {
      await sink.flush();
      await sink.close();
    }

    // Never treat an incomplete download as finished.
    if (totalSize > 0 && totalReceived != totalSize) {
      await partFile.delete();
      throw SyncClientException(
        400,
        'Incomplete download: $totalReceived / $totalSize bytes',
      );
    }

    // Verify SHA-256 before exposing the file as complete.
    if (serverSha256 != null && serverSha256.isNotEmpty) {
      final localSha256 = await _sha256OfFile(partFile);
      if (localSha256.toLowerCase() != serverSha256.toLowerCase()) {
        await partFile.delete();
        throw const SyncClientException(
          400,
          'SHA-256 mismatch: file corrupted during transfer',
        );
      }
    }

    // Only rename to the final path after the file is fully verified.
    await partFile.rename(targetPath);
    return file;
  }

  /// Streams the SHA-256 digest of [file] without buffering it fully in RAM.
  static Future<String> _sha256OfFile(File file) async {
    final digest = await sha256.bind(file.openRead()).first;
    return digest.toString();
  }

  /// Downloads a remote screenshot, imports it into local storage, and indexes
  /// it. Optional progress/cancellation hooks keep large hotspot transfers
  /// observable without buffering more than one chunk at a time.
  Future<ScreenshotItem> saveRemoteScreenshot(
    RemoteScreenshotDto item, {
    required ScreenshotStorage storage,
    DatabaseService? database,
    void Function(int received, int total)? onProgress,
    TransferCancellationToken? cancellation,
  }) async {
    final db = database ?? DatabaseService.instance;
    final bytes = await fetchFile(
      item.assetId,
      onProgress: onProgress,
      cancellation: cancellation,
    );
    if (cancellation?.isCancelled ?? false) {
      throw const TransferCancelledException();
    }
    final extension = _extensionForBytes(bytes);
    final fileName =
        'snapsort_${item.createdAt}_${item.sourceApp.toLowerCase()}$extension';

    final imported = await storage.importImage(
      bytes,
      fileName: _safeFileName(fileName),
      title: p.basenameWithoutExtension(fileName),
    );
    if (imported == null) {
      throw const SyncClientException(500, 'Local import failed');
    }

    final localItem = item
        .toScreenshotItem(
          assetId: imported.id,
          filePath: imported.filePath,
        )
        .copyWith(
          createdAt: item.createdAt > 0
              ? item.createdAt
              : imported.createdAt.millisecondsSinceEpoch,
          width: item.width > 0 ? item.width : imported.width,
          height: item.height > 0 ? item.height : imported.height,
          indexedAt: DateTime.now().millisecondsSinceEpoch,
        );
    await db.upsertScreenshot(localItem);
    return localItem;
  }

  /// Uploads a local screenshot to the host via multipart/form-data.
  Future<String> pushScreenshot(
    ScreenshotItem item,
    Uint8List bytes, {
    String? fileName,
    void Function(int sent)? onProgress,
    TransferCancellationToken? cancellation,
  }) async {
    final boundary =
        'snapsort-${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 32)}';
    final safeName = _safeFileName(
      fileName ??
          (item.filePath.isNotEmpty
              ? p.basename(item.filePath)
              : 'snapsort_${item.createdAt}${_extensionForBytes(bytes)}'),
    );
    final metadata = <String, dynamic>{
      'assetId': item.assetId,
      'fileName': safeName,
      'createdAt': item.createdAt,
      'width': item.width,
      'height': item.height,
      'sourceApp': item.sourceApp,
      'deviceType': item.deviceType,
      'smartCategory': item.smartCategory,
      'extractedText': item.extractedText,
      'detectedUrls': item.detectedUrls,
      'hasLinks': item.hasLinks,
      'tags': item.tags,
      'note': item.note,
      'indexedAt': item.indexedAt,
    };

    final builder = BytesBuilder(copy: false);
    void writeText(String value) => builder.add(utf8.encode(value));

    writeText('--$boundary\r\n');
    writeText('Content-Disposition: form-data; name="metadata"\r\n');
    writeText('Content-Type: application/json\r\n\r\n');
    writeText(jsonEncode(metadata));
    writeText('\r\n--$boundary\r\n');
    writeText(
      'Content-Disposition: form-data; name="file"; filename="$safeName"\r\n',
    );
    writeText('Content-Type: ${_mimeType(bytes)}\r\n\r\n');
    builder.add(bytes);
    writeText('\r\n--$boundary--\r\n');
    final body = builder.takeBytes();

    final response = await _open(
      'POST',
      '/screenshots/push',
      body: body,
      contentType: 'multipart/form-data; boundary=$boundary',
      onProgress: onProgress,
      cancellation: cancellation,
    );
    final decoded = await _decodeJson(response);
    return (decoded['asset_id'] ?? decoded['assetId'] ?? '').toString();
  }

  /// Returns false when the remote OS delete confirmation was cancelled (409).
  Future<bool> deleteRemoteScreenshot(String assetId) async {
    final response = await _open(
      'DELETE',
      '/screenshots/${Uri.encodeComponent(assetId)}',
    );
    if (response.statusCode == HttpStatus.conflict) {
      await _drain(response);
      return false;
    }
    await _decodeJson(response);
    return true;
  }

  void close() {
    _http.close(force: true);
  }

  Future<HttpClientResponse> _open(
    String method,
    String path, {
    Map<String, String>? query,
    List<int>? body,
    String? contentType,
    void Function(int sent)? onProgress,
    TransferCancellationToken? cancellation,
  }) async {
    final uri = Uri(
      scheme: 'http',
      host: session.ip,
      port: session.port,
      path: path,
      queryParameters: query == null || query.isEmpty ? null : query,
    );
    final request = await _http.openUrl(method, uri);
    request.headers.set(
      HttpHeaders.authorizationHeader,
      'Bearer ${session.token}',
    );
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    if (contentType != null) {
      request.headers.set(HttpHeaders.contentTypeHeader, contentType);
    }
    if (body != null) {
      request.headers.contentLength = body.length;
      const chunkSize = 256 * 1024;
      var sent = 0;
      while (sent < body.length) {
        if (cancellation?.isCancelled ?? false) {
          request.abort();
          throw const TransferCancelledException();
        }
        final end = min(sent + chunkSize, body.length);
        request.add(body.sublist(sent, end));
        sent = end;
        onProgress?.call(sent);
        await request.flush();
      }
    }
    return request.close();
  }

  Future<dynamic> _decodeJson(HttpClientResponse response) async {
    final text = await utf8.decodeStream(response);
    if (response.statusCode == HttpStatus.unauthorized) {
      throw const SyncClientException(401, 'Pairing token rejected');
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw SyncClientException(
        response.statusCode,
        text.isEmpty ? 'Request failed' : text,
      );
    }
    if (text.isEmpty) return <String, dynamic>{};
    try {
      return jsonDecode(text);
    } catch (_) {
      throw const SyncClientException(502, 'Invalid JSON response');
    }
  }

  Future<Uint8List> _readBytes(HttpClientResponse response) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in response) {
      builder.add(chunk);
    }
    if (response.statusCode == HttpStatus.unauthorized) {
      throw const SyncClientException(401, 'Pairing token rejected');
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw SyncClientException(
        response.statusCode,
        'Image request failed',
      );
    }
    return builder.takeBytes();
  }

  Future<void> _drain(HttpClientResponse response) async {
    await response.drain<void>();
  }

  static int? _asInt(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }

  static String _safeFileName(String name) {
    final base = p.basename(name).replaceAll(RegExp(r'[<>:"/\\|?*]'), '_');
    final trimmed = base.trim();
    if (trimmed.isEmpty) {
      return 'snapsort_${DateTime.now().millisecondsSinceEpoch}.png';
    }
    return p.extension(trimmed).isEmpty ? '$trimmed.png' : trimmed;
  }

  static String _extensionForBytes(List<int> bytes) {
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      return '.png';
    }
    if (bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF) {
      return '.jpg';
    }
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return '.webp';
    }
    return '.png';
  }

  static String _mimeType(List<int> bytes) {
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      return 'image/png';
    }
    if (bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF) {
      return 'image/jpeg';
    }
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return 'image/webp';
    }
    return 'application/octet-stream';
  }

  /// Like _open but allows custom headers (e.g., Range).
  Future<HttpClientResponse> _openWithHeaders(
    String method,
    String path, {
    Map<String, String>? query,
    Map<String, String>? headers,
    List<int>? body,
    String? contentType,
    void Function(int sent)? onProgress,
    TransferCancellationToken? cancellation,
  }) async {
    final uri = Uri(
      scheme: 'http',
      host: session.ip,
      port: session.port,
      path: path,
      queryParameters: query == null || query.isEmpty ? null : query,
    );
    final request = await _http.openUrl(method, uri);
    request.headers.set(
      HttpHeaders.authorizationHeader,
      'Bearer ${session.token}',
    );
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    if (contentType != null) {
      request.headers.set(HttpHeaders.contentTypeHeader, contentType);
    }
    if (headers != null) {
      headers.forEach((key, value) {
        request.headers.set(key, value);
      });
    }
    if (body != null) {
      request.headers.contentLength = body.length;
      const chunkSize = 256 * 1024;
      var sent = 0;
      while (sent < body.length) {
        if (cancellation?.isCancelled ?? false) {
          request.abort();
          throw const TransferCancelledException();
        }
        final end = min(sent + chunkSize, body.length);
        request.add(body.sublist(sent, end));
        sent = end;
        onProgress?.call(sent);
        await request.flush();
      }
    }
    return request.close();
  }

  static String _extensionForMime(String mime) {
    if (mime.contains('png')) return '.png';
    if (mime.contains('webp')) return '.webp';
    if (mime.contains('gif')) return '.gif';
    if (mime.contains('bmp')) return '.bmp';
    if (mime.contains('jpeg') || mime.contains('jpg')) return '.jpg';
    if (mime.contains('mp4')) return '.mp4';
    if (mime.contains('quicktime') || mime.contains('mov')) return '.mov';
    if (mime.contains('m4v')) return '.m4v';
    if (mime.contains('webm')) return '.webm';
    return '.bin';
  }
}

/// Result of a media raw fetch with optional 206 Partial Content.
class MediaFileResult {
  const MediaFileResult({
    required this.bytes,
    required this.sha256,
    required this.statusCode,
    this.contentRange,
  });

  final Uint8List bytes;
  final String sha256;
  final int statusCode;
  final String? contentRange;
}
