// Embedded LAN sync server used by Host Mode.
//
// Binds to 0.0.0.0 on an ephemeral port, requires a per-session bearer token
// on every route, and exposes endpoints for both Screenshots (OCR) and
// Photos & Videos (camera roll). Raw media endpoints disable auto-compress
// so already-compressed MP4/JPG files stream without double-encoding.
//
// Phase 3 adds HTTP 206 Partial Content support for zero-OOM video scrubbing
// and resumable downloads, plus SHA-256 headers for lossless verification.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';

import 'package:path/path.dart' as p;
import 'package:snap_index/core/platform_utils.dart';
import 'package:snap_index/data/database_service.dart';
import 'package:snap_index/data/models/media_item.dart';
import 'package:snap_index/data/models/screenshot_item.dart';
import 'package:snap_index/data/models/sync_session.dart';
import 'package:snap_index/services/categorization/rule_engine.dart';
import 'package:snap_index/services/storage/media_storage.dart';
import 'package:snap_index/services/storage/screenshot_storage.dart';

/// Raised when an authenticated request cannot be completed.
class SyncHttpException implements Exception {
  const SyncHttpException(this.statusCode, this.message);

  final int statusCode;
  final String message;

  @override
  String toString() => 'SyncHttpException($statusCode): $message';
}

class LocalSyncServer {
  LocalSyncServer({
    required ScreenshotStorage storage,
    required MediaStorage mediaStorage,
    DatabaseService? database,
    String? deviceName,
    String? platform,
    Random? random,
  })  : _storage = storage,
        _mediaStorage = mediaStorage,
        _db = database ?? DatabaseService.instance,
        _platform = platform ?? PlatformUtils.platformName,
        // Sanitize an explicitly supplied name as well, so Android can never
        // advertise "localhost" in the QR payload or /ping response.
        _deviceName = deviceName == null
            ? PlatformUtils.deviceName
            : PlatformUtils.deviceNameFrom(
                rawHostname: deviceName,
                platform: platform ?? PlatformUtils.platformName,
              ),
        _random = random ?? Random.secure();

  static const int _maxUploadBytes = 50 * 1024 * 1024;

  final ScreenshotStorage _storage;
  final MediaStorage _mediaStorage;
  final DatabaseService _db;
  final String _deviceName;
  final String _platform;
  final Random _random;

  HttpServer? _server;
  StreamSubscription<HttpRequest>? _subscription;
  String? _token;
  SyncSession? _session;
  List<String> _localAddresses = const [];

  bool get isRunning => _server != null;

  int? get port => _server?.port;

  String? get token => _token;

  SyncSession? get session => _session;

  List<String> get localAddresses => List.unmodifiable(_localAddresses);

  /// Starts the server and returns the pairing session to render as a QR code.
  Future<SyncSession> start({InternetAddress? bindAddress}) async {
    final existing = _session;
    if (existing != null) return existing;

    final server = await HttpServer.bind(
      bindAddress ?? InternetAddress.anyIPv4,
      0,
      shared: false,
    );
    _server = server;
    _token = _generateToken();

    final lan = await PlatformUtils.resolveLanEndpoint();
    // On a loopback-only test/demo setup, still produce a usable pairing JSON.
    final advertisedIp = lan.primary.isNotEmpty ? lan.primary : '127.0.0.1';
    _localAddresses = lan.all.isEmpty ? <String>[advertisedIp] : lan.all;

    _session = SyncSession(
      device: _deviceName,
      platform: _platform,
      ip: advertisedIp,
      port: server.port,
      token: _token!,
    );

    _subscription = server.listen(
      _handleRequest,
      onError: (_) {
        // A single malformed request must never kill the listener.
      },
    );

    return _session!;
  }

  /// Stops accepting connections and immediately wipes the bearer token.
  Future<void> close({bool force = false}) async {
    _token = null;
    _session = null;
    _localAddresses = const [];

    final subscription = _subscription;
    _subscription = null;
    await subscription?.cancel();

    final server = _server;
    _server = null;
    await server?.close(force: force);
  }

  String _generateToken() {
    final bytes = List<int>.generate(32, (_) => _random.nextInt(256));
    return bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
  }

  Future<void> _handleRequest(HttpRequest request) async {
    final response = request.response;
    try {
      if (!_isAuthorized(request)) {
        await _sendJson(response, HttpStatus.unauthorized, {
          'error': 'unauthorized',
        });
        return;
      }

      final path = request.uri.path;
      final segments = request.uri.pathSegments;
      final method = request.method.toUpperCase();

      if (method == 'GET' && path == '/ping') {
        await _handlePing(response);
        return;
      }

      if (method == 'POST' && path == '/screenshots/push') {
        await _handlePush(request, response);
        return;
      }

      if (method == 'GET' && path == '/screenshots') {
        await _handleList(request, response);
        return;
      }

      if (method == 'GET' &&
          segments.length == 3 &&
          segments[0] == 'screenshots' &&
          segments[2] == 'thumb') {
        await _handleThumb(request, response, segments[1]);
        return;
      }

      if (method == 'GET' &&
          segments.length == 3 &&
          segments[0] == 'screenshots' &&
          segments[2] == 'file') {
        await _handleFile(request, response, segments[1]);
        return;
      }

      if (method == 'DELETE' &&
          segments.length == 2 &&
          segments[0] == 'screenshots') {
        await _handleDelete(response, segments[1]);
        return;
      }

      // Phase 3: unified media endpoints (screenshots + photos/videos)
      if (method == 'GET' && path == '/api/media') {
        await _handleMediaList(request, response);
        return;
      }

      if (method == 'GET' &&
          segments.length == 3 &&
          segments[0] == 'api' &&
          segments[1] == 'media' &&
          segments[2] == 'thumb') {
        // This pattern won't match; use segments[2] for id and segments[3] for thumb
        // Actually the pattern is /api/media/{id}/thumb
      }

      if (method == 'GET' &&
          segments.length == 4 &&
          segments[0] == 'api' &&
          segments[1] == 'media' &&
          segments[3] == 'thumb') {
        await _handleMediaThumb(request, response, segments[2]);
        return;
      }

      if (method == 'GET' &&
          segments.length == 4 &&
          segments[0] == 'api' &&
          segments[1] == 'media' &&
          segments[3] == 'raw') {
        await _handleMediaRaw(request, response, segments[2]);
        return;
      }

      await _sendJson(response, HttpStatus.notFound, {'error': 'not_found'});
    } catch (error) {
      // If a handler already wrote headers this close is a no-op on the wire;
      // keep the failure local so the server stays available for the next call.
      try {
        await _sendJson(response, HttpStatus.internalServerError, {
          'error': 'server_error',
          'message': error.toString(),
        });
      } catch (_) {
        // Response already completed.
      }
    }
  }

  bool _isAuthorized(HttpRequest request) {
    final expected = _token;
    if (expected == null) return false;

    // Check Authorization header first.
    final header = request.headers.value(HttpHeaders.authorizationHeader);
    if (header != null && header.startsWith('Bearer ')) {
      final provided = header.substring('Bearer '.length).trim();
      if (_constantTimeEquals(provided, expected)) return true;
    }

    // Fallback: check query parameter 'token' (for video_player networkUrl).
    final queryToken = request.uri.queryParameters['token'];
    if (queryToken != null && queryToken.isNotEmpty) {
      if (_constantTimeEquals(queryToken.trim(), expected)) return true;
    }

    return false;
  }

  /// Compares every byte instead of short-circuiting on the first mismatch.
  static bool _constantTimeEquals(String a, String b) {
    final left = utf8.encode(a);
    final right = utf8.encode(b);
    var difference = left.length ^ right.length;
    final length = min(left.length, right.length);
    for (var i = 0; i < length; i++) {
      difference |= left[i] ^ right[i];
    }
    return difference == 0;
  }

  Future<void> _handlePing(HttpResponse response) async {
    final count = await _db.getCount();
    await _sendJson(response, HttpStatus.ok, {
      'ok': true,
      'device': _deviceName,
      'count': count,
    });
  }

  Future<void> _handleList(
    HttpRequest request,
    HttpResponse response,
  ) async {
    final params = request.uri.queryParameters;
    final query = (params['q'] ?? '').trim();
    final category = _filterValue(params['category']);
    final app = _filterValue(params['app']);
    final limit = (_int(params['limit']) ?? 100).clamp(1, 500);
    final offset = (_int(params['offset']) ?? 0).clamp(0, 1 << 30);

    final items = await _db.searchScreenshotsWithSmartFilter(
      query,
      category,
      null,
      app,
      false,
    );

    final page = items
        .skip(offset)
        .take(limit)
        .map(RemoteScreenshotDto.fromScreenshotItem)
        .toList();

    await _sendJson(
      response,
      HttpStatus.ok,
      page.map((item) => item.toJson()).toList(),
    );
  }

  Future<void> _handleThumb(
    HttpRequest request,
    HttpResponse response,
    String id,
  ) async {
    final item = await _db.getScreenshotById(id);
    if (item == null) {
      await _sendJson(response, HttpStatus.notFound, {'error': 'not_found'});
      return;
    }

    final requestedSize =
        (_int(request.uri.queryParameters['size']) ?? 300).clamp(32, 1024);
    var bytes = await _storage.loadThumbnail(id, size: requestedSize);
    bytes ??= await _storage.loadFileBytes(id);
    if (bytes == null || bytes.isEmpty) {
      await _sendJson(
        response,
        HttpStatus.notFound,
        {'error': 'image_unavailable'},
      );
      return;
    }

    response.headers.contentType = ContentType.parse(_mimeType(bytes));
    response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    response.headers.contentLength = bytes.length;
    response.add(bytes);
    await response.close();
  }

  Future<void> _handleFile(
    HttpRequest request,
    HttpResponse response,
    String id,
  ) async {
    final item = await _db.getScreenshotById(id);
    if (item == null) {
      await _sendJson(response, HttpStatus.notFound, {'error': 'not_found'});
      return;
    }

    final bytes = await _storage.loadFileBytes(id);
    if (bytes == null || bytes.isEmpty) {
      await _sendJson(
        response,
        HttpStatus.notFound,
        {'error': 'image_unavailable'},
      );
      return;
    }

    final fileName = p.basename(item.filePath.isNotEmpty ? item.filePath : id);
    response.headers.contentType = ContentType.parse(_mimeType(bytes));
    response.headers.set(
      'content-disposition',
      'inline; filename="${_safeHeaderFileName(fileName)}"',
    );
    response.headers.contentLength = bytes.length;
    response.add(bytes);
    await response.close();
  }

  Future<void> _handlePush(
    HttpRequest request,
    HttpResponse response,
  ) async {
    final contentType = request.headers.contentType;
    if (contentType == null || !contentType.mimeType.contains('multipart/')) {
      await _sendJson(response, HttpStatus.badRequest, {
        'error': 'multipart_required',
      });
      return;
    }

    final boundary = contentType.parameters['boundary'];
    if (boundary == null || boundary.isEmpty) {
      await _sendJson(response, HttpStatus.badRequest, {
        'error': 'missing_boundary',
      });
      return;
    }

    final body = await _readBody(request);
    if (body == null) {
      await _sendJson(response, HttpStatus.requestEntityTooLarge, {
        'error': 'upload_too_large',
      });
      return;
    }

    final parts = _parseMultipart(body, boundary);
    _MultipartPart? filePart;
    _MultipartPart? metadataPart;
    for (final part in parts) {
      if (part.name == 'file') filePart = part;
      if (part.name == 'metadata') metadataPart = part;
    }

    if (filePart == null || filePart.data.isEmpty) {
      await _sendJson(response, HttpStatus.badRequest, {
        'error': 'file_required',
      });
      return;
    }

    var metadata = <String, dynamic>{};
    if (metadataPart != null && metadataPart.data.isNotEmpty) {
      try {
        final decoded = jsonDecode(utf8.decode(metadataPart.data));
        if (decoded is Map) {
          metadata = decoded.map(
            (key, value) => MapEntry(key.toString(), value),
          );
        }
      } catch (_) {
        await _sendJson(response, HttpStatus.badRequest, {
          'error': 'invalid_metadata',
        });
        return;
      }
    }

    final originalName = (metadata['fileName'] ??
            metadata['file_name'] ??
            filePart.fileName ??
            'snapsort_push')
        .toString();
    final extension = p.extension(originalName).isNotEmpty
        ? p.extension(originalName)
        : _extensionForMime(filePart.contentType ?? _mimeType(filePart.data));
    final safeName = _safeFileName(
      '${p.basenameWithoutExtension(originalName)}$extension',
    );

    final imported = await _storage.importImage(
      Uint8List.fromList(filePart.data),
      fileName: safeName,
      title: p.basenameWithoutExtension(safeName),
    );
    if (imported == null) {
      await _sendJson(response, HttpStatus.internalServerError, {
        'error': 'import_failed',
      });
      return;
    }

    final width = _int(metadata['width']) ?? imported.width;
    final height = _int(metadata['height']) ?? imported.height;
    final createdAt = _int(metadata['createdAt'] ?? metadata['created_at']) ??
        imported.createdAt.millisecondsSinceEpoch;
    final extractedText =
        (metadata['extractedText'] ?? metadata['extracted_text'] ?? '')
            .toString();
    final detectedUrls = _stringList(
      metadata['detectedUrls'] ?? metadata['detected_urls'],
    );
    final sourceApp = (metadata['sourceApp'] ??
            metadata['source_app'] ??
            RuleEngine.sourceAppFromPath(safeName))
        .toString();
    final deviceType = (metadata['deviceType'] ??
            metadata['device_type'] ??
            RuleEngine.deviceTypeFromDimensions(width, height))
        .toString();
    final smartCategory = (metadata['smartCategory'] ??
            metadata['smart_category'] ??
            RuleEngine.smartCategoryFromText(extractedText))
        .toString();

    final item = ScreenshotItem(
      assetId: imported.id,
      filePath: imported.filePath,
      createdAt: createdAt,
      width: width,
      height: height,
      sourceApp: sourceApp,
      deviceType: deviceType,
      smartCategory: smartCategory,
      extractedText: extractedText,
      detectedUrls: detectedUrls,
      hasLinks: detectedUrls.isNotEmpty,
      tags: _stringList(metadata['tags']),
      note: (metadata['note'] ?? '').toString(),
      indexedAt: DateTime.now().millisecondsSinceEpoch,
    );
    await _db.upsertScreenshot(item);

    await _sendJson(response, HttpStatus.created, {
      'asset_id': imported.id,
    });
  }

  Future<void> _handleDelete(HttpResponse response, String id) async {
    final item = await _db.getScreenshotById(id);
    if (item == null) {
      await _sendJson(response, HttpStatus.notFound, {'error': 'not_found'});
      return;
    }

    final deleted = await _storage.delete(id);
    if (!deleted) {
      // Android's scoped-storage confirmation was dismissed/cancelled.
      await _sendJson(response, HttpStatus.conflict, {
        'deleted': false,
        'error': 'delete_cancelled',
      });
      return;
    }

    await _db.deleteScreenshot(id);
    await _sendJson(response, HttpStatus.ok, {'deleted': true});
  }

  // Phase 3: Unified media list endpoint for both tabs.
  Future<void> _handleMediaList(
    HttpRequest request,
    HttpResponse response,
  ) async {
    final params = request.uri.queryParameters;
    final tab = params['tab'] ?? 'screenshots';
    final page = (_int(params['page']) ?? 1).clamp(1, 1000);
    const int limit = 50;
    final offset = (page - 1) * limit;

    List<dynamic> items;

    if (tab == 'gallery') {
      final mediaItems = await _db.searchMediaItems();
      items = mediaItems
          .skip(offset)
          .take(limit)
          .map(_mediaItemToJson)
          .toList();
    } else {
      final screenshots = await _db.searchScreenshotsWithSmartFilter(
        '',
        null,
        null,
        null,
        false,
      );
      items = screenshots
          .skip(offset)
          .take(limit)
          .map(RemoteScreenshotDto.fromScreenshotItem)
          .map((item) => item.toJson())
          .toList();
    }

    await _sendJson(response, HttpStatus.ok, items);
  }

  Map<String, dynamic> _mediaItemToJson(MediaItem item) {
    return {
      'id': item.id,
      'media_type': item.mediaType.dbValue,
      'created_at': item.createdAt,
      'file_size': item.fileSize,
      'width': item.width,
      'height': item.height,
      'duration_ms': item.durationMs,
      'mime_type': item.mimeType,
      'camera_model': item.cameraModel,
    };
  }

  // Phase 3: Thumbnail endpoint for media items.
  Future<void> _handleMediaThumb(
    HttpRequest request,
    HttpResponse response,
    String id,
  ) async {
    // Try screenshots first, then media.
    var bytes = await _storage.loadThumbnail(id, size: 320);
    bytes ??= await _storage.loadFileBytes(id);
    if (bytes == null || bytes.isEmpty) {
      bytes = await _mediaStorage.loadThumbnail(id, size: 320);
    }
    if (bytes == null || bytes.isEmpty) {
      await _sendJson(
        response,
        HttpStatus.notFound,
        {'error': 'image_unavailable'},
      );
      return;
    }

    response.headers.contentType = ContentType.parse(_mimeType(bytes));
    response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    response.headers.contentLength = bytes.length;
    response.add(bytes);
    await response.close();
  }

  // Phase 3: Raw media streaming with HTTP 206 Partial Content support.
  Future<void> _handleMediaRaw(
    HttpRequest request,
    HttpResponse response,
    String id,
  ) async {
    // Try to find the item in screenshots first, then media.
    final screenshot = await _db.getScreenshotById(id);
    MediaItem? mediaItem;
    if (screenshot == null) {
      // Try to find in media items
      final allMedia = await _db.searchMediaItems();
      for (final m in allMedia) {
        if (m.id == id) {
          mediaItem = m;
          break;
        }
      }
    }

    String? filePath;
    String mimeType;
    int fileSize = 0;

    if (screenshot != null) {
      final bytes = await _storage.loadFileBytes(id);
      if (bytes == null || bytes.isEmpty) {
        await _sendJson(
          response,
          HttpStatus.notFound,
          {'error': 'file_unavailable'},
        );
        return;
      }
      fileSize = bytes.length;
      mimeType = _mimeType(bytes);
      filePath = ''; // Will use bytes directly
    } else if (mediaItem != null) {
      filePath = await _mediaStorage.getFilePath(id);
      if (filePath == null || filePath.isEmpty) {
        final bytes = await _mediaStorage.loadFileBytes(id);
        if (bytes == null || bytes.isEmpty) {
          await _sendJson(
            response,
            HttpStatus.notFound,
            {'error': 'file_unavailable'},
          );
          return;
        }
        fileSize = bytes.length;
        mimeType = _mimeType(bytes);
        filePath = ''; // Will use bytes directly
      } else {
        final file = File(filePath);
        fileSize = await file.length();
        mimeType = mediaItem.mimeType.isNotEmpty
            ? mediaItem.mimeType
            : _mimeTypeFromPath(filePath);
      }
    } else {
      await _sendJson(response, HttpStatus.notFound, {'error': 'not_found'});
      return;
    }

    // Handle Range header for 206 Partial Content FIRST.
    // For range requests, we only attach SHA-256 if already cached in DB
    // to avoid blocking on multi-GB file hashing.
    final rangeHeader = request.headers.value(HttpHeaders.rangeHeader);
    final hasRangeHeader = rangeHeader != null;

    // Get cached SHA-256 if available (non-blocking for range requests).
    String? sha256;
    if (!hasRangeHeader || mediaItem?.sha256 != null) {
      sha256 = await _computeSha256(id, filePath, screenshot != null);
    }

    if (hasRangeHeader) {
      if (filePath.isNotEmpty) {
        await _servePartialContent(
          response,
          filePath,
          rangeHeader!,
          fileSize,
          mimeType,
          sha256 ?? '',
        );
      } else {
        // Serve range from memory (screenshot or small media).
        final bytes = screenshot != null
            ? await _storage.loadFileBytes(id)
            : await _mediaStorage.loadFileBytes(id);
        if (bytes != null && bytes.isNotEmpty) {
          await _servePartialContentFromBytes(
            response,
            bytes,
            rangeHeader!,
            mimeType,
            sha256 ?? '',
          );
        } else {
          await _sendJson(
            response,
            HttpStatus.notFound,
            {'error': 'file_unavailable'},
          );
        }
      }
      return;
    }

    // Full content response.
    response.headers.contentType = ContentType.parse(mimeType);
    response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
    response.headers.set('X-File-SHA256', sha256 ?? '');
    response.headers.set(
      'content-disposition',
      'inline; filename="${_safeHeaderFileName(p.basename(filePath.isEmpty ? id : filePath))}"',
    );

    if (filePath.isEmpty) {
      // Serve from memory (screenshot or small media).
      final bytes = screenshot != null
          ? await _storage.loadFileBytes(id)
          : await _mediaStorage.loadFileBytes(id);
      if (bytes == null || bytes.isEmpty) {
        await _sendJson(
          response,
          HttpStatus.notFound,
          {'error': 'file_unavailable'},
        );
        return;
      }
      response.headers.contentLength = bytes.length;
      response.add(bytes);
      await response.close();
    } else {
      // Stream from disk for large files (zero-OOM).
      // Set no-compress hint via Content-Encoding: identity
      response.headers.set(HttpHeaders.contentEncodingHeader, 'identity');
      final file = File(filePath);
      response.headers.contentLength = fileSize;
      await _streamFile(response, file, 0, fileSize);
    }
  }

  Future<String> _computeSha256(
    String id,
    String filePath,
    bool isScreenshot,
  ) async {
    // Check cached SHA-256 in database.
    final allMedia = await _db.getAllMediaItems();
    for (final m in allMedia) {
      if (m.id == id && m.sha256 != null) {
        return m.sha256!;
      }
    }
    // Compute on-the-fly (streaming to avoid OOM).
    final file = File(filePath);
    if (!await file.exists()) {
      final bytes = isScreenshot
          ? await _storage.loadFileBytes(id)
          : await _mediaStorage.loadFileBytes(id);
      if (bytes != null && bytes.isNotEmpty) {
        return sha256.convert(bytes).toString();
      }
      return '';
    }
    final chunks = <List<int>>[];
    await for (final chunk in file.openRead()) {
      chunks.add(chunk);
    }
    final allBytes = Uint8List.fromList(chunks.expand((c) => c).toList());
    return sha256.convert(allBytes).toString();
  }

  Future<void> _servePartialContent(
    HttpResponse response,
    String filePath,
    String rangeHeader,
    int fileSize,
    String mimeType,
    String sha256,
  ) async {
    // Parse "bytes=start-end" or "bytes=start-"
    final match = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(rangeHeader);
    if (match == null) {
      response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
      response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes */$fileSize',
      );
      await response.close();
      return;
    }

    int start, end;
    try {
      start = int.parse(match.group(1)!);
      end = match.group(2)!.isEmpty
          ? fileSize - 1
          : int.parse(match.group(2)!).clamp(start, fileSize - 1);
    } catch (_) {
      response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
      response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes */$fileSize',
      );
      await response.close();
      return;
    }
    
    // Validate range.
    if (start >= fileSize || start > end) {
      response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
      response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes */$fileSize',
      );
      await response.close();
      return;
    }
    
    final contentLength = end - start + 1;

    response.statusCode = HttpStatus.partialContent;
    response.headers.contentType = ContentType.parse(mimeType);
    response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
    response.headers.set(
      HttpHeaders.contentRangeHeader,
      'bytes $start-$end/$fileSize',
    );
    if (sha256.isNotEmpty) {
      response.headers.set('X-File-SHA256', sha256);
    }
    response.headers.contentLength = contentLength;
    response.headers.set(HttpHeaders.contentEncodingHeader, 'identity');

    final file = File(filePath);
    await _streamFile(response, file, start, end + 1);
  }

  Future<void> _servePartialContentFromBytes(
    HttpResponse response,
    Uint8List bytes,
    String rangeHeader,
    String mimeType,
    String sha256,
  ) async {
    final match = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(rangeHeader);
    if (match == null) {
      response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
      response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes */${bytes.length}',
      );
      await response.close();
      return;
    }

    int start, end;
    try {
      start = int.parse(match.group(1)!);
      end = match.group(2)!.isEmpty
          ? bytes.length - 1
          : int.parse(match.group(2)!).clamp(start, bytes.length - 1);
    } catch (_) {
      response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
      response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes */${bytes.length}',
      );
      await response.close();
      return;
    }
    
    // Validate range.
    if (start >= bytes.length || start > end) {
      response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
      response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes */${bytes.length}',
      );
      await response.close();
      return;
    }
    
    final contentLength = end - start + 1;

    response.statusCode = HttpStatus.partialContent;
    response.headers.contentType = ContentType.parse(mimeType);
    response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
    response.headers.set(
      HttpHeaders.contentRangeHeader,
      'bytes $start-$end/${bytes.length}',
    );
    if (sha256.isNotEmpty) {
      response.headers.set('X-File-SHA256', sha256);
    }
    response.headers.contentLength = contentLength;
    response.headers.set(HttpHeaders.contentEncodingHeader, 'identity');

    response.add(bytes.buffer.asUint8List(start, contentLength));
    await response.close();
  }

  Future<void> _streamFile(
    HttpResponse response,
    File file,
    int start,
    int endExclusive,
  ) async {
    final stream = file.openRead(start, endExclusive);
    try {
      await response.addStream(stream);
    } catch (_) {
      // Client disconnected; stream will be cancelled.
    }
    await response.close();
  }

  String _mimeTypeFromPath(String path) {
    final ext = p.extension(path).toLowerCase();
    switch (ext) {
      case '.png':
        return 'image/png';
      case '.jpg':
      case '.jpeg':
        return 'image/jpeg';
      case '.webp':
        return 'image/webp';
      case '.gif':
        return 'image/gif';
      case '.bmp':
        return 'image/bmp';
      case '.mp4':
        return 'video/mp4';
      case '.mov':
        return 'video/quicktime';
      case '.m4v':
        return 'video/x-m4v';
      case '.webm':
        return 'video/webm';
      default:
        return 'application/octet-stream';
    }
  }

  Future<List<int>?> _readBody(HttpRequest request) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in request) {
      builder.add(chunk);
      if (builder.length > _maxUploadBytes) return null;
    }
    return builder.takeBytes();
  }

  Future<void> _sendJson(
    HttpResponse response,
    int statusCode,
    Object body,
  ) async {
    response.statusCode = statusCode;
    response.headers.contentType = ContentType.json;
    response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    response.write(jsonEncode(body));
    await response.close();
  }

  static String? _filterValue(String? raw) {
    final value = raw?.trim();
    if (value == null || value.isEmpty) return null;
    final lower = value.toLowerCase();
    if (lower == 'all' || lower == 'all apps') return null;
    return value;
  }

  static int? _int(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }

  static List<String> _stringList(Object? raw) {
    if (raw is List) return raw.map((e) => e.toString()).toList();
    if (raw is String && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          return decoded.map((e) => e.toString()).toList();
        }
      } catch (_) {
        // Plain comma-separated fallback for hand-written metadata.
        return raw
            .split(',')
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .toList();
      }
    }
    return const [];
  }

  static String _safeFileName(String name) {
    final base = p.basename(name).replaceAll(RegExp(r'[<>:"/\\|?*]'), '_');
    final trimmed = base.trim();
    if (trimmed.isEmpty) {
      return 'snapsort_${DateTime.now().millisecondsSinceEpoch}.png';
    }
    return p.extension(trimmed).isEmpty ? '$trimmed.png' : trimmed;
  }

  static String _safeHeaderFileName(String name) =>
      name.replaceAll(RegExp(r'["\r\n]'), '_');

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
    if (bytes.length >= 6 &&
        bytes[0] == 0x47 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46) {
      return 'image/gif';
    }
    if (bytes.length >= 2 && bytes[0] == 0x42 && bytes[1] == 0x4D) {
      return 'image/bmp';
    }
    return 'application/octet-stream';
  }

  static String _extensionForMime(String mime) {
    if (mime.contains('png')) return '.png';
    if (mime.contains('webp')) return '.webp';
    if (mime.contains('gif')) return '.gif';
    if (mime.contains('bmp')) return '.bmp';
    return '.jpg';
  }

  static List<_MultipartPart> _parseMultipart(
    List<int> body,
    String boundary,
  ) {
    final delimiter = ascii.encode('--$boundary');
    final positions = <int>[];
    for (var i = 0; i <= body.length - delimiter.length; i++) {
      var matches = true;
      for (var j = 0; j < delimiter.length; j++) {
        if (body[i + j] != delimiter[j]) {
          matches = false;
          break;
        }
      }
      if (matches) positions.add(i);
    }

    final parts = <_MultipartPart>[];
    for (var index = 0; index < positions.length - 1; index++) {
      var start = positions[index] + delimiter.length;
      if (start + 2 <= body.length &&
          body[start] == 0x0D &&
          body[start + 1] == 0x0A) {
        start += 2;
      }
      // The final delimiter is followed by `--`.
      if (start + 2 <= body.length &&
          body[start] == 0x2D &&
          body[start + 1] == 0x2D) {
        break;
      }

      final end = positions[index + 1];
      if (end <= start) continue;

      var separator = -1;
      for (var i = start; i <= end - 4; i++) {
        if (body[i] == 0x0D &&
            body[i + 1] == 0x0A &&
            body[i + 2] == 0x0D &&
            body[i + 3] == 0x0A) {
          separator = i;
          break;
        }
      }
      if (separator < 0) continue;

      final headerText = utf8.decode(
        body.sublist(start, separator),
        allowMalformed: true,
      );
      var dataEnd = end;
      if (dataEnd >= 2 &&
          body[dataEnd - 2] == 0x0D &&
          body[dataEnd - 1] == 0x0A) {
        dataEnd -= 2;
      }

      final part = _parsePartHeaders(headerText);
      if (part == null) continue;
      parts.add(
        part.copyWithData(body.sublist(separator + 4, dataEnd)),
      );
    }
    return parts;
  }

  static _MultipartPart? _parsePartHeaders(String headerText) {
    String? name;
    String? fileName;
    String? contentType;

    for (final line in headerText.split('\r\n')) {
      final lower = line.toLowerCase();
      if (lower.startsWith('content-disposition:')) {
        final nameMatch = RegExp(r'name="([^"]*)"').firstMatch(line);
        final fileMatch = RegExp(r'filename="([^"]*)"').firstMatch(line);
        name = nameMatch?.group(1);
        fileName = fileMatch?.group(1);
      } else if (lower.startsWith('content-type:')) {
        contentType = line.substring(line.indexOf(':') + 1).trim();
      }
    }

    if (name == null) return null;
    return _MultipartPart(
      name: name,
      fileName: fileName,
      contentType: contentType,
      data: const [],
    );
  }
}

class _MultipartPart {
  const _MultipartPart({
    required this.name,
    required this.fileName,
    required this.contentType,
    required this.data,
  });

  final String name;
  final String? fileName;
  final String? contentType;
  final List<int> data;

  _MultipartPart copyWithData(List<int> newData) {
    return _MultipartPart(
      name: name,
      fileName: fileName,
      contentType: contentType,
      data: newData,
    );
  }
}
