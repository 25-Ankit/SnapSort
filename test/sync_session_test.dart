// Pairing payload and remote DTO serialization/validation tests.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:snap_index/data/models/screenshot_item.dart';
import 'package:snap_index/data/models/sync_session.dart';

void main() {
  const token =
      '9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08';

  test('SyncSession round-trips JSON and validates', () {
    const session = SyncSession(
      device: 'Windows-PC',
      platform: 'windows',
      ip: '192.168.43.105',
      port: 54821,
      token: token,
    );

    expect(session.isValid, isTrue);
    expect(session.baseUrl, 'http://192.168.43.105:54821');

    final json = session.toJson();
    expect(json['v'], 1);
    expect(json['app'], 'snapsort');

    final restored = SyncSession.fromJson(
      jsonDecode(jsonEncode(json)) as Map<String, dynamic>,
    );
    expect(restored, session);
    expect(SyncSession.tryParse(session.toJsonString()), session);
  });

  test('SyncSession rejects malformed or incomplete payloads', () {
    expect(SyncSession.tryParse('not json'), isNull);
    expect(SyncSession.tryParse(''), isNull);
    expect(
      SyncSession.tryParse(jsonEncode({
        'v': 2,
        'app': 'snapsort',
        'device': 'PC',
        'platform': 'windows',
        'ip': '192.168.1.2',
        'port': 1234,
        'token': token,
      })),
      isNull,
    );
    expect(
      SyncSession.tryParse(jsonEncode({
        'v': 1,
        'app': 'other',
        'device': 'PC',
        'platform': 'windows',
        'ip': '192.168.1.2',
        'port': 1234,
        'token': token,
      })),
      isNull,
    );
    expect(
      SyncSession.tryParse(jsonEncode({
        'v': 1,
        'app': 'snapsort',
        'device': 'PC',
        'platform': 'windows',
        'ip': '192.168.1.2',
        'port': 0,
        'token': token,
      })),
      isNull,
    );
    expect(
      SyncSession.tryParse(jsonEncode({
        'v': 1,
        'app': 'snapsort',
        'device': 'PC',
        'platform': 'windows',
        'ip': '192.168.1.2',
        'port': 1234,
        'token': 'short',
      })),
      isNull,
    );
  });

  test('RemoteScreenshotDto round-trips every indexed field', () {
    final now = DateTime.now().millisecondsSinceEpoch;
    final item = ScreenshotItem(
      assetId: 'asset-1',
      filePath: '/tmp/a.png',
      createdAt: now,
      width: 1080,
      height: 1920,
      sourceApp: 'WhatsApp',
      deviceType: 'Mobile',
      smartCategory: 'Receipts',
      extractedText: 'Total ₹500',
      detectedUrls: const ['https://example.com'],
      hasLinks: true,
      tags: const ['tax', 'work'],
      note: 'dinner bill',
      indexedAt: now,
    );

    final dto = RemoteScreenshotDto.fromScreenshotItem(item);
    final restored = RemoteScreenshotDto.fromJson(
      jsonDecode(jsonEncode(dto.toJson())) as Map<String, dynamic>,
    );

    expect(restored.assetId, item.assetId);
    expect(restored.createdAt, item.createdAt);
    expect(restored.width, item.width);
    expect(restored.height, item.height);
    expect(restored.sourceApp, item.sourceApp);
    expect(restored.deviceType, item.deviceType);
    expect(restored.smartCategory, item.smartCategory);
    expect(restored.extractedText, item.extractedText);
    expect(restored.detectedUrls, item.detectedUrls);
    expect(restored.hasLinks, isTrue);
    expect(restored.tags, item.tags);
    expect(restored.note, item.note);
    expect(restored.indexedAt, item.indexedAt);
  });
}
