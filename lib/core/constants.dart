// App-wide constants, regex patterns, and UI constants.

class AppConstants {
  // Database
  static const String dbName = 'snap_index.db';
  static const int dbVersion = 4;

  // Photos & Videos metadata filters.
  static const int mediaHighResMinWidth = 3840;
  static const int mediaHighResMinHeight = 2160;
  static const int mediaLargeFileBytes = 50 * 1024 * 1024;

  // Regex patterns
  static final RegExp urlRegex = RegExp(
    r'(https?://[^\s]+|www\.[^\s]+)',
    caseSensitive: false,
  );

  // Deterministic smart-folder rules. Priority is OTPs > Receipts > Code.
  static final RegExp otpRegex = RegExp(
    r'\b(otp|one[- ]time password|verification code|security code)\b',
    caseSensitive: false,
  );

  static final RegExp receiptRegex = RegExp(
    r'\b(total|invoice|receipt|upi|paid to|gst|order id|transaction id)\b',
    caseSensitive: false,
  );

  // `₹` or amounts such as `Rs. 499` / `Rs 499`.
  static final RegExp receiptAmountRegex = RegExp(
    r'(₹|\brs\.?\s*\d)',
    caseSensitive: false,
  );

  static final RegExp codeLinkRegex = RegExp(
    r'(https?://|\bexception\b|stack trace|syntaxerror|localhost:\d+|'
    r'github\.com|\berror\b|\b0x[0-9a-f]+\b)',
    caseSensitive: false,
  );

  // UI Constants
  static const int gridCrossAxisCount = 3;
  static const double gridThumbnailSize = 300.0;
  static const int searchDebounceMs = 150;
  static const int indexingBatchSize = 10;

  // Filter chips
  static const String filterAll = 'All';
  static const String filterHasLinks = 'Has Links';
  static const String filterRecent = 'Recent (7d)';
  static const List<String> filterOptions = [
    filterAll,
    filterHasLinks,
    filterRecent
  ];
}
