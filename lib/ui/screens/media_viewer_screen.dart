// Full-screen Photos & Videos viewer with lightweight local video playback.
//
// Playback uses video_player + video_player_win (registered by pubspec). Images
// reuse the same simple zoom/pan viewer, but no OCR details are shown here.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:snap_index/core/date_grouping.dart';
import 'package:snap_index/core/media_format.dart';
import 'package:snap_index/data/models/media_item.dart';
import 'package:snap_index/data/models/sync_session.dart';
import 'package:snap_index/state/media_provider.dart';
import 'package:snap_index/ui/widgets/drag_to_dismiss_wrapper.dart';
import 'package:snap_index/ui/widgets/zoomable_image.dart';
import 'package:video_player/video_player.dart';

class MediaViewerScreen extends StatefulWidget {
  const MediaViewerScreen({
    super.key,
    required this.items,
    required this.initialIndex,
    this.remoteSession,
  });

  final List<MediaItem> items;
  final int initialIndex;

  /// Optional remote session for streaming videos from another device.
  /// When provided, videos are played via network URL with auth token.
  final SyncSession? remoteSession;

  @override
  State<MediaViewerScreen> createState() => _MediaViewerScreenState();
}

class _MediaViewerScreenState extends State<MediaViewerScreen> {
  late final PageController _pageController;
  late int _currentIndex;
  bool _zoomGestureLocked = false;
  int _zoomResetToken = 0;

  /// The controller of the video currently visible on a page, so drag-to-dismiss
  //  can pause playback (and stop audio) before popping the route.
  VideoPlayerController? _activeVideoController;

  @override
  void initState() {
    super.initState();
    _currentIndex =
        widget.initialIndex.clamp(0, widget.items.length - 1).toInt();
    _pageController = PageController(initialPage: _currentIndex);
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  void _onPageChanged(int index) {
    setState(() {
      _currentIndex = index;
      _zoomGestureLocked = false;
      _zoomResetToken++;
    });
  }

  void _onZoomLockChanged(int index, bool locked) {
    if (index != _currentIndex || locked == _zoomGestureLocked) return;
    setState(() => _zoomGestureLocked = locked);
  }

  /// Registers a video controller so drag-to-dismiss can pause it.
  void _registerVideoController(VideoPlayerController controller) {
    if (!mounted) return;
    setState(() => _activeVideoController = controller);
  }

  /// Pauses the active video controller (if any) before dismissal so audio
  /// stops immediately, then returns true to allow the pop.
  Future<bool> _pauseVideoAndDismiss() async {
    _activeVideoController?.pause();
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.items[_currentIndex];
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          PageView.builder(
            controller: _pageController,
            physics: _zoomGestureLocked
                ? const NeverScrollableScrollPhysics()
                : const PageScrollPhysics(),
            itemCount: widget.items.length,
            onPageChanged: _onPageChanged,
            itemBuilder: (context, index) {
              final current = widget.items[index];
              if (current.isVideo) {
                return DragToDismissWrapper(
                  key: ValueKey('media-video-dismiss-${current.id}'),
                  isZoomed: false,
                  pointerCount: 1,
                  onDismiss: _pauseVideoAndDismiss,
                  child: _VideoMediaPage(
                    item: current,
                    remoteSession: widget.remoteSession,
                    onControllerReady: _registerVideoController,
                  ),
                );
              }
              return DragToDismissWrapper(
                key: ValueKey('media-photo-dismiss-${current.id}'),
                isZoomed: _zoomGestureLocked,
                pointerCount: 1,
                child: ZoomableImage(
                  key: ValueKey('media-zoom-${current.id}'),
                  resetToken: _zoomResetToken,
                  onZoomLockChanged: (locked) =>
                      _onZoomLockChanged(index, locked),
                  child: _ImageMediaPage(item: current),
                ),
              );
            },
          ),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Row(
                children: [
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close, color: Colors.white),
                    style: IconButton.styleFrom(
                      backgroundColor: Colors.black.withOpacity(0.5),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          item.isVideo ? 'Video' : 'Photo',
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          formatFullTimestamp(
                            DateTime.fromMillisecondsSinceEpoch(
                              item.createdAt,
                            ),
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Text(
                    '${_currentIndex + 1} / ${widget.items.length}',
                    style: const TextStyle(color: Colors.white),
                  ),
                  const SizedBox(width: 8),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ImageMediaPage extends StatefulWidget {
  const _ImageMediaPage({required this.item});

  final MediaItem item;

  @override
  State<_ImageMediaPage> createState() => _ImageMediaPageState();
}

class _ImageMediaPageState extends State<_ImageMediaPage> {
  late Future<Uint8List?> _bytes;

  @override
  void initState() {
    super.initState();
    _bytes = context.read<MediaProvider>().storage.loadFileBytes(
          widget.item.id,
        );
  }

  @override
  void didUpdateWidget(covariant _ImageMediaPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.id != widget.item.id) {
      _bytes = context.read<MediaProvider>().storage.loadFileBytes(
            widget.item.id,
          );
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Uint8List?>(
      future: _bytes,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(
            child: CircularProgressIndicator(color: Colors.white),
          );
        }
        final bytes = snapshot.data;
        if (bytes == null || bytes.isEmpty) {
          return const Center(
            child: Icon(
              Icons.broken_image_outlined,
              color: Colors.white54,
              size: 64,
            ),
          );
        }
        return Center(
          child: Image.memory(
            bytes,
            fit: BoxFit.contain,
            gaplessPlayback: true,
            errorBuilder: (_, __, ___) => const Center(
              child: Icon(
                Icons.broken_image_outlined,
                color: Colors.white54,
                size: 64,
              ),
            ),
          ),
        );
      },
    );
  }
}

class _VideoMediaPage extends StatefulWidget {
  const _VideoMediaPage({
    required this.item,
    this.remoteSession,
    this.onControllerReady,
  });

  final MediaItem item;
  final SyncSession? remoteSession;

  /// Called with the initialized controller so the parent can pause it on
  //  drag-to-dismiss.
  final void Function(VideoPlayerController)? onControllerReady;

  @override
  State<_VideoMediaPage> createState() => _VideoMediaPageState();
}

class _VideoMediaPageState extends State<_VideoMediaPage> {
  VideoPlayerController? _controller;
  String? _error;
  double _playbackSpeed = 1;

  @override
  void initState() {
    super.initState();
    _initialize();
  }

  Future<void> _initialize() async {
    try {
      VideoPlayerController controller;
      if (widget.remoteSession != null) {
        // Remote video streaming via network URL with auth token.
        final url =
            'http://${widget.remoteSession!.ip}:${widget.remoteSession!.port}/api/media/${Uri.encodeComponent(widget.item.id)}/raw?token=${widget.remoteSession!.token}';
        controller = VideoPlayerController.networkUrl(Uri.parse(url));
      } else {
        // Local video playback.
        final storage = context.read<MediaProvider>().storage;
        final path = widget.item.path.isNotEmpty
            ? widget.item.path
            : await storage.getFilePath(widget.item.id);
        if (path == null || path.isEmpty) {
          throw const FormatException('Video file is unavailable.');
        }
        controller = VideoPlayerController.file(File(path));
      }
      await controller.initialize();
      await controller.setLooping(false);
      if (!mounted) {
        await controller.dispose();
        return;
      }
      setState(() => _controller = controller);
      widget.onControllerReady?.call(controller);
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = 'Could not play this video.');
    }
  }

  @override
  void dispose() {
    final controller = _controller;
    _controller = null;
    if (controller != null) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.error_outline,
              color: Colors.white70,
              size: 56,
            ),
            const SizedBox(height: 12),
            Text(_error!, style: const TextStyle(color: Colors.white70)),
          ],
        ),
      );
    }

    final controller = _controller;
    if (controller == null) {
      return const Center(
        child: CircularProgressIndicator(color: Colors.white),
      );
    }

    return SafeArea(
      child: Column(
        children: [
          const SizedBox(height: 64),
          Expanded(
            child: Center(
              child: ValueListenableBuilder<VideoPlayerValue>(
                valueListenable: controller,
                builder: (context, value, _) {
                  return GestureDetector(
                    onTap: () {
                      value.isPlaying ? controller.pause() : controller.play();
                    },
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        AspectRatio(
                          aspectRatio: value.aspectRatio <= 0
                              ? 16 / 9
                              : value.aspectRatio,
                          child: VideoPlayer(controller),
                        ),
                        if (!value.isPlaying)
                          const DecoratedBox(
                            decoration: BoxDecoration(
                              color: Colors.black45,
                              shape: BoxShape.circle,
                            ),
                            child: Padding(
                              padding: EdgeInsets.all(12),
                              child: Icon(
                                Icons.play_arrow,
                                color: Colors.white,
                                size: 42,
                              ),
                            ),
                          ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
          _buildControls(controller),
          const SizedBox(height: 12),
        ],
      ),
    );
  }

  Widget _buildControls(VideoPlayerController controller) {
    return ValueListenableBuilder<VideoPlayerValue>(
      valueListenable: controller,
      builder: (context, value, _) {
        final durationMs = value.duration.inMilliseconds;
        final maxMs = durationMs > 0 ? durationMs.toDouble() : 1.0;
        final positionMs =
            value.position.inMilliseconds.clamp(0, durationMs).toDouble();
        final muted = value.volume <= 0;

        return Container(
          margin: const EdgeInsets.symmetric(horizontal: 16),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: Colors.black.withOpacity(0.72),
            borderRadius: BorderRadius.circular(18),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Text(
                    formatPlaybackPosition(value.position),
                    style: const TextStyle(color: Colors.white70, fontSize: 12),
                  ),
                  Expanded(
                    child: Slider(
                      value: positionMs,
                      max: maxMs,
                      activeColor: Colors.white,
                      inactiveColor: Colors.white24,
                      onChanged: durationMs <= 0
                          ? null
                          : (next) => controller.seekTo(
                                Duration(milliseconds: next.round()),
                              ),
                    ),
                  ),
                  Text(
                    formatPlaybackPosition(value.duration),
                    style: const TextStyle(color: Colors.white70, fontSize: 12),
                  ),
                ],
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  IconButton(
                    tooltip: value.isPlaying ? 'Pause' : 'Play',
                    onPressed: () => value.isPlaying
                        ? controller.pause()
                        : controller.play(),
                    icon: Icon(
                      value.isPlaying ? Icons.pause : Icons.play_arrow,
                      color: Colors.white,
                    ),
                  ),
                  IconButton(
                    tooltip: muted ? 'Unmute' : 'Mute',
                    onPressed: () => controller.setVolume(muted ? 1.0 : 0.0),
                    icon: Icon(
                      muted ? Icons.volume_off : Icons.volume_up,
                      color: Colors.white,
                    ),
                  ),
                  PopupMenuButton<double>(
                    tooltip: 'Playback speed',
                    color: Colors.black87,
                    initialValue: _playbackSpeed,
                    onSelected: (speed) {
                      controller.setPlaybackSpeed(speed);
                      setState(() => _playbackSpeed = speed);
                    },
                    itemBuilder: (context) => const [
                      PopupMenuItem(value: 0.5, child: Text('0.5x')),
                      PopupMenuItem(value: 0.75, child: Text('0.75x')),
                      PopupMenuItem(value: 1, child: Text('1x')),
                      PopupMenuItem(value: 1.25, child: Text('1.25x')),
                      PopupMenuItem(value: 1.5, child: Text('1.5x')),
                      PopupMenuItem(value: 2, child: Text('2x')),
                    ],
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      child: Text(
                        '${_playbackSpeed}x',
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}
