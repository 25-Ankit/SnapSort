// LAN sync client used by Client Mode to talk to another SnapSort host.
//
// Uses dart:io HttpClient only (no cloud/HTTP package) and attaches the
// pairing bearer token to every request.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:snap_index/data/database_service.dart';
import 'package:snap_index/data/models/screenshot_item.dart';
import 'package:snap_index/data/models/sync_session.dart';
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
  }) : _http = httpClient ?? HttpClient();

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
}
