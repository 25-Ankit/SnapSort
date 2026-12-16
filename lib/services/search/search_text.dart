// Pure-Dart text helpers shared by FTS4 fallback ranking, typo suggestions,
// and the highlighted snippet renderer.

/// A piece of a search snippet that should (or should not) be highlighted.
class SnippetSegment {
  const SnippetSegment(this.text, {this.highlighted = false});

  final String text;
  final bool highlighted;

  @override
  String toString() =>
      'SnippetSegment(${highlighted ? 'H' : '-'}: $text)';
}

class SearchText {
  const SearchText._();

  /// Control markers used by both SQLite's `snippet()` and the Dart fallback.
  /// They cannot appear in OCR text, so parsing never confuses content with
  /// highlight boundaries.
  static const String highlightStart = '\u0001';
  static const String highlightEnd = '\u0002';

  static final RegExp _tokenRegex = RegExp(r'[A-Za-z0-9_]+', unicode: true);

  /// Lowercase word tokens used for ranking and Levenshtein suggestions.
  static List<String> tokenize(String input) {
    if (input.isEmpty) return const [];
    return _tokenRegex
        .allMatches(input)
        .map((match) => match.group(0)!.toLowerCase())
        .where((token) => token.isNotEmpty)
        .toList();
  }

  /// Distinct tokens that are useful as typo-suggestion candidates.
  static Iterable<String> candidateTokens(Iterable<String> tokens) {
    return tokens.where(
      (token) =>
          token.length >= 3 &&
          token.length <= 40 &&
          RegExp(r'[a-z]').hasMatch(token),
    );
  }

  /// Collapses whitespace/newlines into a single line while preserving the
  /// highlight markers produced by `snippet()` or the Dart ranker.
  static String compact(String raw) {
    if (raw.isEmpty) return '';
    return raw
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  /// Splits [raw] into plain/highlighted segments for `RichText`.
  static List<SnippetSegment> parseSnippet(String raw) {
    final compacted = compact(raw);
    if (compacted.isEmpty) return const [];

    final segments = <SnippetSegment>[];
    final buffer = StringBuffer();
    var highlighted = false;

    void flush() {
      if (buffer.isEmpty) return;
      segments.add(SnippetSegment(buffer.toString(), highlighted: highlighted));
      buffer.clear();
    }

    for (final rune in compacted.runes) {
      if (rune == highlightStart.codeUnitAt(0)) {
        flush();
        highlighted = true;
      } else if (rune == highlightEnd.codeUnitAt(0)) {
        flush();
        highlighted = false;
      } else {
        buffer.writeCharCode(rune);
      }
    }
    flush();

    // Trim leading/trailing spaces that the markers may have separated out.
    if (segments.isEmpty) return const [];
    if (segments.length == 1) {
      final text = segments.first.text.trim();
      return text.isEmpty
          ? const []
          : [SnippetSegment(text, highlighted: segments.first.highlighted)];
    }
    segments[0] = SnippetSegment(
      segments.first.text.replaceFirst(RegExp(r'^\s+'), ''),
      highlighted: segments.first.highlighted,
    );
    segments[segments.length - 1] = SnippetSegment(
      segments.last.text.replaceFirst(RegExp(r'\s+$'), ''),
      highlighted: segments.last.highlighted,
    );
    return segments.where((segment) => segment.text.isNotEmpty).toList();
  }

  /// Plain text without highlight markers.
  static String plain(String raw) {
    return parseSnippet(raw).map((segment) => segment.text).join();
  }

  /// Classic Levenshtein edit distance with an early exit once [maxDistance]
  /// is exceeded. Lower-cases both inputs so suggestions are case-insensitive.
  static int levenshtein(
    String a,
    String b, {
    int maxDistance = 2,
  }) {
    final left = a.toLowerCase();
    final right = b.toLowerCase();
    if (left == right) return 0;
    if ((left.length - right.length).abs() > maxDistance) {
      return maxDistance + 1;
    }

    var previous = List<int>.generate(right.length + 1, (i) => i);
    var current = List<int>.filled(right.length + 1, 0);

    for (var i = 1; i <= left.length; i++) {
      current[0] = i;
      var rowMin = current[0];
      for (var j = 1; j <= right.length; j++) {
        final substitution = previous[j - 1] +
            (left.codeUnitAt(i - 1) == right.codeUnitAt(j - 1) ? 0 : 1);
        final insertion = current[j - 1] + 1;
        final deletion = previous[j] + 1;
        current[j] = substitution < insertion
            ? (substitution < deletion ? substitution : deletion)
            : (insertion < deletion ? insertion : deletion);
        if (current[j] < rowMin) rowMin = current[j];
      }
      if (rowMin > maxDistance) return maxDistance + 1;
      final swap = previous;
      previous = current;
      current = swap;
    }
    return previous[right.length];
  }
}

/// "Did you mean?" suggestions over a set of indexed tokens.
class SearchSuggestion {
  const SearchSuggestion._();

  /// Returns a corrected query when at least one token is within
  /// [maxDistance] edits of an indexed token; otherwise null.
  static String? suggest(
    String query,
    Iterable<String> candidates, {
    int maxDistance = 2,
  }) {
    final queryTokens = SearchText.tokenize(query);
    if (queryTokens.isEmpty) return null;

    final candidateList = SearchText.candidateTokens(candidates).toSet().toList();
    if (candidateList.isEmpty) return null;

    final corrected = <String>[];
    var changed = false;

    for (final token in queryTokens) {
      if (token.length < 3 || candidateList.contains(token)) {
        corrected.add(token);
        continue;
      }

      String? best;
      var bestDistance = maxDistance + 1;
      for (final candidate in candidateList) {
        if ((candidate.length - token.length).abs() > maxDistance) continue;
        final distance = SearchText.levenshtein(
          token,
          candidate,
          maxDistance: maxDistance,
        );
        if (distance > maxDistance) continue;
        if (distance < bestDistance ||
            (distance == bestDistance &&
                (best == null || candidate.compareTo(best) < 0))) {
          best = candidate;
          bestDistance = distance;
        }
      }

      if (best != null && best != token) {
        corrected.add(best);
        changed = true;
      } else {
        corrected.add(token);
      }
    }

    return changed ? corrected.join(' ') : null;
  }
}
