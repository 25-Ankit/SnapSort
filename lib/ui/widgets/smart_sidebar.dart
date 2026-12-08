// Responsive Smart Folders sidebar / drawer.
// Wide screens (>= 800): Persistent left sidebar alongside search bar + grid.
// Compact screens (< 800): Navigation Drawer with full Smart Folders list.

import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:snap_index/data/models/smart_filter.dart';
import 'package:snap_index/services/storage/windows_folder_adapter.dart';
import 'package:snap_index/state/screenshot_provider.dart';
import 'package:snap_index/ui/screens/categories_screen.dart';
import 'package:snap_index/ui/screens/settings_screen.dart';
import 'package:snap_index/ui/widgets/category_card.dart';

class SmartSidebar extends StatelessWidget {
  const SmartSidebar({super.key});

  @override
  Widget build(BuildContext context) {
    return Consumer<ScreenshotProvider>(
      builder: (context, provider, _) {
        final isWide = MediaQuery.of(context).size.width >= 800;

        if (isWide) {
          return SizedBox(
            width: 280,
            child: _SidebarContent(provider: provider),
          );
        } else {
          return _DrawerContent(provider: provider);
        }
      },
    );
  }
}

class _SidebarContent extends StatefulWidget {
  const _SidebarContent({
    required this.provider,
    this.closeOnSelect = false,
  });

  final ScreenshotProvider provider;

  /// Drawers close after a filter is picked; persistent sidebars stay open.
  final bool closeOnSelect;

  @override
  State<_SidebarContent> createState() => _SidebarContentState();
}

class _SidebarContentState extends State<_SidebarContent> {
  static const int _collapsedAppCount = 10;

  /// Local UI state so expanding source apps never mutates the active filter.
  bool _showAllApps = false;

  ScreenshotProvider get provider => widget.provider;

  /// Applies a filter and closes the drawer on compact screens when needed.
  void _select(VoidCallback action) {
    action();
    if (widget.closeOnSelect) {
      Navigator.of(context).maybePop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 8, 0),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Smart Folders',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                IconButton(
                  key: const Key('sidebar-settings-button'),
                  tooltip: 'Settings',
                  icon: const Icon(Icons.settings_outlined, size: 20),
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const SettingsScreen(),
                    ),
                  ),
                ),
              ],
            ),
          ),

          // Smart Categories section
          _buildCategorySection(context, provider),

          const Divider(height: 20, thickness: 1, indent: 16, endIndent: 16),

          // Device Types section
          _buildDeviceTypeSection(context, provider),

          const Divider(height: 20, thickness: 1, indent: 16, endIndent: 16),

          // Source Apps section
          _buildSourceAppsSection(context, provider),

          if (!kIsWeb && Platform.isWindows) ...[
            const Divider(height: 20, thickness: 1, indent: 16, endIndent: 16),
            _buildWatchedFoldersSection(context, provider),
          ],

          const Divider(height: 20, thickness: 1, indent: 16, endIndent: 16),

          // Has Links toggle
          _buildHasLinksTile(context, provider),
          const SizedBox(height: 8),
        ],
      ),
    );
  }

  Widget _buildCategorySection(
      BuildContext context, ScreenshotProvider provider) {
    final filter = provider.smartFilter;
    final counts = provider.smartCategoryCounts;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 8, 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'Categories',
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                ),
              ),
              IconButton(
                key: const Key('open-categories-grid'),
                tooltip: 'Expand category grid',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.open_in_full, size: 18),
                onPressed: () {
                  final navigator = Navigator.of(context);
                  if (widget.closeOnSelect) navigator.pop();
                  navigator.push(
                    MaterialPageRoute(
                      builder: (_) => const CategoriesScreen(),
                    ),
                  );
                },
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
          child: LayoutBuilder(
            builder: (context, constraints) {
              const spacing = 8.0;
              const aspectRatio = 0.9;
              final cardWidth =
                  (constraints.maxWidth - spacing * 2) / 3;
              return Wrap(
                spacing: spacing,
                runSpacing: spacing,
                children: [
                  for (final cat in SmartCategory.filterableValues)
                    SizedBox(
                      width: cardWidth,
                      height: cardWidth / aspectRatio,
                      child: CategoryCard(
                        key: ValueKey('sidebar-category-${cat.name}'),
                        category: cat,
                        count: cat == SmartCategory.all
                            ? counts.values.fold(0, (a, b) => a + b)
                            : counts[cat.dbValue] ?? 0,
                        cover:
                            provider.categoryCovers[cat.dbValue ?? 'All'],
                        selected: filter.smartCategory == cat,
                        thumbnailSize: 160,
                        onTap: () =>
                            _select(() => provider.setSmartCategory(cat)),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildDeviceTypeSection(
      BuildContext context, ScreenshotProvider provider) {
    final filter = provider.smartFilter;
    final counts = provider.deviceTypeCounts;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Text(
            'Device',
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
          ),
        ),
        ...DeviceType.filterableValues.map((dt) {
          final isSelected = filter.deviceType == dt;
          final count = dt == DeviceType.all
              ? counts.values.fold(0, (a, b) => a + b)
              : counts[dt.dbValue] ?? 0;
          return _SidebarTile(
            icon: _deviceIcon(dt),
            label: dt.label,
            count: count,
            selected: isSelected,
            onTap: () => _select(() => provider.setDeviceType(dt)),
          );
        }),
      ],
    );
  }

  Widget _buildSourceAppsSection(
      BuildContext context, ScreenshotProvider provider) {
    final filter = provider.smartFilter;
    final apps = provider.sourceAppCounts;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Text(
            'Source Apps',
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
          ),
        ),
        _SidebarTile(
          icon: Icons.apps,
          label: 'All Apps',
          count: apps.fold(0, (a, b) => a + b.count),
          selected: filter.sourceApp.isAll,
          onTap: () =>
              _select(() => provider.setSourceApp(SourceAppFilter.all)),
        ),
        ...(_showAllApps ? apps : apps.take(_collapsedAppCount)).map(
          (app) => _SidebarTile(
            icon: _appIcon(app.app),
            label: app.app,
            count: app.count,
            selected: filter.sourceApp.value == app.app,
            onTap: () => _select(
              () => provider.setSourceApp(
                SourceAppFilter.app(app.app, app.count),
              ),
            ),
          ),
        ),
        if (apps.length > _collapsedAppCount)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            child: TextButton.icon(
              key: const Key('source-apps-toggle'),
              onPressed: () => setState(() => _showAllApps = !_showAllApps),
              icon: Icon(
                _showAllApps ? Icons.expand_less : Icons.expand_more,
                size: 18,
              ),
              label: Text(
                _showAllApps
                    ? 'Show less'
                    : '+${apps.length - _collapsedAppCount} more',
              ),
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                textStyle: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          ),
      ],
    );
  }

  Future<void> _pickWatchedFolder(ScreenshotProvider provider) async {
    final path = await getDirectoryPath(
      confirmButtonText: 'Watch Folder',
      initialDirectory: WindowsFolderAdapter.defaultScreenshotsFolder(),
    );
    if (path == null || path.trim().isEmpty) return;
    await provider.addWatchedFolder(path);
  }

  Widget _buildWatchedFoldersSection(
    BuildContext context,
    ScreenshotProvider provider,
  ) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 8, 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'Watched Folders',
                  style: theme.textTheme.labelSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              IconButton(
                key: const Key('add-watched-folder'),
                tooltip: 'Add watched folder',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.create_new_folder_outlined, size: 18),
                onPressed: () => _pickWatchedFolder(provider),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          child: Text(
            WindowsFolderAdapter.defaultScreenshotsFolder(),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        ...provider.watchedFolders.map(
          (folder) => ListTile(
            dense: true,
            visualDensity: VisualDensity.compact,
            contentPadding: const EdgeInsets.only(left: 16, right: 4),
            leading: const Icon(Icons.folder_outlined, size: 18),
            title: Text(
              folder,
              style: theme.textTheme.bodySmall,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: IconButton(
              key: ValueKey('remove-watched-folder-$folder'),
              tooltip: 'Stop watching folder',
              icon: const Icon(Icons.close, size: 16),
              onPressed: () => provider.removeWatchedFolder(folder),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(left: 8, bottom: 4),
          child: TextButton.icon(
            key: const Key('add-watched-folder-button'),
            onPressed: () => _pickWatchedFolder(provider),
            icon: const Icon(Icons.add, size: 16),
            label: const Text('Add Folder'),
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              textStyle: theme.textTheme.bodySmall,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildHasLinksTile(BuildContext context, ScreenshotProvider provider) {
    final filter = provider.smartFilter;

    return _SidebarTile(
      icon: Icons.link,
      label: 'Has Links',
      count: 0, // Would need a separate query for this
      selected: filter.hasLinks,
      onTap: () => _select(() => provider.setHasLinks(!filter.hasLinks)),
      trailing: filter.hasLinks
          ? Icon(Icons.check,
              color: Theme.of(context).colorScheme.primary, size: 18)
          : null,
    );
  }

  IconData _deviceIcon(DeviceType dt) {
    switch (dt) {
      case DeviceType.all:
        return Icons.devices;
      case DeviceType.mobile:
        return Icons.phone_android;
      case DeviceType.desktop:
        return Icons.desktop_windows;
      case DeviceType.square:
        return Icons.aspect_ratio;
    }
  }

  IconData _appIcon(String app) {
    final lower = app.toLowerCase();
    if (lower.contains('chrome')) return Icons.web;
    if (lower.contains('whatsapp')) return Icons.chat;
    if (lower.contains('instagram')) return Icons.camera_alt;
    if (lower.contains('youtube')) return Icons.play_circle;
    if (lower.contains('telegram')) return Icons.send;
    if (lower.contains('payment') ||
        lower.contains('gpay') ||
        lower.contains('phonepe') ||
        lower.contains('paytm')) return Icons.payment;
    if (lower.contains('facebook')) return Icons.facebook;
    if (lower.contains('twitter') || lower.contains('x')) {
      return Icons.alternate_email;
    }
    if (lower.contains('gmail') || lower.contains('mail')) return Icons.email;
    if (lower.contains('maps')) return Icons.map;
    if (lower.contains('settings')) return Icons.settings;
    return Icons.apps;
  }
}

class _DrawerContent extends StatelessWidget {
  const _DrawerContent({required this.provider});
  final ScreenshotProvider provider;

  @override
  Widget build(BuildContext context) {
    return Drawer(
      child: Column(
        children: [
          // Drawer header with close button (kept clear of the status bar).
          SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Smart Folders',
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  IconButton(
                    key: const Key('drawer-settings-button'),
                    tooltip: 'Settings',
                    icon: const Icon(Icons.settings_outlined),
                    onPressed: () {
                      Navigator.pop(context);
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => const SettingsScreen(),
                        ),
                      );
                    },
                  ),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
            ),
          ),
          const Divider(height: 1),
          // Scrollable content: bottom SafeArea plus extra padding keeps the
          // Has Links tile above Android's gesture/navigation bar.
          Expanded(
            child: SafeArea(
              top: false,
              bottom: true,
              child: ClipRect(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.only(top: 8, bottom: 24),
                  child: _SidebarContent(
                    provider: provider,
                    closeOnSelect: true,
                  ),
                ),
              ),
            ),
          ),
          // Clear filters button at bottom
          if (provider.smartFilter.hasActiveFilters)
            SafeArea(
              top: false,
              bottom: true,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    icon: const Icon(Icons.clear_all),
                    label: const Text('Clear All Filters'),
                    onPressed: () {
                      provider.clearFilters();
                      Navigator.pop(context);
                    },
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _SidebarTile extends StatelessWidget {
  const _SidebarTile({
    required this.icon,
    required this.label,
    required this.count,
    required this.selected,
    required this.onTap,
    this.trailing,
  });

  final IconData icon;
  final String label;
  final int count;
  final bool selected;
  final VoidCallback onTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Material(
      color: selected ? colorScheme.primaryContainer : Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              Icon(
                icon,
                size: 20,
                color: selected
                    ? colorScheme.onPrimaryContainer
                    : colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  label,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: selected
                        ? colorScheme.onPrimaryContainer
                        : colorScheme.onSurface,
                    fontWeight: selected ? FontWeight.w500 : FontWeight.w400,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (count > 0)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: selected
                        ? colorScheme.primary
                        : colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    '$count',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: selected
                          ? colorScheme.onPrimary
                          : colorScheme.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              if (trailing != null) ...[
                const SizedBox(width: 8),
                trailing!,
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Quick filter chips for compact screens (under search bar)
class SmartFilterChips extends StatelessWidget {
  const SmartFilterChips({super.key});

  @override
  Widget build(BuildContext context) {
    return Consumer<ScreenshotProvider>(
      builder: (context, provider, _) {
        final filter = provider.smartFilter;
        final chips = <Widget>[];

        // Category chip
        if (filter.smartCategory != SmartCategory.all) {
          chips.add(_FilterChip(
            label: filter.smartCategory.label,
            onDeleted: () => provider.setSmartCategory(SmartCategory.all),
          ));
        }

        // Device type chip
        if (filter.deviceType != DeviceType.all) {
          chips.add(_FilterChip(
            label: filter.deviceType.label,
            onDeleted: () => provider.setDeviceType(DeviceType.all),
          ));
        }

        // Source app chip
        if (!filter.sourceApp.isAll) {
          chips.add(_FilterChip(
            label: filter.sourceApp.shortLabel,
            onDeleted: () => provider.setSourceApp(SourceAppFilter.all),
          ));
        }

        // Has links chip
        if (filter.hasLinks) {
          chips.add(_FilterChip(
            label: 'Has Links',
            onDeleted: () => provider.setHasLinks(false),
          ));
        }

        if (chips.isEmpty) return const SizedBox.shrink();

        return SizedBox(
          height: 40,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: Row(
              children: chips
                  .map((c) => Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: c,
                      ))
                  .toList(),
            ),
          ),
        );
      },
    );
  }
}

class _FilterChip extends StatelessWidget {
  const _FilterChip({required this.label, required this.onDeleted});
  final String label;
  final VoidCallback onDeleted;

  @override
  Widget build(BuildContext context) {
    return InputChip(
      label: Text(label),
      onDeleted: onDeleted,
      deleteIcon: const Icon(Icons.close, size: 16),
      visualDensity: VisualDensity.compact,
    );
  }
}

/// Opens the smart folders drawer on compact screens
class SmartFoldersDrawerButton extends StatelessWidget {
  const SmartFoldersDrawerButton({super.key});

  @override
  Widget build(BuildContext context) {
    return IconButton(
      icon: const Icon(Icons.filter_list),
      tooltip: 'Smart Folders',
      onPressed: () {
        Scaffold.of(context).openDrawer();
      },
    );
  }
}
