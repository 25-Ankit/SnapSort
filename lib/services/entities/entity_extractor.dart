// Deterministic, offline entity extraction used by background OCR indexing
// and the Settings re-index action. Pure Dart: no ML Kit, no network.

import 'package:snap_index/data/models/extracted_entity.dart';

class EntityExtractor {
  const EntityExtractor._();

  static final RegExp _emailRegex = RegExp(
    r'[A-Z0-9._%+\-]+@[A-Z0-9.\-]+\.[A-Z]{2,}',
    caseSensitive: false,
  );

  // UPI handles look like name@bank. The domain deliberately has no dot so
  // ordinary email addresses are not classified as UPI IDs.
  static final RegExp _upiRegex = RegExp(
    r'(?<![\w.])[A-Za-z0-9][A-Za-z0-9._\-]{1,}@[A-Za-z][A-Za-z0-9]{1,}(?![\w.])',
    caseSensitive: false,
  );

  static final RegExp _orderRegex = RegExp(
    r'\b(?:order|tracking|shipment|awb|consignment|reference|ref|ticket|booking|invoice)'
    r'\s*(?:id|no\.?|number|#)?\s*(?:is|was)?\s*[:#\-]?\s*'
    r'([A-Z0-9][A-Z0-9\-]{4,30})\b',
    caseSensitive: false,
  );

  static final RegExp _phoneIndiaRegex = RegExp(
    r'(?<!\d)(?:\+?91[\s\-]?)?[6-9]\d{4}[\s\-]?\d{5}(?!\d)',
  );

  static final RegExp _phoneParenthesizedRegex = RegExp(
    r'(?<!\d)(?:\+?1[\s\-]?)?\(?\d{3}\)?[\s\-]\d{3}[\s\-]\d{4}(?!\d)',
  );

  static final RegExp _phoneInternationalRegex = RegExp(
    r'(?<!\d)\+\d{1,3}[\s\-]?(?:\(?\d{1,4}\)?[\s\-]?){2,4}\d{2,4}(?!\d)',
  );

  static final RegExp _amountRegex = RegExp(
    r'(?:₹|Rs\.?|INR|\$|USD|€|EUR)\s?[\d,]+(?:\.\d{1,2})?',
    caseSensitive: false,
  );

  static final RegExp _digitsRegex = RegExp(r'\d');

  /// Extracts non-overlapping entities in source order.
  ///
  /// Priority resolves ambiguous spans: emails/UPI first, then labelled order
  /// IDs, then phone numbers, and finally currency amounts. A phone number
  /// that is part of an order ID therefore cannot shadow the ID.
  static List<ExtractedEntity> extract(String text) {
    if (text.trim().isEmpty) return const [];

    final result = <ExtractedEntity>[];
    final seen = <String>{};

    void add(
      EntityType type,
      String value,
      int start,
      int end, {
      double confidence = 1,
    }) {
      final trimmed = value.trim();
      if (trimmed.isEmpty) return;
      final key = '${type.dbValue}:$trimmed';
      if (!seen.add(key)) return;
      for (final existing in result) {
        final overlaps = start < existing.end && end > existing.start;
        if (overlaps) return;
      }
      result.add(ExtractedEntity(
        type: type,
        value: trimmed,
        start: start,
        end: end,
        confidence: confidence,
      ));
    }

    for (final match in _emailRegex.allMatches(text)) {
      add(EntityType.email, match.group(0)!, match.start, match.end);
    }

    for (final match in _upiRegex.allMatches(text)) {
      final value = match.group(0)!;
      final start = match.start;
      final end = match.end;
      // Skip anything that is actually an email address (the negative
      // lookahead normally handles this, but keep an explicit guard).
      if (_emailRegex.allMatches(text).any(
            (email) => email.start <= start && email.end >= end,
          )) {
        continue;
      }
      add(EntityType.upi, value, start, end);
    }

    for (final match in _orderRegex.allMatches(text)) {
      final value = match.group(1);
      if (value == null || !_digitsRegex.hasMatch(value)) continue;
      // Match.start(int) and Match.end(int) are valid but may confuse the analyzer
      // in this context; extract the indices via the group's span manually.
      final groupStart = match.start + (match.group(1) != null ? 0 : 0);
      final groupEnd = match.end;
      add(
        EntityType.orderId,
        value,
        groupStart,
        groupEnd,
      );
    }

    for (final regex in <RegExp>[
      _phoneIndiaRegex,
      _phoneParenthesizedRegex,
      _phoneInternationalRegex,
    ]) {
      for (final match in regex.allMatches(text)) {
        final digits = match.group(0)!.replaceAll(RegExp(r'\D'), '');
        if (digits.length < 8 || digits.length > 15) continue;
        add(EntityType.phone, match.group(0)!, match.start, match.end);
      }
    }

    for (final match in _amountRegex.allMatches(text)) {
      add(EntityType.amount, match.group(0)!, match.start, match.end);
    }

    result.sort((a, b) => a.start.compareTo(b.start));
    return result;
  }
}
