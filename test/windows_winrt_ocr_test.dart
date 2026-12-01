// Mock-channel tests for the Windows WinRT OCR wrapper. The native C++ side is
// not exercised on the test host; this verifies the Dart contract (method name,
// argument shape, result handling, platform guard, and failure fallbacks).

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snap_index/services/ocr/windows_winrt_ocr.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel(WindowsWinrtOcr.channelName);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('sends the image path and returns recognized text', () async {
    final engine = WindowsWinrtOcr(channel: channel, supported: true);
    MethodCall? received;

    messenger.setMockMethodCallHandler(channel, (call) async {
      received = call;
      return 'Hello from WinRT';
    });

    const path = r'C:\Users\me\Pictures\Screenshots\shot.png';
    final text = await engine.extractTextFromPath(path);

    expect(text, 'Hello from WinRT');
    expect(received, isNotNull);
    expect(received!.method, WindowsWinrtOcr.recognizeTextMethod);
    expect(received!.arguments, isA<Map<Object?, Object?>>());
    expect((received!.arguments as Map)['path'], path);
  });

  test('returns empty text when native OCR reports an error', () async {
    final engine = WindowsWinrtOcr(channel: channel, supported: true);

    messenger.setMockMethodCallHandler(channel, (call) async {
      throw PlatformException(
        code: 'winrt_ocr_error',
        message: 'No OCR language pack is installed.',
      );
    });

    expect(await engine.extractTextFromPath('shot.png'), '');
  });

  test('returns empty text when the native plugin is missing', () async {
    final engine = WindowsWinrtOcr(channel: channel, supported: true);

    messenger.setMockMethodCallHandler(channel, (call) async {
      throw MissingPluginException('no implementation');
    });

    expect(await engine.extractTextFromPath('shot.png'), '');
  });

  test('does not touch the channel on unsupported platforms', () async {
    final engine = WindowsWinrtOcr(channel: channel, supported: false);
    var called = false;

    messenger.setMockMethodCallHandler(channel, (call) async {
      called = true;
      return 'should not happen';
    });

    expect(engine.isSupported, isFalse);
    expect(await engine.extractTextFromPath('shot.png'), '');
    expect(called, isFalse);
  });

  test('empty paths short-circuit before invoking the channel', () async {
    final engine = WindowsWinrtOcr(channel: channel, supported: true);
    var called = false;

    messenger.setMockMethodCallHandler(channel, (call) async {
      called = true;
      return 'should not happen';
    });

    expect(await engine.extractTextFromPath(''), '');
    expect(called, isFalse);
  });
}
