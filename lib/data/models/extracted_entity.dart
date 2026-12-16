// Typed, tappable values extracted from OCR text (schema v5).
//
// Kept free of Flutter imports so the extractor and its tests stay pure Dart
// and can run inside an isolate or on Windows without a rendering surface.

/// Entity kinds surfaced as one-tap copy actions in the viewer.
enum EntityType {
  phone('Phone', 'Copy Number'),
  email('Email', 'Copy Email'),
  upi('UPI', 'Copy UPI'),
  amount('Amount', 'Copy Amount'),
  orderId('Order ID', 'Copy ID');

  const EntityType(this.label, this.actionLabel);

  /// Human-readable name used in headings and tooltips.
  final String label;

  /// Label for the one-tap action chip.
  final String actionLabel;

  /// Stable value persisted inside `entities_json`.
  String get dbValue => name;

  /// Decodes an unknown value to null so corrupt JSON never throws.
  static EntityType? fromDbValue(String? value) {
    for (final type in EntityType.values) {
      if (type.name == value) return type;
    }
    return null;
  }
}

/// A single value found at [start]/[end] in the OCR text.
class ExtractedEntity {
  const ExtractedEntity({
    required this.type,
    required this.value,
    required this.start,
    required this.end,
    this.confidence = 1,
  });

  final EntityType type;

  /// The exact text copied by the one-tap action.
  final String value;

  /// Inclusive start offset in the source OCR text.
  final int start;

  /// Exclusive end offset in the source OCR text.
  final int end;

  /// 0..1 confidence; deterministic regex matches currently use 1.
  final double confidence;

  Map<String, dynamic> toJson() => {
        'type': type.dbValue,
        'value': value,
        'start': start,
        'end': end,
        'confidence': confidence,
      };

  /// Returns null for malformed entries so one bad record cannot hide the rest.
  static ExtractedEntity? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final type = EntityType.fromDbValue(raw['type']?.toString());
    final value = raw['value']?.toString() ?? '';
    if (type == null || value.isEmpty) return null;
    final start = raw['start'];
    final end = raw['end'];
    final confidence = raw['confidence'];
    return ExtractedEntity(
      type: type,
      value: value,
      start: start is int ? start : int.tryParse('$start') ?? 0,
      end: end is int ? end : int.tryParse('$end') ?? 0,
      confidence: confidence is num ? confidence.toDouble() : 1,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ExtractedEntity &&
          type == other.type &&
          value == other.value &&
          start == other.start &&
          end == other.end;

  @override
  int get hashCode => Object.hash(type, value, start, end);

  @override
  String toString() => 'ExtractedEntity($type, $value, $start..$end)';
}
