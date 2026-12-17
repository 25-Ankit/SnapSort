// Reusable vertical drag-to-dismiss wrapper used by both the Photos & Videos
// viewer (photo pages and video player pages) and the Screenshots ViewerScreen.
//
// - Vertical drag down (and optional drag up) when at 1.0x zoom and a single
//   pointer translates the content vertically, scales it down slightly, and
//   fades the backdrop.
// - Dismiss (`Navigator.pop`) when vertical drag distance > 120 px OR vertical
//   fling velocity > 700 px/s; otherwise snap back smoothly to Offset.zero /
//   scale 1.0.
// - An optional `onDismiss` callback runs before the pop so callers can pause
//   an active video controller.
//
// Routes hosting this widget should be opened with `opaque: false`
// (PageRouteBuilder) so the underlying grid is visible behind the fading
// backdrop.
//
// `child` must be focusable / paint the content to drag against; single-finger
// horizontal drags are intentionally NOT claimed here so PageView left/right
// paging continues to work.
import 'package:flutter/material.dart';

/// Threshold (px) of vertical travel before the viewer is dismissed.
const double kDragDismissDistanceThreshold = 120.0;

/// Vertical fling velocity (px/s) above which the viewer is dismissed.
const double kDragDismissFlingThreshold = 700.0;

/// Smallest scale the content reaches at full drag extent.
const double kDragDismissMinScale = 0.82;

class DragToDismissWrapper extends StatefulWidget {
  const DragToDismissWrapper({
    super.key,
    required this.child,
    this.onDismiss,
    this.onDragProgress,
    this.enableDragUp = false,
    this.isZoomed = false,
    this.pointerCount = 1,
  });

  final Widget child;

  /// Runs before `Navigator.pop` so callers can pause an active video
  /// controller. Returning `false` aborts the dismissal.
  final Future<bool> Function()? onDismiss;

  /// Reports the live drag offset and backdrop opacity so the parent can fade
  //  its own background (e.g. Scaffold backgroundColor) in sync.
  final void Function(double offset, double opacity)? onDragProgress;

  /// Whether dragging up also dismisses (drag down always dismisses).
  final bool enableDragUp;

  /// Current zoom state; when true the vertical drag is disabled so zoomed-in
  //  panning continues to work.
  final bool isZoomed;

  /// Number of pointers currently down on the content; single-finger only.
  final int pointerCount;

  @override
  State<DragToDismissWrapper> createState() => _DragToDismissWrapperState();
}

class _DragToDismissWrapperState extends State<DragToDismissWrapper>
    with SingleTickerProviderStateMixin {
  double _dragOffset = 0;
  double _dragOpacity = 1;
  late final AnimationController _resetController;
  Animation<double>? _resetAnimation;

  bool _getDismissible() =>
      !widget.isZoomed && widget.pointerCount == 1;

  @override
  void initState() {
    super.initState();
    _resetController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 180),
    )..addListener(_onResetTick);
  }

  @override
  void dispose() {
    _resetController.dispose();
    super.dispose();
  }

  void _onResetTick() {
    final animation = _resetAnimation;
    if (animation == null || !mounted) return;
    setState(() {
      _dragOffset = animation.value;
      _dragOpacity = _opacityForOffset(_dragOffset);
      widget.onDragProgress?.call(_dragOffset, _dragOpacity);
    });
  }

  double _opacityForOffset(double offset) {
    final height = MediaQuery.sizeOf(context).height;
    if (height <= 0) return 1;
    return (1 - offset / (height * 0.55)).clamp(0.15, 1.0).toDouble();
  }

  double _scaleForOffset(double offset) {
    final height = MediaQuery.sizeOf(context).height;
    if (height <= 0) return 1;
    final t = (offset / (height * 0.55)).clamp(0.0, 1.0);
    return 1.0 - (1.0 - kDragDismissMinScale) * t;
  }

  void _onVerticalDragUpdate(DragUpdateDetails details) {
    if (!_getDismissible()) return;
    _resetController.stop();
    final next = (_dragOffset + details.delta.dy).clamp(0.0, double.infinity);
    setState(() {
      _dragOffset = next;
      _dragOpacity = _opacityForOffset(next);
      widget.onDragProgress?.call(_dragOffset, _dragOpacity);
    });
  }

  Future<void> _onVerticalDragEnd(DragEndDetails details) async {
    if (!_getDismissible()) return;
    final velocity = details.primaryVelocity ?? 0;
    final shouldDismiss =
        _dragOffset > kDragDismissDistanceThreshold ||
        velocity.abs() > kDragDismissFlingThreshold;

    if (shouldDismiss) {
      final allowed = await widget.onDismiss?.call() ?? true;
      if (!mounted) return;
      if (allowed) {
        Navigator.of(context).pop();
      } else {
        _animateDragBack();
      }
      return;
    }
    _animateDragBack();
  }

  void _animateDragBack() {
    if (_dragOffset <= 0) return;
    _resetAnimation = Tween<double>(begin: _dragOffset, end: 0).animate(
      CurvedAnimation(parent: _resetController, curve: Curves.easeOut),
    );
    _resetController.forward(from: 0).whenComplete(() {
      if (!mounted) return;
      setState(() {
        _dragOffset = 0;
        _dragOpacity = 1;
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    return Transform.translate(
      offset: Offset(0, _dragOffset),
      child: Transform.scale(
        scale: _scaleForOffset(_dragOffset),
        alignment: Alignment.center,
        child: Opacity(
          opacity: _dragOpacity,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onVerticalDragUpdate:
                _getDismissible() ? _onVerticalDragUpdate : null,
            onVerticalDragEnd:
                _getDismissible() ? _onVerticalDragEnd : null,
            child: widget.child,
          ),
        ),
      ),
    );
  }
}
