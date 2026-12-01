// URL extraction from OCR text (platform independent).

import 'package:snap_index/core/constants.dart';

class UrlExtractor {
  const UrlExtractor._();

  /// Extract and normalize HTTP(S) URLs found in OCR text.
  static List<String> extract(String text) {
    if (text.isEmpty) return const [];
    final matches = AppConstants.urlRegex.allMatches(text);
    final urls = <String>[];
    for (final match in matches) {
      String url = match.group(0)!.trim();
      // Normalize bare www. links so they are clickable.
      if (url.startsWith('www.')) {
        url = 'https://$url';
      }
      // Trim punctuation that typically follows a link in prose.
      url = url.replaceAll(RegExp(r'[.,;:!?\)\]]+$'), '');
      if (url.isNotEmpty) {
        urls.add(url);
      }
    }
    return urls;
  }
}
