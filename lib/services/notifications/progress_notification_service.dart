// Silent, rate-limited progress notifications for OCR/metadata indexing.
//
// Transfers use the native Android dataSync foreground service instead, so
// this service stays focused on the Dart-side indexing pipeline. Every call is
// a no-op on desktop and in unit/widget tests (no platform channel access).

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

class ProgressNotificationService {
  ProgressNotificationService._();

  static final ProgressNotificationService instance =
      ProgressNotificationService._();

  static const int indexingNotificationId = 1001;

  static const String channelId = 'snapsort_progress';
  static const String channelName = 'SnapSort progress';
  static const String channelDescription =
      'Silent progress for indexing and LAN transfers';

  /// Android rate-limits notification updates; ~400 ms is comfortably below
  /// the threshold while still feeling live.
  static const Duration minUpdateInterval = Duration(milliseconds: 400);

  /// Also refresh when at least this many items were processed, even if the
  /// time window has not elapsed yet.
  static const int minItemDelta = 5;

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();

  bool _initialized = false;
  bool _supported = false;
  bool _permissionRequested = false;
  DateTime _lastShownAt = DateTime.fromMillisecondsSinceEpoch(0);
  int _lastProcessed = -1;

  bool get isSupported => _supported;

  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;
    if (!Platform.isAndroid) return;

    const androidSettings = AndroidInitializationSettings('ic_stat_snapsort');
    const settings = InitializationSettings(android: androidSettings);
    try {
      await _plugin.initialize(settings);
      final android = _plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      await android?.createNotificationChannel(
        const AndroidNotificationChannel(
          channelId,
          channelName,
          description: channelDescription,
          importance: Importance.low,
          playSound: false,
          enableVibration: false,
          showBadge: false,
        ),
      );
      _supported = true;
    } catch (error) {
      _supported = false;
      debugPrint('Progress notifications unavailable: $error');
    }
  }

  /// Publishes `processed / total` while indexing. Passing `isIndexing: false`
  /// clears the notification, including after successful completion.
  Future<void> updateIndexing({
    required int processed,
    required int total,
    required bool isIndexing,
    String title = 'Indexing screenshots',
  }) async {
    await init();
    if (!_supported) return;

    if (!isIndexing) {
      await cancelIndexing();
      return;
    }
    if (total <= 0) return;

    final clamped = processed.clamp(0, total);
    final now = DateTime.now();
    final completedEnoughProgress =
        _lastProcessed < 0 || (clamped - _lastProcessed) >= minItemDelta;
    final timeElapsed = now.difference(_lastShownAt) >= minUpdateInterval;
    if (!timeElapsed && !completedEnoughProgress) return;

    _lastShownAt = now;
    _lastProcessed = clamped;
    await _requestPermissionOnce();

    final androidDetails = AndroidNotificationDetails(
      channelId,
      channelName,
      channelDescription: channelDescription,
      importance: Importance.low,
      priority: Priority.low,
      onlyAlertOnce: true,
      showProgress: true,
      maxProgress: total,
      progress: clamped,
      ongoing: true,
      autoCancel: false,
      playSound: false,
      enableVibration: false,
      category: AndroidNotificationCategory.progress,
    );

    try {
      await _plugin.show(
        indexingNotificationId,
        title,
        '$clamped/$total processed',
        NotificationDetails(android: androidDetails),
        payload: 'indexing',
      );
    } catch (error) {
      debugPrint('Could not show indexing progress: $error');
    }
  }

  Future<void> cancelIndexing() async {
    if (!_supported) return;
    _lastProcessed = -1;
    try {
      await _plugin.cancel(indexingNotificationId);
    } catch (error) {
      debugPrint('Could not cancel indexing progress: $error');
    }
  }

  /// Requests the Android `POST_NOTIFICATIONS` runtime permission (API 33+).
  /// On pre-13 Android this is a no-op (permission is implicit). Safe to call
  /// from any platform; non-Android returns immediately.
  static Future<void> requestNotificationPermission() async {
    if (!Platform.isAndroid) return;
    final plugin = FlutterLocalNotificationsPlugin();
    await plugin.initialize(const InitializationSettings());
    final android =
        plugin.resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>();
    await android?.requestNotificationsPermission();
  }

  Future<void> _requestPermissionOnce() async {
    if (_permissionRequested) return;
    _permissionRequested = true;
    try {
      final android = _plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      await android?.requestNotificationsPermission();
    } catch (_) {
      // Older Android versions have no runtime notification permission.
    }
  }
}
