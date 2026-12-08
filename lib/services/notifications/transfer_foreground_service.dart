// Dart bridge to the Android `dataSync` foreground service used by LAN/hotspot
// transfers. The native service owns the silent progress notification and
// forwards its Cancel action back through an EventChannel.

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

typedef TransferCancelCallback = void Function();

class TransferForegroundService {
  TransferForegroundService._();

  static final TransferForegroundService instance =
      TransferForegroundService._();

  static const MethodChannel _methodChannel =
      MethodChannel('com.snapindex.snap_index/transfer_foreground');
  static const EventChannel _cancelChannel =
      EventChannel('com.snapindex.snap_index/transfer_cancel');

  static const Duration minUpdateInterval = Duration(milliseconds: 400);

  final Map<String, TransferCancelCallback> _cancellations =
      <String, TransferCancelCallback>{};
  StreamSubscription<dynamic>? _cancelSubscription;
  bool _available = Platform.isAndroid;
  bool _initialized = false;
  DateTime _lastUpdateAt = DateTime.fromMillisecondsSinceEpoch(0);
  int _lastProgress = -1;

  bool get isAvailable => _available;

  Future<void> init() async {
    if (!_available || _initialized) return;
    _initialized = true;
    try {
      _cancelSubscription = _cancelChannel.receiveBroadcastStream().listen(
        (event) {
          final id = event?.toString();
          if (id == null || id.isEmpty) return;
          final callback = _cancellations.remove(id);
          callback?.call();
        },
        onError: (Object error) {
          debugPrint('Transfer cancel channel error: $error');
        },
      );
    } catch (error) {
      _available = false;
      debugPrint('Transfer foreground service unavailable: $error');
    }
  }

  void registerCancel(String id, TransferCancelCallback callback) {
    _cancellations[id] = callback;
  }

  void unregisterCancel(String id) {
    _cancellations.remove(id);
  }

  Future<void> start({
    required String id,
    required String title,
    required String text,
    int? progress,
    int? maxProgress,
    bool indeterminate = true,
    bool cancellable = true,
  }) async {
    await init();
    if (!_available) return;
    _lastUpdateAt = DateTime.now();
    _lastProgress = progress ?? -1;
    await _invoke('start', {
      'id': id,
      'title': title,
      'text': text,
      'progress': progress ?? 0,
      'maxProgress': maxProgress ?? 0,
      'indeterminate': indeterminate,
      'cancellable': cancellable,
    });
  }

  Future<void> update({
    required String id,
    required int progress,
    required int maxProgress,
    String? text,
  }) async {
    if (!_available) return;
    final now = DateTime.now();
    final completed = maxProgress > 0 && progress >= maxProgress;
    final timeElapsed = now.difference(_lastUpdateAt) >= minUpdateInterval;
    final progressedEnough =
        _lastProgress < 0 || (progress - _lastProgress) >= 1024 * 1024;
    if (!timeElapsed && !progressedEnough && !completed) return;

    _lastUpdateAt = now;
    _lastProgress = progress;
    await _invoke('update', {
      'id': id,
      'text': text ?? '',
      'progress': progress,
      'maxProgress': maxProgress,
      'indeterminate': maxProgress <= 0,
      'cancellable': true,
    });
  }

  Future<void> stop({String? id}) async {
    if (id != null) _cancellations.remove(id);
    if (!_available) return;
    try {
      await _methodChannel.invokeMethod<void>('stop', {'id': id});
    } catch (error) {
      debugPrint('Could not stop transfer foreground service: $error');
    }
  }

  Future<void> _invoke(String method, Map<String, Object?> arguments) async {
    try {
      await _methodChannel.invokeMethod<void>(method, arguments);
    } on MissingPluginException {
      // Tests/desktop: no native implementation registered.
      _available = false;
    } catch (error) {
      debugPrint('Transfer foreground $method failed: $error');
    }
  }

  Future<void> dispose() async {
    await _cancelSubscription?.cancel();
    _cancelSubscription = null;
    _cancellations.clear();
    _initialized = false;
  }

  /// Formats bytes for the notification body, e.g. `450 MB / 1.8 GB`.
  static String formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    const units = <String>['B', 'KB', 'MB', 'GB', 'TB'];
    var value = bytes.toDouble();
    var unit = 0;
    while (value >= 1024 && unit < units.length - 1) {
      value /= 1024;
      unit++;
    }
    final decimals = value >= 100 || unit == 0 ? 0 : 1;
    return '${value.toStringAsFixed(decimals)} ${units[unit]}';
  }
}
