// Shared pinch-to-zoom + animated double-tap image surface used by the
// Screenshots and Photos & Videos viewers.
//
// The widget owns its TransformationController and reports whether a gesture
// is currently "active" (two or more pointers down, or scale > 1.01) so the
// parent PageView can disable paging and vertical drag-to-dismiss while the
// user is manipulating the image.

import 'package:flutter/material.dart';

class ZoomableImage extends StatefulWidget {
  const ZoomableImage({
    super.key,
    required this.child,
    this.minScale = 1.0,
    this.maxScale = 4.0,
    this.doubleTapScale = 2.5,
    this.resetToken = 0,
    this.onScaleChanged,
    this.onZoomLockChanged,
  });

  /// Image/content to display. Usually a `Center(child: Image...)`.
  final Widget child;

  final double minScale;
  final double maxScale;

  /// Scale applied by a double tap at 1.0x.
  final double doubleTapScale;

  /// Increment to reset the transform to identity (used on page changes).
  final int resetToken;

  /// Reports the live scale from `getMaxScaleOnAxis()`.
  final ValueChanged<double>? onScaleChanged;

  /// Reports whether paging/dismiss gestures must be locked.
  final ValueChanged<bool>? onZoomLockChanged;

  @override
  State<ZoomableImage> createState() => ZoomableImageState();
}

class ZoomableImageState extends State<ZoomableImage>
    with SingleTickerProviderStateMixin {
  static const double _zoomedThreshold = 1.01;

  final TransformationController _controller = TransformationController();
  late final AnimationController _animationController;
  Animation<Matrix4>? _animation;

  int _activePointers = 0;
  double _scale = 1;
  bool _locked = false;
  bool _suppressNotifications = false;
  Offset? _doubleTapPosition;

  TransformationController get transformationController => _controller;
  double get scale => _scale;
  bool get isZoomed => _scale > _zoomedThreshold;
  bool get gestureLocked => _locked;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_handleTransformChanged);
    _animationController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 240),
    )..addListener(_handleAnimationTick);
  }

  @override
  void didUpdateWidget(covariant ZoomableImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.resetToken != widget.resetToken) {
      _resetTransform();
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_handleTransformChanged);
    _animationController
      ..removeListener(_handleAnimationTick)
      ..dispose();
    _controller.dispose();
    super.dispose();
  }

  void _handleTransformChanged() {
    final next = _controller.value.getMaxScaleOnAxis();
    if ((next - _scale).abs() < 0.001) return;
    _scale = next;
    if (!_suppressNotifications) {
      widget.onScaleChanged?.call(_scale);
      _refreshLock();
    }
  }

  void _handleAnimationTick() {
    final animation = _animation;
    if (animation == null) return;
    _controller.value = animation.value;
  }

  void _refreshLock() {
    final next = _activePointers >= 2 || _scale > _zoomedThreshold;
    if (next == _locked) return;
    _locked = next;
    widget.onZoomLockChanged?.call(next);
  }

  void _onPointerDown(PointerDownEvent event) {
    _animationController.stop();
    _activePointers++;
    _refreshLock();
  }

  void _onPointerEnd(PointerEvent event) {
    if (_activePointers > 0) _activePointers--;
    _refreshLock();
  }

  void _onDoubleTapDown(TapDownDetails details) {
    _doubleTapPosition = details.localPosition;
  }

  void _onDoubleTap() {
    final position = _doubleTapPosition ?? Offset.zero;
    if (_scale > _zoomedThreshold) {
      _animateTo(Matrix4.identity());
      return;
    }

    final targetScale = widget.doubleTapScale
        .clamp(widget.minScale, widget.maxScale)
        .toDouble();
    final dx = -position.dx * (targetScale - 1);
    final dy = -position.dy * (targetScale - 1);
    final target = Matrix4.identity()
      ..translate(dx, dy)
      ..scale(targetScale);
    _animateTo(target);
  }

  void _animateTo(Matrix4 target) {
    _animationController.stop();
    _animation = Matrix4Tween(
      begin: _controller.value.clone(),
      end: target,
    ).animate(
      CurvedAnimation(
        parent: _animationController,
        curve: Curves.easeOutCubic,
      ),
    );
    _animationController.forward(from: 0);
  }

  void _resetTransform() {
    _animationController.stop();
    _animation = null;
    _suppressNotifications = true;
    _controller.value = Matrix4.identity();
    _scale = 1;
    _locked = false;
    _suppressNotifications = false;
  }

  /// Immediately returns the image to 1.0x. Public for tests.
  void resetZoom() {
    _resetTransform();
    widget.onScaleChanged?.call(1);
    widget.onZoomLockChanged?.call(false);
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _onPointerDown,
      onPointerUp: _onPointerEnd,
      onPointerCancel: _onPointerEnd,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onDoubleTapDown: _onDoubleTapDown,
        onDoubleTap: _onDoubleTap,
        child: InteractiveViewer(
          transformationController: _controller,
          minScale: widget.minScale,
          maxScale: widget.maxScale,
          panEnabled: _scale > _zoomedThreshold,
          child: widget.child,
        ),
      ),
    );
  }
}
