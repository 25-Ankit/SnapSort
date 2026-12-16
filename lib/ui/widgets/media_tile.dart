// Grid tile for Photos & Videos. Videos carry a duration badge in the
// bottom-left corner; images render the platform thumbnail directly.

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:snap_index/core/media_format.dart';
import 'package:snap_index/data/models/media_item.dart';
import 'package:snap_index/state/media_provider.dart';

class MediaTile extends StatefulWidget {
  const MediaTile({
    super.key,
    required this.item,
    required this.onTap,
  });

  final MediaItem item;
  final VoidCallback onTap;

  @override
  State<MediaTile> createState() => _MediaTileState();
}

class _MediaTileState extends State<MediaTile> {
  Future<Uint8List?>? _thumbnail;

  @override
  void initState() {
    super.initState();
    _loadThumbnail();
  }

  @override
  void didUpdateWidget(covariant MediaTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.id != widget.item.id) {
      _loadThumbnail();
    }
  }

  void _loadThumbnail() {
    _thumbnail = context.read<MediaProvider>().storage.loadThumbnail(
          widget.item.id,
          size: 400,
        );
  }

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: widget.onTap,
      borderRadius: BorderRadius.circular(12),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Stack(
          fit: StackFit.expand,
          children: [
            _buildThumbnail(),
            if (widget.item.isVideo) ...[
              const Center(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: Colors.black45,
                    shape: BoxShape.circle,
                  ),
                  child: Padding(
                    padding: EdgeInsets.all(6),
                    child: Icon(
                      Icons.play_arrow,
                      color: Colors.white,
                      size: 26,
                    ),
                  ),
                ),
              ),
              Positioned(
                left: 6,
                bottom: 6,
                child: Container(
                  key: ValueKey('video-duration-${widget.item.id}'),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                  decoration: BoxDecoration(
                    color: Colors.black.withOpacity(0.72),
                    borderRadius: BorderRadius.circular(7),
                  ),
                  child: Text(
                    formatVideoDuration(widget.item.durationMs),
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildThumbnail() {
    return FutureBuilder<Uint8List?>(
      future: _thumbnail,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return _placeholder();
        }
        final bytes = snapshot.data;
        if (bytes == null || bytes.isEmpty) {
          return _placeholder(
            icon: widget.item.isVideo
                ? Icons.movie_outlined
                : Icons.broken_image_outlined,
          );
        }
        return Image.memory(
          bytes,
          fit: BoxFit.cover,
          gaplessPlayback: true,
          filterQuality: FilterQuality.low,
          errorBuilder: (_, __, ___) => _placeholder(
            icon: widget.item.isVideo
                ? Icons.movie_outlined
                : Icons.broken_image_outlined,
          ),
        );
      },
    );
  }

  Widget _placeholder({IconData? icon}) {
    return ColoredBox(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: Center(
        child: icon != null
            ? Icon(
                icon,
                size: 30,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              )
            : const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
      ),
    );
  }
}
