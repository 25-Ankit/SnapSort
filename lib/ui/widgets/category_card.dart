// Visual 3-column category tile with a cover thumbnail and live count.

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:snap_index/data/models/screenshot_item.dart';
import 'package:snap_index/data/models/smart_filter.dart';
import 'package:snap_index/state/screenshot_provider.dart';

class CategoryCard extends StatefulWidget {
  const CategoryCard({
    super.key,
    required this.category,
    required this.count,
    required this.cover,
    required this.selected,
    required this.onTap,
    this.thumbnailSize = 300,
  });

  final SmartCategory category;
  final int count;
  final ScreenshotItem? cover;
  final bool selected;
  final VoidCallback onTap;
  final int thumbnailSize;

  @override
  State<CategoryCard> createState() => _CategoryCardState();
}

class _CategoryCardState extends State<CategoryCard> {
  Future<Uint8List?>? _thumbnail;

  @override
  void initState() {
    super.initState();
    _loadThumbnail();
  }

  @override
  void didUpdateWidget(covariant CategoryCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.cover?.assetId != widget.cover?.assetId) {
      _loadThumbnail();
    }
  }

  void _loadThumbnail() {
    final cover = widget.cover;
    if (cover == null) {
      _thumbnail = null;
      return;
    }
    _thumbnail = context.read<ScreenshotProvider>().storage.loadThumbnail(
          cover.assetId,
          size: widget.thumbnailSize,
        );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Material(
      color: widget.selected ? colors.primaryContainer : colors.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: widget.onTap,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(11),
                  child: _buildCover(),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '${widget.category.label} · ${widget.count}',
                maxLines: 2,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: widget.selected
                      ? colors.onPrimaryContainer
                      : colors.onSurface,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCover() {
    final cover = widget.cover;
    if (cover == null) {
      return ColoredBox(
        color: Theme.of(context).colorScheme.surfaceContainerHigh,
        child: Center(
          child: Icon(
            _iconFor(widget.category),
            size: 30,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }

    return FutureBuilder<Uint8List?>(
      future: _thumbnail,
      builder: (context, snapshot) {
        final bytes = snapshot.data;
        if (snapshot.connectionState != ConnectionState.done ||
            bytes == null ||
            bytes.isEmpty) {
          return ColoredBox(
            color: Theme.of(context).colorScheme.surfaceContainerHigh,
            child: Center(
              child: snapshot.connectionState != ConnectionState.done
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Icon(
                      _iconFor(widget.category),
                      size: 30,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
            ),
          );
        }
        return Image.memory(
          bytes,
          fit: BoxFit.cover,
          gaplessPlayback: true,
          filterQuality: FilterQuality.low,
          errorBuilder: (_, __, ___) => Icon(
            _iconFor(widget.category),
            size: 30,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        );
      },
    );
  }

  IconData _iconFor(SmartCategory category) {
    switch (category) {
      case SmartCategory.all:
        return Icons.folder;
      case SmartCategory.receipts:
        return Icons.receipt_long;
      case SmartCategory.codeLinks:
        return Icons.code;
      case SmartCategory.otpsCodes:
        return Icons.pin;
      case SmartCategory.general:
        return Icons.folder_open;
    }
  }
}
