// Pure-Dart weighted BM25 ranking and snippet extraction for platforms where
// SQLite is built without FTS5 (notably Android 10's bundled SQLite).
//
// The scoring mirrors FTS5's field-weighted bm25() closely enough to keep
// result ordering consistent across Android versions, while snippets use the
// same highlight markers as SQLite's snippet() function.

import 'dart:math' as math;

import 'package:snap_index/data/models/screenshot_item.dart';
import 'package:snap_index/services/search/search_text.dart';

class SearchRanker {
  const SearchRanker._();

  /// Field weights: tags > notes > app name > QR payload > OCR text.
  static const double tagWeight = 10;
  static const double noteWeight = 6;
  static const double appWeight = 4;
  static const double qrWeight = 2;
  static const double ocrWeight = 1;

  static const double _k1 = 1.2;
  static const double _b = 0.75;
  static const int _maxSnippetChars = 120;

  static final RegExp _wordRegex = RegExp(r'[A-Za-z0-9_]+', unicode: true);

  /// Ranks [items] for [query] and attaches a highlighted 1-line snippet.
  static List<ScreenshotItem> rank(List<ScreenshotItem> items, String query) {
    if (items.isEmpty) return items;
    final queryTokens = SearchText.tokenize(query).toSet().toList();
    if (queryTokens.isEmpty) return items;

    final docs = items.map(_Doc.fromItem).toList();
    final totalDocs = docs.length;
    final averageLength = docs.fold<int>(0, (sum, doc) => sum + doc.length) /
        totalDocs;

    final documentFrequencies = <String, int>{};
    for (final token in queryTokens) {
      documentFrequencies[token] =
          docs.where((doc) => doc.containsPrefix(token)).length;
    }

    final scored = <_ScoredItem>[];
    for (var i = 0; i < docs.length; i++) {
      final doc = docs[i];
      var score = 0.0;
      for (final token in queryTokens) {
        final frequency = documentFrequencies[token] ?? 0;
        if (frequency == 0) continue;
        final idf = math.log(
          1 + (totalDocs - frequency + 0.5) / (frequency + 0.5),
        );
        final lengthNorm =
            _k1 * (1 - _b + _b * doc.length / (averageLength == 0 ? 1 : averageLength));
        var termFrequency = 0.0;
        termFrequency += doc.tags.where((word) => word.startsWith(token)).length *
            tagWeight;
        termFrequency += doc.note.where((word) => word.startsWith(token)).length *
            noteWeight;
        termFrequency += doc.app.where((word) => word.startsWith(token)).length *
            appWeight;
        termFrequency += doc.qr.where((word) => word.startsWith(token)).length *
            qrWeight;
        termFrequency += doc.ocr.where((word) => word.startsWith(token)).length *
            ocrWeight;
        if (termFrequency == 0) continue;
        score += idf *
            (termFrequency * (_k1 + 1)) /
            (termFrequency + lengthNorm);
      }

      final highlighted = _buildSnippet(doc, queryTokens.toSet());
      scored.add(_ScoredItem(
        item: items[i].copyWith(
          searchSnippet: highlighted,
          searchRank: score,
        ),
        score: score,
      ));
    }

    scored.sort((a, b) {
      final byScore = b.score.compareTo(a.score);
      if (byScore != 0) return byScore;
      return b.item.createdAt.compareTo(a.item.createdAt);
    });
    return scored.map((entry) => entry.item).toList();
  }

  /// Builds a compact snippet for one item. Used as a fallback when FTS5's
  /// `snippet()` returns an empty string (for example when only a tag matched).
  static String snippetFor(ScreenshotItem item, Iterable<String> queryTokens) {
    final tokens = queryTokens.toSet();
    if (tokens.isEmpty) return '';
    return _buildSnippet(_Doc.fromItem(item), tokens);
  }

  static String _buildSnippet(_Doc doc, Set<String> queryTokens) {
    final fields = <_Field>[
      _Field(doc.ocrText, ocrWeight),
      _Field(doc.qrText, qrWeight),
      _Field(doc.noteText, noteWeight),
      _Field(doc.tagsText, tagWeight),
      _Field(doc.appText, appWeight),
    ]..sort((a, b) => b.weight.compareTo(a.weight));

    for (final field in fields) {
      if (field.text.isEmpty) continue;
      final match = _firstMatch(field.text, queryTokens);
      if (match == null) continue;
      return _window(field.text, match.start, match.end);
    }

    for (final field in fields) {
      if (field.text.isEmpty) continue;
      return SearchText.compact(_truncate(field.text, _maxSnippetChars));
    }
    return '';
  }

  static _Match? _firstMatch(String text, Set<String> queryTokens) {
    for (final match in _wordRegex.allMatches(text)) {
      final word = match.group(0)!.toLowerCase();
      for (final token in queryTokens) {
        if (word.startsWith(token)) {
          return _Match(match.start, match.end);
        }
      }
    }
    return null;
  }

  static String _window(String text, int matchStart, int matchEnd) {
    var start = matchStart;
    while (start > 0 &&
        matchStart - start < 48 &&
        !RegExp(r'\s').hasMatch(text[start - 1])) {
      start--;
    }
    var end = matchEnd;
    while (end < text.length &&
        end - matchEnd < _maxSnippetChars - 48 &&
        !RegExp(r'\s').hasMatch(text[end])) {
      end++;
    }

    var snippet = text.substring(start, end);
    final relativeStart = matchStart - start;
    final relativeEnd = matchEnd - start;
    snippet = snippet.substring(0, relativeStart) +
        SearchText.highlightStart +
        snippet.substring(relativeStart, relativeEnd) +
        SearchText.highlightEnd +
        snippet.substring(relativeEnd);

    final compacted = SearchText.compact(snippet);
    final prefix = start > 0 ? '… ' : '';
    final suffix = end < text.length ? ' …' : '';
    return SearchText.compact('$prefix$compacted$suffix');
  }

  static String _truncate(String text, int limit) {
    if (text.length <= limit) return text;
    return '${text.substring(0, limit)} …';
  }
}

class _Doc {
  _Doc({
    required this.tagsText,
    required this.noteText,
    required this.appText,
    required this.ocrText,
    required this.qrText,
    required this.tags,
    required this.note,
    required this.app,
    required this.ocr,
    required this.qr,
  });

  final String tagsText;
  final String noteText;
  final String appText;
  final String ocrText;
  final String qrText;
  final List<String> tags;
  final List<String> note;
  final List<String> app;
  final List<String> ocr;
  final List<String> qr;

  int get length => tags.length + note.length + app.length + ocr.length + qr.length;

  bool containsPrefix(String token) {
    bool inField(List<String> words) => words.any((word) => word.startsWith(token));
    return inField(tags) ||
        inField(note) ||
        inField(app) ||
        inField(ocr) ||
        inField(qr);
  }

  static _Doc fromItem(ScreenshotItem item) {
    final tagsText = item.tags.join(' ');
    final noteText = item.note;
    final appText = item.sourceApp;
    final ocrText = item.extractedText;
    final qrText = item.qrPayload;
    return _Doc(
      tagsText: tagsText,
      noteText: noteText,
      appText: appText,
      ocrText: ocrText,
      qrText: qrText,
      tags: SearchText.tokenize(tagsText),
      note: SearchText.tokenize(noteText),
      app: SearchText.tokenize(appText),
      ocr: SearchText.tokenize(ocrText),
      qr: SearchText.tokenize(qrText),
    );
  }
}

class _ScoredItem {
  const _ScoredItem({required this.item, required this.score});
  final ScreenshotItem item;
  final double score;
}

class _Field {
  const _Field(this.text, this.weight);
  final String text;
  final double weight;
}

class _Match {
  const _Match(this.start, this.end);
  final int start;
  final int end;
}
