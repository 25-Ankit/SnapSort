// App-wide constants, regex patterns, and UI constants.

class AppConstants {
  // Database
  static const String dbName = 'snap_index.db';
  static const int dbVersion = 3;

  // Regex patterns
  static final RegExp urlRegex = RegExp(
    r'(https?://[^\s]+|www\.[^\s]+)',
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
  static const List<String> filterOptions = [filterAll, filterHasLinks, filterRecent];
}