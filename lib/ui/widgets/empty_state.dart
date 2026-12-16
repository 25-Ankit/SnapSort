// Contextual empty state (no screenshots / no search hits).
//
// Supports an optional "Did you mean?" suggestion chip that re-runs the
// corrected query when tapped.

import 'package:flutter/material.dart';

enum EmptyStateType {
  noScreenshots,
  noSearchResults,
  noScreenshotsAlbum,
}

class EmptyState extends StatelessWidget {
  final EmptyStateType type;
  final String? searchQuery;
  final String? didYouMean;
  final VoidCallback? onDidYouMean;
  final VoidCallback? onRefresh;
  final VoidCallback? onClearFilters;

  const EmptyState({
    super.key,
    required this.type,
    this.searchQuery,
    this.didYouMean,
    this.onDidYouMean,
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

    final actions = <Widget>[];
    if (onClearFilters != null) {
      actions.add(
        FilledButton.icon(
          onPressed: onClearFilters,
          icon: const Icon(Icons.clear_all),
          label: const Text('Clear Filters'),
        ),
      );
    }
    if (onRefresh != null) {
      actions.add(
        OutlinedButton.icon(
          onPressed: onRefresh,
          icon: const Icon(Icons.refresh),
          label: const Text('Refresh'),
        ),
      );
    }
    if (didYouMean != null && onDidYouMean != null) {
      actions.add(
        ActionChip(
          label: Text('Did you mean: $didYouMean?'),
          onPressed: onDidYouMean,
          backgroundColor: colorScheme.primaryContainer,
          labelStyle: TextStyle(
            color: colorScheme.onPrimaryContainer,
            fontWeight: FontWeight.w500,
          ),
        ),
      );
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
            if (actions.isNotEmpty) ...[
              const SizedBox(height: 24),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: actions,
              ),
            ],
          ],
        ),
      ),
    );
  }
}
