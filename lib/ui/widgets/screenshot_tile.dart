// Efficient thumbnail tile backed by the platform storage adapter.

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:snap_index/core/constants.dart';
import 'package:snap_index/data/models/screenshot_item.dart';
import 'package:snap_index/services/desktop/drag_service.dart';
import 'package:snap_index/services/search/search_text.dart';
import 'package:snap_index/state/screenshot_provider.dart';

class ScreenshotTile extends StatefulWidget {
  final ScreenshotItem item;
  final VoidCallback onTap;
  final bool hasLinks;
  final bool focused;

  /// Desktop hover affordances (shown on wide Windows layouts).
  final bool showHoverActions;
  final VoidCallback? onCopy;
  final VoidCallback? onDelete;

  /// Active search query; when non-empty the tile will show the search
  /// snippet with highlighted matches.
  final String? searchQuery;

  const ScreenshotTile({
    super.key,
    required this.item,
    required this.onTap,
    this.hasLinks = false,
    this.focused = false,
    this.showHoverActions = false,
    this.onCopy,
    this.onDelete,
    this.searchQuery,
  });

  @override
  State<ScreenshotTile> createState() => _ScreenshotTileState();
}

class _ScreenshotTileState extends State<ScreenshotTile> {
  Future<Uint8List?>? _thumbnail;
  bool _hovering = false;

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
    final colorScheme = Theme.of(context).colorScheme;
    final showActions = widget.showHoverActions &&
        (widget.focused || _hovering) &&
        (widget.onCopy != null || widget.onDelete != null);

    final tile = MouseRegion(
      onEnter: (_) => setState(() => _hovering = true),
      onExit: (_) => setState(() => _hovering = false),
      child: Stack(
        fit: StackFit.expand,
        children: [
          AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color:
                    widget.focused ? colorScheme.primary : Colors.transparent,
                width: 2,
              ),
            ),
            child: InkWell(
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
                  if (showActions)
                    Positioned(
                      left: 6,
                      top: 6,
                      child: Row(
                        children: [
                          if (widget.onCopy != null)
                            _HoverActionButton(
                              icon: Icons.copy,
                              tooltip: 'Copy Image',
                              onPressed: widget.onCopy!,
                            ),
                          if (widget.onDelete != null) ...[
                            const SizedBox(width: 4),
                            _HoverActionButton(
                              icon: Icons.delete_outline,
                              tooltip: 'Delete',
                              destructive: true,
                              onPressed: widget.onDelete!,
                            ),
                          ],
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
            // Search snippet preview overlay (when searching)
            if (widget.searchQuery != null &&
                widget.searchQuery!.isNotEmpty &&
                widget.item.searchSnippet.isNotEmpty)
              Positioned(
                left: 6,
                right: 6,
                bottom: 6,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: Colors.black.withOpacity(0.8),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: _buildSearchSnippet(widget.item.searchSnippet),
                ),
              ),
        ],
      ),
    );

    return ScreenshotDragWrapper(
      assetId: widget.item.assetId,
      filePath: widget.item.filePath,
      loadBytes: () => context
          .read<ScreenshotProvider>()
          .storage
          .loadFileBytes(widget.item.assetId),
      child: tile,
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
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: Center(
        child: icon != null
            ? Icon(
                icon,
                size: 24,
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

  Widget _buildSearchSnippet(String snippet) {
    final segments = SearchText.parseSnippet(snippet);
    if (segments.isEmpty) return const SizedBox.shrink();
    final colorScheme = Theme.of(context).colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: segments.map((segment) {
        return Text(
          segment.text,
          style: TextStyle(
            fontSize: 11,
            color: segment.highlighted
                ? colorScheme.primaryContainer
                : Colors.white70,
            backgroundColor: segment.highlighted
                ? colorScheme.onPrimaryContainer
                : Colors.transparent,
            fontWeight:
                segment.highlighted ? FontWeight.w600 : FontWeight.normal,
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        );
      }).toList(),
    );
  }
}

class _HoverActionButton extends StatelessWidget {
  const _HoverActionButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.destructive = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.black.withOpacity(0.68),
      shape: const CircleBorder(),
      child: IconButton(
        icon: Icon(icon, size: 16),
        color: destructive ? Theme.of(context).colorScheme.error : Colors.white,
        tooltip: tooltip,
        visualDensity: VisualDensity.compact,
        constraints: const BoxConstraints.tightFor(width: 30, height: 30),
        padding: EdgeInsets.zero,
        onPressed: onPressed,
      ),
    );
  }
}
