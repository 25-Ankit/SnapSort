// Pure-Dart deterministic classification for screenshots.
//
// No AI, no network, no I/O: given a file name, dimensions, and OCR text this
// class derives the v3 metadata columns (source app, device type, smart
// category) the same way on every platform.

import 'package:snap_index/core/constants.dart';

class RuleEngine {
  const RuleEngine._();

  static const String sourceOther = 'Other';

  static const String deviceUnknown = 'Unknown';
  static const String deviceMobile = 'Mobile';
  static const String deviceDesktop = 'Desktop';
  static const String deviceSquare = 'Square';

  static const String categoryOtps = 'OTPs & Codes';
  static const String categoryReceipts = 'Receipts';
  static const String categoryCodeLinks = 'Code & Links';
  static const String categoryGeneral = 'General';

  /// Known app/package labels normalized to their display names.
  ///
  /// Keys are lower-case alphanumeric-only forms of the filename suffix.
  static const Map<String, String> _appAliases = {
    'whatsapp': 'WhatsApp',
    'comwhatsapp': 'WhatsApp',
    'chrome': 'Chrome',
    'googlechrome': 'Chrome',
    'comandroidchrome': 'Chrome',
    'instagram': 'Instagram',
    'cominstagramandroid': 'Instagram',
    'youtube': 'YouTube',
    'comgoogleandroidyoutube': 'YouTube',
    'gpay': 'Payments',
    'googlepay': 'Payments',
    'phonepe': 'Payments',
    'paytm': 'Payments',
    'upi': 'Payments',
    'telegram': 'Telegram',
    'orgtelegrammessenger': 'Telegram',
    'facebook': 'Facebook',
    'comfacebookkatana': 'Facebook',
    'twitter': 'Twitter',
    'comtwitterandroid': 'Twitter',
    'snapchat': 'Snapchat',
    'comsnapchatandroid': 'Snapchat',
    'linkedin': 'LinkedIn',
    'comlinkedinandroid': 'LinkedIn',
    'gmail': 'Gmail',
    'comgoogleandroidgm': 'Gmail',
    'maps': 'Maps',
    'comgoogleandroidappsmap': 'Maps',
    'settings': 'Settings',
    'comandroidsettings': 'Settings',
  };

  /// Extract a normalized source app from a screenshot path.
  ///
  /// Android names screenshots `Screenshot_YYYYMMDD-HHMMSS_<AppName>.ext`.
  /// The suffix is matched against known app/package aliases; unknown alphabetic
  /// suffixes are title-cased and everything else falls back to `Other`.
  static String sourceAppFromPath(String path) {
    final fileName = _basename(path);
    if (fileName.isEmpty) return sourceOther;

    final dot = fileName.lastIndexOf('.');
    final base = dot > 0 ? fileName.substring(0, dot) : fileName;
    final segments = base
        .split(RegExp(r'[_\s]+'))
        .where((segment) => segment.trim().isNotEmpty)
        .toList();

    // A lone token (e.g. `Screenshot`) carries no app information.
    if (segments.length < 2) return sourceOther;

    // Walk backwards so names like `..._WhatsApp_1` still resolve. Skip the
    // leading `Screenshot` token, which is not an app name.
    for (var i = segments.length - 1; i >= 1; i--) {
      final resolved = _resolveAppToken(segments[i].trim());
      if (resolved != null) return resolved;
    }
    return sourceOther;
  }

  /// Classify orientation from image dimensions.
  static String deviceTypeFromDimensions(int width, int height) {
    if (width <= 0 || height <= 0) return deviceUnknown;
    if (height > width) return deviceMobile;
    if (width > height) return deviceDesktop;
    return deviceSquare;
  }

  /// Deterministic category from OCR text.
  ///
  /// Priority: OTPs & Codes > Receipts > Code & Links > General.
  static String smartCategoryFromText(String text) {
    if (text.trim().isEmpty) return categoryGeneral;
    if (AppConstants.otpRegex.hasMatch(text)) return categoryOtps;
    if (AppConstants.receiptRegex.hasMatch(text) ||
        AppConstants.receiptAmountRegex.hasMatch(text)) {
      return categoryReceipts;
    }
    if (AppConstants.codeLinkRegex.hasMatch(text)) return categoryCodeLinks;
    return categoryGeneral;
  }

  static String _basename(String path) {
    final trimmed = path.trim();
    if (trimmed.isEmpty) return '';
    return trimmed.split(RegExp(r'[\\/]')).last.trim();
  }

  static String? _resolveAppToken(String raw) {
    if (raw.isEmpty) return null;
    final key = _normalize(raw);
    if (key.isEmpty) return null;

    final alias = _appAliases[key];
    if (alias != null) return alias;

    // Package identifiers such as `com.whatsapp` or `com.example.app`.
    if (raw.contains('.')) {
      final last = raw.split('.').last;
      final lastKey = _normalize(last);
      final lastAlias = _appAliases[lastKey];
      if (lastAlias != null) return lastAlias;
      if (_isAlphabeticToken(last)) return _titleCase(last);
      return null;
    }

    // Only alphabetic tokens are treated as app labels; timestamps and numeric
    // suffixes are ignored.
    if (_isAlphabeticToken(raw)) return _titleCase(raw);
    return null;
  }

  static String _normalize(String value) =>
      value.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');

  static bool _isAlphabeticToken(String value) =>
      RegExp(r'^[A-Za-z][A-Za-z0-9]*$').hasMatch(value) &&
      RegExp(r'[A-Za-z]').hasMatch(value);

  static String _titleCase(String value) {
    final cleaned = value.replaceAll(RegExp(r'[^A-Za-z0-9]'), '');
    if (cleaned.isEmpty) return sourceOther;
    final lower = cleaned.toLowerCase();
    return lower[0].toUpperCase() + lower.substring(1);
  }
}
