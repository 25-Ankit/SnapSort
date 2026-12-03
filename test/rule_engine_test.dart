// Unit tests for the deterministic RuleEngine (no AI, no I/O).

import 'package:flutter_test/flutter_test.dart';
import 'package:snap_index/services/categorization/rule_engine.dart';

void main() {
  group('sourceAppFromPath', () {
    test('extracts and normalizes known Android app suffixes', () {
      const cases = <String, String>{
        'Screenshot_20261130-154500_WhatsApp.png': 'WhatsApp',
        'Screenshot_20261130-154500_com.whatsapp.png': 'WhatsApp',
        'Screenshot_20261130-154500_Chrome.png': 'Chrome',
        'Screenshot_20261130-154500_Instagram.png': 'Instagram',
        'Screenshot_20261130-154500_YouTube.png': 'YouTube',
        'Screenshot_20261130-154500_Telegram.png': 'Telegram',
      };
      for (final entry in cases.entries) {
        expect(
          RuleEngine.sourceAppFromPath('/sdcard/Screenshots/${entry.key}'),
          entry.value,
          reason: entry.key,
        );
      }
    });

    test('maps payment apps to Payments', () {
      for (final name in ['GPay', 'PhonePe', 'Paytm', 'UPI']) {
        expect(
          RuleEngine.sourceAppFromPath(
            '/sdcard/Screenshots/Screenshot_20261130-154500_$name.png',
          ),
          'Payments',
          reason: name,
        );
      }
    });

    test('handles Windows-style paths and spaces', () {
      expect(
        RuleEngine.sourceAppFromPath(
          r'C:\Users\me\Pictures\Screenshots\Screenshot 2026-01-01 120000 Chrome.png',
        ),
        'Chrome',
      );
    });

    test('ignores numeric suffixes and timestamps', () {
      expect(
        RuleEngine.sourceAppFromPath(
          '/sdcard/Screenshots/Screenshot_20261130-154500.png',
        ),
        'Other',
      );
      expect(
        RuleEngine.sourceAppFromPath('/sdcard/Screenshots/Screenshot.png'),
        'Other',
      );
      expect(RuleEngine.sourceAppFromPath(''), 'Other');
    });

    test('resolves a trailing numeric token to the previous app token', () {
      expect(
        RuleEngine.sourceAppFromPath(
          '/sdcard/Screenshots/Screenshot_20261130-154500_WhatsApp_1.png',
        ),
        'WhatsApp',
      );
    });

    test('title-cases unknown alphabetic apps', () {
      expect(
        RuleEngine.sourceAppFromPath(
          '/sdcard/Screenshots/Screenshot_20261130-154500_MyNotes.png',
        ),
        'Mynotes',
      );
    });

    test('rejects hex hashes, UUIDs, and random alphanumeric IDs', () {
      const opaqueSuffixes = [
        'a1b2c3d4e5f6a7b8',
        'deadbeef1234',
        '550e8400-e29b-41d4-a716-446655440000',
        'ab12cd34ef56g78h90',
        'a1234567890bcdefg',
      ];
      for (final suffix in opaqueSuffixes) {
        expect(
          RuleEngine.sourceAppFromPath(
            '/sdcard/Screenshots/Screenshot_20261130-154500_$suffix.png',
          ),
          'Other',
          reason: suffix,
        );
      }

      // Package-style names should reject an opaque final segment too.
      expect(
        RuleEngine.sourceAppFromPath(
          '/sdcard/Screenshots/Screenshot_20261130-154500_com.example.'
          'a1b2c3d4e5f6a7b8.png',
        ),
        'Other',
      );
    });
  });

  group('deviceTypeFromDimensions', () {
    test('classifies portrait as Mobile', () {
      expect(RuleEngine.deviceTypeFromDimensions(1080, 2400), 'Mobile');
    });

    test('classifies landscape as Desktop', () {
      expect(RuleEngine.deviceTypeFromDimensions(1920, 1080), 'Desktop');
    });

    test('classifies equal dimensions as Square', () {
      expect(RuleEngine.deviceTypeFromDimensions(500, 500), 'Square');
    });

    test('returns Unknown when dimensions are missing', () {
      expect(RuleEngine.deviceTypeFromDimensions(0, 0), 'Unknown');
      expect(RuleEngine.deviceTypeFromDimensions(0, 100), 'Unknown');
      expect(RuleEngine.deviceTypeFromDimensions(100, 0), 'Unknown');
      expect(RuleEngine.deviceTypeFromDimensions(-1, 10), 'Unknown');
    });
  });

  group('smartCategoryFromText', () {
    test('detects OTP and verification-code messages', () {
      const cases = [
        'Your OTP is 482913',
        'Your verification code is 4455',
        'One-time password: 123456',
        'Security code 9988',
      ];
      for (final text in cases) {
        expect(
          RuleEngine.smartCategoryFromText(text),
          'OTPs & Codes',
          reason: text,
        );
      }
    });

    test('detects receipt keywords and currency amounts', () {
      const cases = [
        'Invoice total ₹499',
        'Payment of Rs. 250 paid to merchant',
        'UPI transaction successful',
        'Order ID 12345',
        'GST invoice #42',
      ];
      for (final text in cases) {
        expect(
          RuleEngine.smartCategoryFromText(text),
          'Receipts',
          reason: text,
        );
      }
    });

    test('OTP wins when receipt and code keywords are also present', () {
      expect(
        RuleEngine.smartCategoryFromText(
          'Your OTP is 123456. Total ₹499. https://example.com',
        ),
        'OTPs & Codes',
      );
    });

    test('Receipts wins over Code & Links', () {
      expect(
        RuleEngine.smartCategoryFromText(
          'Invoice total ₹499. https://example.com/receipt',
        ),
        'Receipts',
      );
    });

    test('detects code and link screenshots', () {
      const cases = [
        'https://github.com/example/repo',
        'Exception: stack trace follows',
        'SyntaxError: unexpected token',
        'Server at localhost:8080',
        'error 0x80070005',
      ];
      for (final text in cases) {
        expect(
          RuleEngine.smartCategoryFromText(text),
          'Code & Links',
          reason: text,
        );
      }
    });

    test('falls back to General', () {
      expect(RuleEngine.smartCategoryFromText(''), 'General');
      expect(RuleEngine.smartCategoryFromText('A quiet beach at sunset'),
          'General');
    });

    test('does not treat prose containing "years 2" as a rupee amount', () {
      expect(
        RuleEngine.smartCategoryFromText('It took two years 2 months'),
        'General',
      );
    });
  });
}
