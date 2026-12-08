// Transfer notification formatting and cancellation primitives.

import 'package:flutter_test/flutter_test.dart';
import 'package:snap_index/services/notifications/transfer_foreground_service.dart';
import 'package:snap_index/services/sync/local_sync_client.dart';

void main() {
  group('TransferForegroundService.formatBytes', () {
    test('matches the roadmap example', () {
      expect(
        TransferForegroundService.formatBytes(450 * 1024 * 1024),
        '450 MB',
      );
      expect(
        TransferForegroundService.formatBytes((1.8 * 1024 * 1024 * 1024).round()),
        '1.8 GB',
      );
    });

    test('handles small and empty payloads', () {
      expect(TransferForegroundService.formatBytes(0), '0 B');
      expect(TransferForegroundService.formatBytes(512), '512 B');
      expect(TransferForegroundService.formatBytes(1536), '1.5 KB');
    });
  });

  test('TransferCancellationToken flips once and stays cancelled', () {
    final token = TransferCancellationToken();
    expect(token.isCancelled, isFalse);
    token.cancel();
    expect(token.isCancelled, isTrue);
  });
}
