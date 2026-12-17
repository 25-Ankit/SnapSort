// Settings: appearance, OCR/indexing, sync, storage/backup, and About.
//
// Everything shown here is persisted by SettingsProvider. Platform-specific
// controls (Windows watched folders, Android voice language) are guarded so
// the screen stays usable on every supported target.

import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:snap_index/core/theme.dart';
import 'package:snap_index/services/storage/windows_folder_adapter.dart';
import 'package:snap_index/services/voice/voice_input_service.dart';
import 'package:snap_index/state/screenshot_provider.dart';
import 'package:snap_index/state/settings_provider.dart';
import 'package:snap_index/ui/screens/duplicates_screen.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, this.voiceInputService});

  /// Injectable for widget tests.
  final VoiceInputService? voiceInputService;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final VoiceInputService _voice;
  final _deviceNameController = TextEditingController();
  Timer? _deviceNameDebounce;
  bool _deviceNameInitialized = false;
  bool _loadingLocales = false;
  bool _statsLoading = true;
  List<VoiceLocale> _locales = const [];
  IndexStats? _stats;

  @override
  void initState() {
    super.initState();
    _voice = widget.voiceInputService ?? VoiceInputService.instance;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_loadStats());
      if (_voice.isSupported) unawaited(_loadLocales());
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_deviceNameInitialized) {
      _deviceNameInitialized = true;
      _deviceNameController.text =
          context.read<SettingsProvider>().customDeviceName;
    }
  }

  @override
  void dispose() {
    _deviceNameDebounce?.cancel();
    _deviceNameController.dispose();
    super.dispose();
  }

  Future<void> _loadStats() async {
    if (!mounted) return;
    setState(() => _statsLoading = true);
    try {
      final stats = await context.read<ScreenshotProvider>().loadIndexStats();
      if (!mounted) return;
      setState(() => _stats = stats);
    } catch (_) {
      // Leave the previous stats visible when storage is unavailable.
    } finally {
      if (mounted) setState(() => _statsLoading = false);
    }
  }

  Future<void> _loadLocales() async {
    if (!_voice.isSupported) return;
    setState(() => _loadingLocales = true);
    final locales = await _voice.availableLocales();
    if (!mounted) return;
    setState(() {
      _locales = locales;
      _loadingLocales = false;
    });
  }

  void _onDeviceNameChanged(String value) {
    _deviceNameDebounce?.cancel();
    _deviceNameDebounce = Timer(const Duration(milliseconds: 350), () {
      if (!mounted) return;
      unawaited(context.read<SettingsProvider>().setCustomDeviceName(value));
    });
  }

  Future<void> _reindex() async {
    final provider = context.read<ScreenshotProvider>();
    final updated = await provider.reindexSmartFolders();
    await _loadStats();
    if (!mounted) return;
    final message = provider.errorMessage ??
        (updated == 0
            ? 'Smart Folders are already up to date.'
            : 'Re-indexed $updated screenshot${updated == 1 ? '' : 's'}.');
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _clearThumbnails() async {
    await context.read<ScreenshotProvider>().clearThumbnailCache();
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('Thumbnail cache cleared.')));
  }

  Future<void> _exportBackup() async {
    final provider = context.read<ScreenshotProvider>();
    String? destination;
    final desktop =
        !kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS);
    if (desktop) {
      try {
        final location = await getSaveLocation(
          suggestedName:
              'snapsort-backup-${DateTime.now().millisecondsSinceEpoch}.db',
          acceptedTypeGroups: const [
            XTypeGroup(label: 'SQLite database', extensions: ['db']),
          ],
        );
        if (location == null) return;
        destination = location.path;
      } catch (_) {
        // Fall back to the Downloads location below.
      }
    }

    final path = await provider.exportDatabaseBackup(
      destinationPath: destination,
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            path == null
                ? 'Could not export the database backup.'
                : 'Backup saved to $path',
          ),
        ),
      );
  }

  Future<void> _openWatchedFolders() async {
    final provider = context.read<ScreenshotProvider>();
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              title: const Text('Windows Watched Folders'),
              content: SizedBox(
                width: 520,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Default: ${WindowsFolderAdapter.defaultScreenshotsFolder()}',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    const SizedBox(height: 8),
                    if (provider.watchedFolders.isEmpty)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 12),
                        child: Text('No extra folders added yet.'),
                      )
                    else
                      ListView(
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        children: provider.watchedFolders
                            .map(
                              (folder) => ListTile(
                                dense: true,
                                leading: const Icon(
                                  Icons.folder_outlined,
                                  size: 20,
                                ),
                                title: Text(
                                  folder,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                trailing: IconButton(
                                  tooltip: 'Stop watching',
                                  icon: const Icon(Icons.close, size: 18),
                                  onPressed: () async {
                                    await provider.removeWatchedFolder(folder);
                                    if (context.mounted) {
                                      setDialogState(() {});
                                    }
                                  },
                                ),
                              ),
                            )
                            .toList(),
                      ),
                  ],
                ),
              ),
              actions: [
                TextButton.icon(
                  onPressed: () async {
                    final path = await getDirectoryPath(
                      confirmButtonText: 'Watch Folder',
                      initialDirectory:
                          WindowsFolderAdapter.defaultScreenshotsFolder(),
                    );
                    if (path == null || path.trim().isEmpty) return;
                    await provider.addWatchedFolder(path);
                    if (context.mounted) setDialogState(() {});
                  },
                  icon: const Icon(Icons.create_new_folder_outlined),
                  label: const Text('Add Folder'),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const Text('Done'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsProvider>();
    const gridChoices = [2, 3, 4, 5];

    return Scaffold(
      key: const Key('settings-screen'),
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          _buildAppearanceSection(settings, gridChoices),
          const SizedBox(height: 12),
          _buildOcrSection(),
          const SizedBox(height: 12),
          _buildSyncSection(settings),
          const SizedBox(height: 12),
          _buildStorageSection(),
          const SizedBox(height: 12),
          const _AboutSection(),
        ],
      ),
    );
  }

  Widget _buildAppearanceSection(
    SettingsProvider settings,
    List<int> gridChoices,
  ) {
    return _SettingsSection(
      icon: Icons.palette_outlined,
      title: 'Appearance & Gallery',
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Theme Mode', style: Theme.of(context).textTheme.labelLarge),
              const SizedBox(height: 8),
              SegmentedButton<ThemeMode>(
                key: const Key('theme-mode-selector'),
                segments: const [
                  ButtonSegment(
                    value: ThemeMode.system,
                    label: Text('System'),
                    icon: Icon(Icons.brightness_auto),
                  ),
                  ButtonSegment(
                    value: ThemeMode.light,
                    label: Text('Light'),
                    icon: Icon(Icons.light_mode_outlined),
                  ),
                  ButtonSegment(
                    value: ThemeMode.dark,
                    label: Text('Dark'),
                    icon: Icon(Icons.dark_mode_outlined),
                  ),
                ],
                selected: {settings.themeMode},
                onSelectionChanged: (selection) {
                  unawaited(settings.setThemeMode(selection.first));
                },
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Accent Color',
                  style: Theme.of(context).textTheme.labelLarge),
              const SizedBox(height: 10),
              _buildAccentSwatches(settings),
            ],
          ),
        ),
        SwitchListTile(
          key: const Key('amoled-pure-black-switch'),
          title: const Text('AMOLED Pure Black'),
          subtitle: const Text(
            'Use true black surfaces and a dark elevated surface ladder in '
            'dark mode.',
          ),
          value: settings.amoledDark,
          onChanged: (value) {
            unawaited(settings.setAmoledDark(value));
          },
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Default Grid Columns',
                  style: Theme.of(context).textTheme.labelLarge),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: gridChoices
                    .map(
                      (columns) => ChoiceChip(
                        key: Key('grid-column-$columns'),
                        label: Text('$columns'),
                        selected: settings.defaultGridColumns == columns,
                        onSelected: (_) {
                          unawaited(settings.setDefaultGridColumns(columns));
                        },
                      ),
                    )
                    .toList(),
              ),
            ],
          ),
        ),
        SwitchListTile(
          key: const Key('pinch-to-zoom-switch'),
          title: const Text('Two-finger pinch-to-zoom'),
          subtitle: const Text('Change gallery density with a pinch gesture.'),
          value: settings.pinchToZoomEnabled,
          onChanged: (value) {
            unawaited(settings.setPinchToZoomEnabled(value));
          },
        ),
        SwitchListTile(
          key: const Key('swipe-drawer-switch'),
          title: const Text('Swipe to open Smart Folders'),
          subtitle: const Text('Swipe right from the gallery edge.'),
          value: settings.swipeDrawerEnabled,
          onChanged: (value) {
            unawaited(settings.setSwipeDrawerEnabled(value));
          },
        ),
      ],
    );
  }

  Widget _buildAccentSwatches(SettingsProvider settings) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      height: 48,
      child: ListView.separated(
        key: const Key('theme-color-picker'),
        scrollDirection: Axis.horizontal,
        itemCount: AppTheme.accents.length,
        separatorBuilder: (_, __) => const SizedBox(width: 10),
        itemBuilder: (context, index) {
          final accent = AppTheme.accents[index];
          final selected = settings.themeColorKey == accent.key;
          final checkColor = accent.swatchColor.computeLuminance() > 0.55
              ? Colors.black
              : Colors.white;
          return Tooltip(
            message: accent.label,
            child: Semantics(
              button: true,
              selected: selected,
              label: accent.label,
              child: InkResponse(
                key: Key('theme-color-${accent.key}'),
                onTap: () {
                  unawaited(settings.setThemeColorKey(accent.key));
                },
                radius: 24,
                child: Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: accent.swatchColor,
                    border: Border.all(
                      color:
                          selected ? scheme.onSurface : scheme.outlineVariant,
                      width: selected ? 3 : 1,
                    ),
                  ),
                  child: selected
                      ? Icon(Icons.check, size: 20, color: checkColor)
                      : null,
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildOcrSection() {
    final stats = _stats;
    return _SettingsSection(
      icon: Icons.document_scanner_outlined,
      title: 'OCR & Indexing',
      children: [
        ListTile(
          key: const Key('index-stats'),
          leading: const Icon(Icons.storage_outlined),
          title: const Text('Index stats'),
          subtitle: _statsLoading && stats == null
              ? const Text('Checking local index...')
              : Text(
                  '${stats?.indexed ?? 0} indexed  •  '
                  '${stats?.pending ?? 0} pending',
                ),
          trailing: stats == null
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : IconButton(
                  tooltip: 'Refresh stats',
                  icon: const Icon(Icons.refresh, size: 20),
                  onPressed: _loadStats,
                ),
        ),
        Consumer<ScreenshotProvider>(
          builder: (context, provider, _) => SwitchListTile(
            key: const Key('auto-index-switch'),
            title: const Text('Auto-index new screenshots'),
            subtitle: const Text(
              'Run OCR automatically in the background when new images appear.',
            ),
            value: context.read<SettingsProvider>().autoIndexNewScreenshots,
            onChanged: (value) {
              unawaited(
                context
                    .read<SettingsProvider>()
                    .setAutoIndexNewScreenshots(value),
              );
            },
          ),
        ),
        Consumer<SettingsProvider>(
          builder: (context, settings, _) => SwitchListTile(
            key: const Key('auto-flag-otp-switch'),
            title: const Text('Auto-flag OTP & verification screenshots'),
            subtitle: const Text(
              'Automatically mark screenshots with 4–6 digit OTP/verification codes as temporary (expires in 24h).',
            ),
            value: settings.autoFlagOtp,
            onChanged: (value) {
              unawaited(settings.setAutoFlagOtp(value));
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
          child: SizedBox(
            width: double.infinity,
            child: FilledButton.tonalIcon(
              key: const Key('reindex-button'),
              onPressed: _reindex,
              icon: const Icon(Icons.auto_fix_high),
              label: const Text('Re-index / Backfill Smart Folders'),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildSyncSection(SettingsProvider settings) {
    final localeItems = <String, String>{
      for (final locale in _locales) locale.id: locale.name,
    };
    final currentLocale = settings.voiceLocaleId;
    if (currentLocale != null && !localeItems.containsKey(currentLocale)) {
      localeItems[currentLocale] = currentLocale;
    }

    return _SettingsSection(
      icon: Icons.sync_alt,
      title: 'Sync & Network',
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: TextField(
            key: const Key('custom-device-name-field'),
            controller: _deviceNameController,
            textInputAction: TextInputAction.done,
            decoration: const InputDecoration(
              labelText: 'Custom Sync Device Name',
              hintText: "e.g. Ankit's Phone",
              helperText:
                  'Shown in /ping, QR payloads, and the Host Mode header.',
              border: OutlineInputBorder(),
            ),
            onChanged: _onDeviceNameChanged,
            onSubmitted: (value) {
              _deviceNameDebounce?.cancel();
              unawaited(settings.setCustomDeviceName(value));
            },
          ),
        ),
        ListTile(
          dense: true,
          leading: const Icon(Icons.badge_outlined),
          title: const Text('Advertised as'),
          subtitle: Text(settings.deviceName),
        ),
        SwitchListTile(
          key: const Key('duplicate-save-prompt-switch'),
          title: const Text('Ask before saving again'),
          subtitle: const Text(
            'Show the "Save again?" confirmation in Remote Sync.',
          ),
          value: settings.duplicateSavePrompt,
          onChanged: (value) {
            unawaited(settings.setDuplicateSavePrompt(value));
          },
        ),
        if (_voice.isSupported)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Voice Search Language',
                  style: Theme.of(context).textTheme.labelLarge,
                ),
                const SizedBox(height: 8),
                if (_loadingLocales)
                  const LinearProgressIndicator()
                else
                  DropdownButtonFormField<String>(
                    key: const Key('voice-locale-picker'),
                    value: currentLocale ?? '',
                    decoration: const InputDecoration(
                      border: OutlineInputBorder(),
                      helperText:
                          'Used for voice search and note dictation on Android.',
                    ),
                    items: [
                      const DropdownMenuItem(
                        value: '',
                        child: Text('System default'),
                      ),
                      ...localeItems.entries.map(
                        (entry) => DropdownMenuItem(
                          value: entry.key,
                          child: Text(
                            entry.value,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ],
                    onChanged: (value) {
                      unawaited(
                        settings.setVoiceLocaleId(
                          value == null || value.isEmpty ? null : value,
                        ),
                      );
                    },
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildStorageSection() {
    return _SettingsSection(
      icon: Icons.folder_outlined,
      title: 'Storage & Backup',
      children: [
        if (!kIsWeb && Platform.isWindows)
          ListTile(
            key: const Key('windows-watched-folders'),
            leading: const Icon(Icons.folder_shared_outlined),
            title: const Text('Watched Folders'),
            subtitle: const Text('Choose extra Windows screenshot folders.'),
            trailing: const Icon(Icons.chevron_right),
            onTap: _openWatchedFolders,
          ),
        ListTile(
          key: const Key('review-duplicates'),
          leading: const Icon(Icons.content_copy_outlined),
          title: const Text('Review Duplicates'),
          subtitle: const Text('Find and remove near-duplicate screenshots.'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () {
            Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const DuplicatesScreen()),
            );
          },
        ),
        ListTile(
          key: const Key('clear-thumbnail-cache'),
          leading: const Icon(Icons.cleaning_services_outlined),
          title: const Text('Clear Thumbnail Cache'),
          subtitle: const Text('Re-decode gallery thumbnails from disk.'),
          onTap: _clearThumbnails,
        ),
        ListTile(
          key: const Key('export-db-backup'),
          leading: const Icon(Icons.download_outlined),
          title: const Text('Export Database Backup'),
          subtitle: const Text(
            'Copy the local SQLite database to Downloads or a chosen folder.',
          ),
          onTap: _exportBackup,
        ),
      ],
    );
  }
}

class _SettingsSection extends StatelessWidget {
  const _SettingsSection({
    required this.icon,
    required this.title,
    required this.children,
  });

  final IconData icon;
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
            child: Row(
              children: [
                Icon(icon, size: 20),
                const SizedBox(width: 8),
                Text(
                  title,
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                ),
              ],
            ),
          ),
          ...children,
          const SizedBox(height: 4),
        ],
      ),
    );
  }
}

class _AboutSection extends StatelessWidget {
  const _AboutSection();

  @override
  Widget build(BuildContext context) {
    return const _SettingsSection(
      icon: Icons.info_outline,
      title: 'About',
      children: [
        ListTile(
          title: Text('SnapSort v1.0.0'),
          subtitle: Text('Built by Ankit Mishra'),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Text(
            '100% offline, local-only storage. Your screenshots never leave '
            'this device unless you explicitly use local Wi-Fi sync.',
          ),
        ),
      ],
    );
  }
}
