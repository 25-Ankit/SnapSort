// Host-server lifecycle, pairing state, and active remote-client connection.

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:snap_index/core/platform_utils.dart';
import 'package:snap_index/data/database_service.dart';
import 'package:snap_index/data/models/media_item.dart';
import 'package:snap_index/data/models/remote_media_dto.dart';
import 'package:snap_index/data/models/screenshot_item.dart';
import 'package:snap_index/data/models/sync_session.dart';
import 'package:snap_index/services/notifications/transfer_foreground_service.dart';
import 'package:snap_index/services/storage/media_storage.dart';
import 'package:snap_index/services/storage/screenshot_storage.dart';
import 'package:snap_index/services/storage/storage_factory.dart';
import 'package:snap_index/services/sync/local_sync_client.dart';
import 'package:snap_index/services/sync/local_sync_server.dart';
import 'package:snap_index/state/settings_provider.dart';

class SyncProvider extends ChangeNotifier with WidgetsBindingObserver {
  SyncProvider({
    ScreenshotStorage? storage,
    MediaStorage? mediaStorage,
    DatabaseService? database,
    SettingsProvider? settings,
  })  : _storage = storage ?? createScreenshotStorage(),
        _mediaStorage = mediaStorage ?? createMediaStorage(),
        _db = database ?? DatabaseService.instance,
        _settings = settings;

  final ScreenshotStorage _storage;
  final MediaStorage _mediaStorage;
  final DatabaseService _db;
  final SettingsProvider? _settings;

  LocalSyncServer? _server;
  LocalSyncClient? _client;
  SyncSession? _hostSession;
  SyncSession? _remoteSession;

  bool _isHosting = false;
  bool _isStartingHost = false;
  bool _isConnecting = false;
  bool _observerAttached = false;
  bool _disposed = false;

  String? _errorMessage;
  String? _remoteDevice;
  int _remoteCount = 0;
  final Set<String> _savedRemoteAssetIds = <String>{};

  bool get isHosting => _isHosting;
  bool get isStartingHost => _isStartingHost;
  bool get isConnected => _client != null;
  bool get isConnecting => _isConnecting;
  SyncSession? get hostSession => _hostSession;
  SyncSession? get remoteSession => _remoteSession;
  String? get remoteDevice => _remoteDevice;
  int get remoteCount => _remoteCount;
  String? get errorMessage => _errorMessage;
  List<String> get hostAddresses => _server?.localAddresses ?? const [];

  /// True when this remote screenshot was already saved during the current
  /// connection (used for the "Save again?" confirmation).
  bool isRemoteScreenshotSaved(String assetId) =>
      _savedRemoteAssetIds.contains(assetId);

  /// Normalizes low-level socket/timeout failures into a user-facing message.
  static String friendlyError(Object error) {
    if (isConnectionError(error)) return 'Host disconnected or unreachable';
    final message = error.toString();
    return message.startsWith('Exception: ')
        ? message.substring('Exception: '.length)
        : message;
  }

  /// Detects transport-level failures that mean the host went away rather
  /// than a protocol/authentication error.
  static bool isConnectionError(Object error) {
    if (error is SocketException ||
        error is TimeoutException ||
        error is HttpException) {
      return true;
    }
    final message = error.toString().toLowerCase();
    return message.contains('errno = 111') ||
        message.contains('connection refused') ||
        message.contains('connection reset') ||
        message.contains('network is unreachable') ||
        message.contains('host is unreachable') ||
        message.contains('timed out');
  }

  ScreenshotStorage get storage => _storage;

  void _attachObserver() {
    if (_observerAttached) return;
    try {
      WidgetsBinding.instance.addObserver(this);
      _observerAttached = true;
    } catch (_) {
      // Some lightweight tests do not initialize the widgets binding.
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void clearError() {
    if (_errorMessage == null) return;
    _errorMessage = null;
    _notify();
  }

  /// Starts Host Mode and returns the pairing session for the QR code.
  Future<SyncSession?> startHosting() async {
    if (_isHosting || _isStartingHost) return _hostSession;
    _isStartingHost = true;
    _errorMessage = null;
    _attachObserver();
    _notify();

    LocalSyncServer? server;
    try {
      server = LocalSyncServer(
        storage: _storage,
        mediaStorage: _mediaStorage,
        database: _db,
        deviceName: _settings?.deviceNameFor(PlatformUtils.platformName),
      );
      final session = await server.start();
      _server = server;
      _hostSession = session;
      _isHosting = true;
      _errorMessage = null;
      return session;
    } catch (error) {
      await server?.close(force: true);
      _errorMessage = 'Could not start host mode: $error';
      return null;
    } finally {
      _isStartingHost = false;
      _notify();
    }
  }

  /// Stops Host Mode, closes the HTTP server, and wipes the session token.
  Future<void> stopHosting() async {
    final server = _server;
    _server = null;
    _hostSession = null;
    _isHosting = false;
    _notify();
    if (server != null) {
      await server.close(force: true);
    }
  }

  Future<bool> connect(SyncSession session) async {
    if (!session.isValid) {
      _errorMessage = 'That pairing code is not a valid SnapSort session.';
      _notify();
      return false;
    }

    _attachObserver();
    _isConnecting = true;
    _errorMessage = null;
    _notify();

    disconnect();
    final client = LocalSyncClient(session: session);
    try {
      final ping = await client.ping();
      _client = client;
      _remoteSession = session;
      final reported = (ping['device'] ?? session.device).toString().trim();
      _remoteDevice = reported.isEmpty ||
              reported.toLowerCase() == 'localhost' ||
              reported == '127.0.0.1'
          ? PlatformUtils.fallbackDeviceName(session.platform)
          : reported;
      final count = ping['count'];
      _remoteCount = count is int ? count : int.tryParse('$count') ?? 0;
      _errorMessage = null;
      return true;
    } catch (error) {
      client.close();
      _errorMessage = isConnectionError(error)
          ? friendlyError(error)
          : 'Connection failed: ${friendlyError(error)}';
      return false;
    } finally {
      _isConnecting = false;
      _notify();
    }
  }

  /// Manual IP / port / token pairing used on Windows and as a QR fallback.
  Future<bool> connectManual({
    required String ip,
    required int port,
    required String token,
  }) {
    final session = SyncSession(
      device: 'Remote SnapSort',
      platform: 'unknown',
      ip: ip.trim(),
      port: port,
      token: token.trim(),
    );
    return connect(session);
  }

  Future<bool> connectFromPayload(String payload) async {
    final session = SyncSession.tryParse(payload);
    if (session == null) {
      _errorMessage = 'Paste a valid SnapSort pairing JSON.';
      _notify();
      return false;
    }
    return connect(session);
  }

  void disconnect() {
    _client?.close();
    _client = null;
    _remoteSession = null;
    _remoteDevice = null;
    _remoteCount = 0;
    _savedRemoteAssetIds.clear();
    _notify();
  }

  Future<List<RemoteScreenshotDto>> fetchRemoteScreenshots({
    String query = '',
    String? category,
    String? app,
    int limit = 100,
    int offset = 0,
  }) async {
    final client = _client;
    if (client == null) {
      throw const SyncClientException(400, 'No remote device connected');
    }
    final items = await client.fetchScreenshots(
      query: query,
      category: category,
      app: app,
      limit: limit,
      offset: offset,
    );
    _remoteCount = client.remoteCount ?? _remoteCount;
    return items;
  }

  Future<Uint8List> fetchRemoteThumbnail(
    String assetId, {
    int size = 300,
  }) {
    final client = _client;
    if (client == null) {
      throw const SyncClientException(400, 'No remote device connected');
    }
    return client.fetchThumbnail(assetId, size: size);
  }

  Future<Uint8List> fetchRemoteFile(String assetId) {
    final client = _client;
    if (client == null) {
      throw const SyncClientException(400, 'No remote device connected');
    }
    return client.fetchFile(assetId);
  }

  Future<ScreenshotItem> saveRemoteScreenshot(RemoteScreenshotDto item) async {
    final client = _client;
    if (client == null) {
      throw const SyncClientException(400, 'No remote device connected');
    }

    final transferId = 'download-${item.assetId}';
    final cancellation = TransferCancellationToken();
    final foreground = TransferForegroundService.instance;
    foreground.registerCancel(transferId, cancellation.cancel);
    await foreground.start(
      id: transferId,
      title: 'Downloading from remote',
      text: 'Preparing transfer…',
      indeterminate: true,
    );

    try {
      final saved = await client.saveRemoteScreenshot(
        item,
        storage: _storage,
        database: _db,
        cancellation: cancellation,
        onProgress: (received, total) {
          final text = total > 0
              ? '${TransferForegroundService.formatBytes(received)}'
                  ' / ${TransferForegroundService.formatBytes(total)}'
              : TransferForegroundService.formatBytes(received);
          unawaited(
            foreground.update(
              id: transferId,
              progress: received,
              maxProgress: total > 0 ? total : 0,
              text: text,
            ),
          );
        },
      );
      _savedRemoteAssetIds.add(item.assetId);
      _notify();
      return saved;
    } on TransferCancelledException {
      throw const SyncClientException(499, 'Transfer cancelled');
    } finally {
      foreground.unregisterCancel(transferId);
      await foreground.stop(id: transferId);
    }
  }

  // Phase 3: Media (Photos & Videos) tab support.

  /// Fetches paginated media items from the remote device.
  /// tab: 'screenshots' or 'gallery' (photos & videos).
  Future<List<RemoteMediaDto>> fetchRemoteMediaItems({
    String tab = 'screenshots',
    int page = 1,
  }) async {
    final client = _client;
    if (client == null) {
      throw const SyncClientException(400, 'No remote device connected');
    }
    return client.fetchMediaItems(tab: tab, page: page);
  }

  /// Fetches a thumbnail for a remote media item.
  Future<Uint8List> fetchRemoteMediaThumbnail(String assetId, {int size = 320}) {
    final client = _client;
    if (client == null) {
      throw const SyncClientException(400, 'No remote device connected');
    }
    return client.fetchMediaThumbnail(assetId, size: size);
  }

  /// Downloads a remote media item (photo or video) with SHA-256 verification,
  /// resumable range support, and live progress in the foreground notification.
  Future<MediaItem> saveRemoteMedia(RemoteMediaDto item) async {
    final client = _client;
    if (client == null) {
      throw const SyncClientException(400, 'No remote device connected');
    }

    final transferId = 'download-media-${item.id}';
    final cancellation = TransferCancellationToken();
    final foreground = TransferForegroundService.instance;
    foreground.registerCancel(transferId, cancellation.cancel);
    await foreground.start(
      id: transferId,
      title: 'Downloading ${item.isVideo ? 'video' : 'photo'}',
      text: 'Preparing transfer…',
      indeterminate: true,
    );

    try {
      final saved = await client.saveRemoteMedia(
        item,
        storage: _mediaStorage,
        database: _db,
        cancellation: cancellation,
        onProgress: (received, total) {
          final text = total > 0
              ? '${TransferForegroundService.formatBytes(received)}'
                  ' / ${TransferForegroundService.formatBytes(total)}'
              : TransferForegroundService.formatBytes(received);
          unawaited(
            foreground.update(
              id: transferId,
              progress: received,
              maxProgress: total > 0 ? total : 0,
              text: text,
            ),
          );
        },
      );
      _savedRemoteAssetIds.add(item.id);
      _notify();
      return saved;
    } on TransferCancelledException {
      throw const SyncClientException(499, 'Transfer cancelled');
    } finally {
      foreground.unregisterCancel(transferId);
      await foreground.stop(id: transferId);
    }
  }

  Future<String> pushLocalScreenshot(ScreenshotItem item) async {
    final client = _client;
    if (client == null) {
      throw const SyncClientException(400, 'No remote device connected');
    }
    final bytes = await _storage.loadFileBytes(item.assetId);
    if (bytes == null || bytes.isEmpty) {
      throw const SyncClientException(404, 'Screenshot file is unavailable');
    }

    final transferId = 'upload-${item.assetId}';
    final cancellation = TransferCancellationToken();
    final foreground = TransferForegroundService.instance;
    foreground.registerCancel(transferId, cancellation.cancel);
    await foreground.start(
      id: transferId,
      title: 'Uploading to remote',
      text: 'Sending ${TransferForegroundService.formatBytes(bytes.length)}…',
      indeterminate: true,
    );
    try {
      return await client.pushScreenshot(
        item,
        bytes,
        cancellation: cancellation,
        onProgress: (sent) {
          final clamped = sent.clamp(0, bytes.length);
          final text = '${TransferForegroundService.formatBytes(clamped)}'
              ' / ${TransferForegroundService.formatBytes(bytes.length)}';
          unawaited(
            foreground.update(
              id: transferId,
              progress: clamped,
              maxProgress: bytes.length,
              text: text,
            ),
          );
        },
      );
    } on TransferCancelledException {
      throw const SyncClientException(499, 'Transfer cancelled');
    } finally {
      foreground.unregisterCancel(transferId);
      await foreground.stop(id: transferId);
    }
  }

  Future<bool> deleteRemoteScreenshot(String assetId) async {
    final client = _client;
    if (client == null) {
      throw const SyncClientException(400, 'No remote device connected');
    }
    return client.deleteRemoteScreenshot(assetId);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.detached) {
      // Wipe the token/server synchronously enough for the OS teardown path.
      unawaited(stopHosting());
      _client?.close();
      _client = null;
      _notify();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    if (_observerAttached) {
      try {
        WidgetsBinding.instance.removeObserver(this);
      } catch (_) {}
    }
    _client?.close();
    _client = null;
    final server = _server;
    _server = null;
    _hostSession = null;
    unawaited(server?.close(force: true) ?? Future<void>.value());
    super.dispose();
  }
}
