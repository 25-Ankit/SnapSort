// Efficient thumbnail tile backed by the platform storage adapter.

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:snap_index/core/constants.dart';
import 'package:snap_index/data/models/screenshot_item.dart';
import 'package:snap_index/state/screenshot_provider.dart';

class ScreenshotTile extends StatefulWidget {
  final ScreenshotItem item;
  final VoidCallback onTap;
  final bool hasLinks;

  const ScreenshotTile({
    super.key,
    required this.item,
    required this.onTap,
    this.hasLinks = false,
  });

  @override
  State<ScreenshotTile> createState() => _ScreenshotTileState();
}

class _ScreenshotTileState extends State<ScreenshotTile> {
  Future<Uint8List?>? _thumbnail;

  @override
  void initState() {
    super.initState();
    _loadThumbnail();
  }

  @override
  void didUpdateWidget(covariant ScreenshotTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.assetId != widget.item.assetId) {
      _loadThumbnail();
    }
  }

  void _loadThumbnail() {
    _thumbnail = context.read<ScreenshotProvider>().storage.loadThumbnail(
          widget.item.assetId,
          size: AppConstants.gridThumbnailSize.toInt(),
        );
  }

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: widget.onTap,
      borderRadius: BorderRadius.circular(12),
      child: Stack(
        fit: StackFit.expand,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: _buildThumbnail(),
          ),
          // Link indicator overlay
          if (widget.hasLinks)
            Positioned(
              top: 6,
              right: 6,
              child: Container(
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: Colors.black.withOpacity(0.7),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Icon(
                  Icons.link,
                  color: Colors.white,
                  size: 14,
                ),
              ),
            ),
        ],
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
          return _placeholder(icon: Icons.broken_image_outlined);
        }
        return Image.memory(
          bytes,
          fit: BoxFit.cover,
          gaplessPlayback: true,
          filterQuality: FilterQuality.low,
          errorBuilder: (_, __, ___) =>
              _placeholder(icon: Icons.broken_image_outlined),
        );
      },
    );
  }

  Widget _placeholder({IconData? icon}) {
    return ColoredBox(
      color: const Color(0x11000000),
      child: Center(
        child: icon != null
            ? Icon(icon, size: 24, color: Colors.black38)
            : const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
      ),
    );
  }
}
