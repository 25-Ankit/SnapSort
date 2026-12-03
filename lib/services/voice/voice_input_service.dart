// Speech-to-text abstraction.
//
// `SpeechToTextVoiceInputService` is the only class that touches the native
// speech plugin. Widgets depend on [VoiceInputService] so tests (and desktop
// builds) can inject a deterministic mock without a microphone or channel.

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:speech_to_text/speech_recognition_error.dart';
import 'package:speech_to_text/speech_recognition_result.dart';
import 'package:speech_to_text/speech_to_text.dart';

import 'package:snap_index/services/voice/voice_models.dart';

export 'package:snap_index/services/voice/voice_models.dart';

/// Result of asking the service to begin listening.
enum VoiceStartStatus {
  started,
  permissionDenied,
  unavailable,
  error,
}

class VoiceStartResult {
  const VoiceStartResult(this.status, {this.message});

  const VoiceStartResult.started()
      : status = VoiceStartStatus.started,
        message = null;

  const VoiceStartResult.permissionDenied()
      : status = VoiceStartStatus.permissionDenied,
        message = 'Microphone permission is required for voice input.';

  const VoiceStartResult.unavailable([String? message])
      : status = VoiceStartStatus.unavailable,
        message = message ?? 'Speech recognition is not available on this device.';

  const VoiceStartResult.error([String? message])
      : status = VoiceStartStatus.error,
        message = message ?? 'Speech recognition could not be started.';

  final VoiceStartStatus status;
  final String? message;

  bool get started => status == VoiceStartStatus.started;
}

enum VoiceInputMode { search, dictation }

/// Injectable contract used by the search bar and note editor.
abstract class VoiceInputService {
  /// True only where a microphone is useful. The concrete implementation
  /// returns true on Android; test doubles can opt in explicitly.
  bool get isSupported;

  bool get isListening;

  Future<bool> initialize();

  Future<List<VoiceLocale>> availableLocales();

  Future<VoiceStartResult> startListening({
    String? localeId,
    VoiceInputMode mode = VoiceInputMode.search,
    required void Function(String text, bool isFinal) onResult,
    void Function(String message)? onError,
    void Function()? onDone,
  });

  Future<void> stopListening();

  Future<void> cancel();

  Future<void> dispose();

  /// Global default used when a widget is not given an explicit service.
  /// Tests can replace it with a mock and restore it with [resetInstance].
  static VoiceInputService get instance => _override ?? _defaultInstance;

  static set instance(VoiceInputService service) {
    _override = service;
  }

  static void resetInstance() {
    _override = null;
  }

  static final VoiceInputService _defaultInstance =
      SpeechToTextVoiceInputService();
  static VoiceInputService? _override;
}

/// Production implementation backed by the `speech_to_text` plugin.
class SpeechToTextVoiceInputService implements VoiceInputService {
  SpeechToTextVoiceInputService({SpeechToText? speech})
      : _speech = speech ?? SpeechToText();

  final SpeechToText _speech;

  bool _initialized = false;
  bool _listening = false;

  void Function(String text, bool isFinal)? _resultHandler;
  void Function(String message)? _errorHandler;
  void Function()? _doneHandler;

  @override
  bool get isSupported => !kIsWeb && Platform.isAndroid;

  @override
  bool get isListening => _listening || (_initialized && _speech.isListening);

  @override
  Future<bool> initialize() async {
    if (!isSupported) return false;
    if (_initialized) return true;
    try {
      _initialized = await _speech.initialize(
        onError: _onSpeechError,
        onStatus: _onSpeechStatus,
      );
    } catch (_) {
      _initialized = false;
    }
    return _initialized;
  }

  @override
  Future<List<VoiceLocale>> availableLocales() async {
    if (!isSupported) return const [];
    if (!_initialized && !await initialize()) return const [];
    try {
      final locales = await _speech.locales();
      return locales
          .map((locale) => VoiceLocale(locale.localeId, locale.name))
          .toList(growable: false);
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<VoiceStartResult> startListening({
    String? localeId,
    VoiceInputMode mode = VoiceInputMode.search,
    required void Function(String text, bool isFinal) onResult,
    void Function(String message)? onError,
    void Function()? onDone,
  }) async {
    if (!isSupported) return const VoiceStartResult.unavailable();

    _resultHandler = onResult;
    _errorHandler = onError;
    _doneHandler = onDone;

    if (!await initialize()) {
      return const VoiceStartResult.unavailable(
        'Speech recognition is unavailable. Install a speech service or check device settings.',
      );
    }

    try {
      final permission = await _speech.hasPermission;
      if (!permission) return const VoiceStartResult.permissionDenied();
    } catch (_) {
      // Fall through: initialize() already requested permission on Android.
    }

    try {
      await _speech.listen(
        onResult: _onSpeechResult,
        listenOptions: SpeechListenOptions(
          partialResults: true,
          cancelOnError: true,
          listenMode: mode == VoiceInputMode.dictation
              ? ListenMode.dictation
              : ListenMode.search,
          localeId: localeId,
          pauseFor: const Duration(seconds: 3),
          listenFor: const Duration(minutes: 5),
        ),
      );
      _listening = true;
      return const VoiceStartResult.started();
    } catch (error) {
      _listening = false;
      final message = _friendlyMessage(error.toString());
      _errorHandler?.call(message);
      return VoiceStartResult.error(message);
    }
  }

  @override
  Future<void> stopListening() async {
    _listening = false;
    try {
      if (_initialized) await _speech.stop();
    } catch (_) {
      // Ignore: stopping an already-finished recognizer is harmless.
    }
  }

  @override
  Future<void> cancel() async {
    _listening = false;
    try {
      if (_initialized) await _speech.cancel();
    } catch (_) {
      // Ignore.
    }
  }

  @override
  Future<void> dispose() async {
    await cancel();
    _resultHandler = null;
    _errorHandler = null;
    _doneHandler = null;
  }

  void _onSpeechResult(SpeechRecognitionResult result) {
    final text = result.recognizedWords.trim();
    if (text.isNotEmpty) {
      _resultHandler?.call(text, result.finalResult);
    }
    if (result.finalResult) {
      _listening = false;
      _doneHandler?.call();
    }
  }

  void _onSpeechStatus(String status) {
    if (status == SpeechToText.listeningStatus) {
      _listening = true;
      return;
    }
    if (status == SpeechToText.notListeningStatus ||
        status == SpeechToText.doneStatus) {
      _listening = false;
      _doneHandler?.call();
    }
  }

  void _onSpeechError(SpeechRecognitionError error) {
    _listening = false;
    _errorHandler?.call(_friendlyMessage(error.errorMsg));
  }

  static String _friendlyMessage(String raw) {
    final lower = raw.toLowerCase();
    if (lower.contains('permission')) {
      return 'Microphone permission is required for voice input.';
    }
    if (lower.contains('no_match') || lower.contains('speech_timeout')) {
      return 'No speech detected. Tap the mic and try again.';
    }
    if (lower.contains('busy')) {
      return 'Speech recognition is busy. Try again in a moment.';
    }
    if (lower.contains('language') || lower.contains('locale')) {
      return 'That speech language is not installed on this device.';
    }
    return 'Speech recognition failed. Please try again.';
  }
}
