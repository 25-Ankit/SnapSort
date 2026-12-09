import 'package:flutter/material.dart';
import 'package:snap_index/services/update_service.dart';
import 'package:snap_index/state/settings_provider.dart';

/// Constants for the app.
class Constants {
  static const String appVersion = '1.0.0';
}

/// Dialog shown when an update is available, or when the user manually
/// triggers a "Check for updates" action.
Future<void> showUpdateDialog({
  required BuildContext context,
  required UpdateService updateService,
  required SettingsProvider settings,
  required VoidCallback onUpdate,
  required VoidCallback onIgnore,
  required VoidCallback onCancel,
}) async {
  // Check for updates.
  final result = await updateService.checkForUpdates(
    includePrereleases: settings.includeDevBuilds,
  );

  // If there's no newer version or the current tag is ignored, close the dialog.
  if (!context.mounted) return;
  if (result.latestTag == Constants.appVersion ||
      result.isIgnored) {
    Navigator.of(context, rootNavigator: true).maybePop();
    return;
  }

  // Show the update dialog.
  if (!context.mounted) return;
  await showDialog<bool>(
    context: context,
    useRootNavigator: true,
    builder: (_) => _UpdateDialog(
      currentVersion: Constants.appVersion,
      newVersion: result.latestVersion,
      latestTag: result.latestTag,
      isPrerelease: result.isPrerelease,
      isIgnored: result.isIgnored,
      releaseNotes: result.releaseNotes ?? '',
      assetFilename: result.assetFilename ?? '',
      onUpdate: onUpdate,
      onIgnore: onIgnore,
      onCancel: onCancel,
      includeDevBuilds: settings.includeDevBuilds,
      onToggleDevBuilds: () => settings.setIncludeDevBuilds(!settings.includeDevBuilds),
    ),
  );
}

/// A material dialog with update info and three buttons: Update | Ignore | Cancel.
class _UpdateDialog extends StatefulWidget {
  const _UpdateDialog({
    required this.currentVersion,
    required this.newVersion,
    required this.latestTag,
    required this.isPrerelease,
    required this.isIgnored,
    required this.releaseNotes,
    required this.assetFilename,
    required this.onUpdate,
    required this.onIgnore,
    required this.onCancel,
    required this.includeDevBuilds,
    required this.onToggleDevBuilds,
  });

  final String currentVersion;
  final String newVersion;
  final String latestTag;
  final bool isPrerelease;
  final bool isIgnored;
  final String releaseNotes;
  final String assetFilename;
  final VoidCallback onUpdate;
  final VoidCallback onIgnore;
  final VoidCallback onCancel;
  final bool includeDevBuilds;
  final VoidCallback onToggleDevBuilds;

  @override
  State<_UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<_UpdateDialog> {
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hasNewVersion = widget.currentVersion != widget.newVersion;

    return AlertDialog(
      title: Text(
        hasNewVersion
            ? 'Version ${widget.newVersion} available'
            : 'You\'re up to date',
        style: theme.textTheme.titleLarge?.copyWith(
              fontWeight: FontWeight.bold,
              color: hasNewVersion ? theme.colorScheme.primary : theme.colorScheme.secondary,
            ),
      ),
      content: SingleChildScrollView(
        child: ListBody(
          children: [
            if (widget.releaseNotes.isNotEmpty) ...[
              const Text('Release notes:'),
              const SizedBox(height: 4),
              SelectableText(widget.releaseNotes),
              const SizedBox(height: 16),
            ],
            SwitchListTile(
              title: const Text('Include dev builds'),
              value: widget.includeDevBuilds,
              onChanged: (_) => widget.onToggleDevBuilds(),
            ),
            if (widget.assetFilename.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text('Available for: ${widget.assetFilename}'),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () {
            Navigator.of(context).pop(false); // Cancel
          },
          child: const Text('Cancel'),
        ),
        const SizedBox(width: 8),
        ElevatedButton(
          onPressed: widget.onUpdate,
          child: const Text('Update'),
        ),
        const SizedBox(width: 8),
        OutlinedButton(
          onPressed: widget.onIgnore,
          child: const Text('Ignore'),
        ),
      ],
    );
  }
}