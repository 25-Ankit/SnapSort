// Contextual empty state (no screenshots / no search hits).

import 'package:flutter/material.dart';

enum EmptyStateType {
  noScreenshots,
  noSearchResults,
  noScreenshotsAlbum,
}

class EmptyState extends StatelessWidget {
  final EmptyStateType type;
  final String? searchQuery;
  final VoidCallback? onRefresh;
  final VoidCallback? onClearFilters;

  const EmptyState({
    super.key,
    required this.type,
    this.searchQuery,
    this.onRefresh,
    this.onClearFilters,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    IconData icon;
    String title;
    String subtitle;

    switch (type) {
      case EmptyStateType.noScreenshots:
        icon = Icons.photo_library_outlined;
        title = 'No Screenshots Found';
        subtitle =
            'Take a screenshot (or add images to your Screenshots folder) to get started. SnapSort will automatically index it.';
        break;
      case EmptyStateType.noScreenshotsAlbum:
        icon = Icons.folder_open_outlined;
        title = 'Screenshots Album Not Found';
        subtitle = 'Could not locate the Screenshots album on your device.';
        break;
      case EmptyStateType.noSearchResults:
        icon = Icons.search_off_outlined;
        title = 'No Results';
        final hasQuery = searchQuery != null && searchQuery!.isNotEmpty;
        subtitle = hasQuery
            ? 'No screenshots match "$searchQuery"'
            : 'Try a different search term or filter.';
        break;
    }

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 64,
              color: colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: 16),
            Text(
              title,
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              subtitle,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
              textAlign: TextAlign.center,
            ),
            if (onClearFilters != null) ...[
              const SizedBox(height: 24),
              FilledButton.icon(
                onPressed: onClearFilters,
                icon: const Icon(Icons.clear_all),
                label: const Text('Clear Filters'),
              ),
            ],
            if (onRefresh != null) ...[
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: onRefresh,
                icon: const Icon(Icons.refresh),
                label: const Text('Refresh'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
