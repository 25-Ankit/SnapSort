// Reusable two-finger pinch detector for changing gallery density.
//
// Raw pointer tracking via Listener keeps this outside the gesture arena, so
// one-finger vertical scrolling and horizontal tab swiping continue to work
// exactly as before. A pinch only changes the grid when two or more fingers
// are down.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class PinchToResizeGrid extends StatefulWidget {
  const PinchToResizeGrid({
    super.key,
    required this.child,
    required this.columns,
    required this.onColumnsChanged,
    this.detectorKey,
    this.minColumns = 2,
    this.maxColumns = 5,
    this.pinchInThreshold = 0.8,
    this.pinchOutThreshold = 1.25,
    this.enabled = true,
    this.onPinchActiveChanged,
    this.onGestureStart,
  });

  final Widget child;

  /// Current cross-axis count. The parent owns this value so it can persist it.
  final int columns;

  /// Called once per pinch step with the next clamped column count.
  final ValueChanged<int> onColumnsChanged;

  /// Optional key placed on the internal [Listener] so tests can drive raw
  /// pointer events without entering the gesture arena.
  final Key? detectorKey;

  final int minColumns;
  final int maxColumns;

  /// Scale below this increments the column count (pinch in).
  final double pinchInThreshold;

  /// Scale above this decrements the column count (pinch out).
  final double pinchOutThreshold;

  final bool enabled;

  /// Reports whether a multi-touch pinch is currently in progress. MainShell
  /// uses this to temporarily lock the outer tab PageView physics.
  final ValueChanged<bool>? onPinchActiveChanged;

  /// Called when the first finger of a new gesture touches the grid. Parents
  /// use this to clear any post-pinch gesture suppression.
  final VoidCallback? onGestureStart;

  @override
  State<PinchToResizeGrid> createState() => _PinchToResizeGridState();
}

class _PinchToResizeGridState extends State<PinchToResizeGrid> {
  final Map<int, Offset> _pointers = <int, Offset>{};
  double? _startDistance;
  bool _steppedThisPinch = false;
  bool _pinchActive = false;

  double? get _currentDistance {
    if (_pointers.length != 2) return null;
    final points = _pointers.values.toList(growable: false);
    return (points[0] - points[1]).distance;
  }

  void _setPinchActive(bool active) {
    if (_pinchActive == active) return;
    _pinchActive = active;
    widget.onPinchActiveChanged?.call(active);
  }

  void _onPointerDown(PointerDownEvent event) {
    final firstPointer = _pointers.isEmpty;
    _pointers[event.pointer] = event.position;
    if (firstPointer) widget.onGestureStart?.call();
    if (!widget.enabled) return;

    if (_pointers.length == 2) {
      _startDistance = _currentDistance;
      _steppedThisPinch = false;
      _setPinchActive(true);
    } else if (_pointers.length > 2) {
      // A third finger makes the scale ambiguous until one lifts again.
      _startDistance = null;
      _steppedThisPinch = false;
      _setPinchActive(true);
    }
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (!_pointers.containsKey(event.pointer)) return;
    _pointers[event.pointer] = event.position;
    if (!widget.enabled) return;
    if (_pointers.length != 2 || _startDistance == null || _steppedThisPinch) {
      return;
    }

    final current = _currentDistance;
    final start = _startDistance;
    if (current == null || start == null || start <= 0) return;
    final scale = current / start;

    int? next;
    if (scale < widget.pinchInThreshold) {
      next = (widget.columns + 1).clamp(
        widget.minColumns,
        widget.maxColumns,
      );
    } else if (scale > widget.pinchOutThreshold) {
      next = (widget.columns - 1).clamp(
        widget.minColumns,
        widget.maxColumns,
      );
    }
    if (next == null) return;

    // One column step per pinch, even while the fingers keep moving.
    _steppedThisPinch = true;
    if (next == widget.columns) return;

    unawaited(HapticFeedback.selectionClick());
    widget.onColumnsChanged(next);
  }

  void _onPointerEnd(PointerEvent event) {
    _pointers.remove(event.pointer);
    if (_pointers.length < 2) {
      _startDistance = null;
      _steppedThisPinch = false;
      _setPinchActive(false);
    } else if (_pointers.length == 2) {
      // A third finger lifted: rebaseline the remaining pair.
      _startDistance = _currentDistance;
      _steppedThisPinch = false;
      _setPinchActive(widget.enabled);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      key: widget.detectorKey,
      behavior: HitTestBehavior.translucent,
      onPointerDown: _onPointerDown,
      onPointerMove: _onPointerMove,
      onPointerUp: _onPointerEnd,
      onPointerCancel: _onPointerEnd,
      child: widget.child,
    );
  }
}
