// Clean permission prompt + "Open Settings" fallback.

import 'package:flutter/material.dart';
import 'package:snap_index/services/storage/screenshot_storage.dart';

class PermissionView extends StatelessWidget {
  final StoragePermissionStatus state;
  final VoidCallback onRetry;
  final Future<void> Function()? onOpenSettings;

  /// Optional copy overrides for tabs with different permission scopes.
  final String? title;
  final String? message;

  const PermissionView({
    super.key,
    required this.state,
    required this.onRetry,
    this.onOpenSettings,
    this.title,
    this.message,
  });

  @override
  Widget build(BuildContext context) {
    // notDetermined -> we can request. denied/restricted -> likely permanent,
    // so guide the user to Settings.
    final needsSettings = state == StoragePermissionStatus.denied ||
        state == StoragePermissionStatus.restricted;

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              needsSettings ? Icons.lock_outline : Icons.photo_library_outlined,
              size: 64,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: 16),
            Text(
              title ??
                  (needsSettings
                      ? 'Gallery Access Required'
                      : 'Permission Needed'),
              style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              message ??
                  (needsSettings
                      ? 'Please enable gallery access in Settings to let SnapSort index your screenshots.'
                      : 'SnapSort needs access to your screenshots to make them searchable.'),
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: needsSettings
                  ? () async {
                      await onOpenSettings?.call();
                      onRetry();
                    }
                  : onRetry,
              icon: Icon(needsSettings ? Icons.settings : Icons.refresh),
              label: Text(needsSettings ? 'Open Settings' : 'Grant Permission'),
            ),
          ],
        ),
      ),
    );
  }
}
