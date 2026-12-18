// Reusable sleek floating pill toast ("Saved successfully") that hovers above
// the bottom navigation bar with smooth fade-in/fade-out (~1.8s).
//
// Usage: `AppToast.show(context, 'Saved successfully');`
// Auto-dismisses cleanly without leaving pending timers behind.

import 'dart:async';

import 'package:flutter/material.dart';

/// Shows a dark translucent pill toast above the bottom navigation bar.
///
/// Any previously shown toast is dismissed first. The toast fades in, stays
/// for about 1.8s, then fades out and removes its overlay entry. The dismiss
/// timer is cancelled on dispose so there are no pending-timer leaks.
class AppToast {
  AppToast._();

  /// Total lifetime of the toast before it begins fading out.
  static const Duration _lifetime = Duration(milliseconds: 1500);
  /// Fade-in / fade-out duration.
  static const Duration _fadeDuration = Duration(milliseconds: 300);

  static OverlayEntry? _current;

  /// Dismiss the currently showing toast, if any.
  static void _dismissCurrent() {
    _current?.remove();
    _current = null;
  }

  /// Show [message] in a floating pill toast over [context].
  static void show(
    BuildContext context,
    String message, {
    Duration lifetime = _lifetime,
  }) {
    _dismissCurrent();
    final entry = OverlayEntry(
      builder: (_) => _AppToastPane(message: message),
    );
    _current = entry;
    Overlay.of(context).insert(entry);
  }
}

class _AppToastPane extends StatefulWidget {
  final String message;
  const _AppToastPane({required this.message});

  @override
  State<_AppToastPane> createState() => _AppToastPaneState();
}

class _AppToastPaneState extends State<_AppToastPane>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _opacity;
  Timer? _dismissTimer;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: AppToast._fadeDuration,
    );
    _opacity = CurvedAnimation(parent: _controller, curve: Curves.easeInOut);
    _controller.forward();

    _dismissTimer = Timer(AppToast._lifetime, () {
      _controller.reverse().then((_) {
        AppToast._dismissCurrent();
      });
    });
  }

  @override
  void dispose() {
    _dismissTimer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _opacity,
      child: Stack(
        children: [
          Positioned(
            left: 0,
            right: 0,
            bottom: 70, // floats above the bottom navigation bar
            child: Center(
              child: Container(
                constraints: const BoxConstraints(maxWidth: 620),
                padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 13),
                decoration: BoxDecoration(
                  color: Colors.black.withOpacity(0.82),
                  borderRadius: BorderRadius.circular(24),
                ),
                child: Text(
                  widget.message,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                  ),
                  textAlign: TextAlign.center,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
