// Review Duplicates screen: clusters near-duplicate screenshots by dHash,
// shows side-by-side comparison with file sizes, protects best copy by default.

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:snap_index/data/database_service.dart';
import 'package:snap_index/data/models/screenshot_item.dart';
import 'package:snap_index/services/image_analysis/image_analyzer.dart';
import 'package:snap_index/state/screenshot_provider.dart';

class DuplicatesScreen extends StatefulWidget {
  const DuplicatesScreen({super.key});

  @override
  State<DuplicatesScreen> createState() => _DuplicatesScreenState();
}

class _DuplicatesScreenState extends State<DuplicatesScreen> {
  List<_DuplicateCluster> _clusters = [];
  bool _loading = true;
  bool _computingDhash = false;
  int _dhashProcessed = 0;
  int _dhashTotal = 0;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_loadDuplicates());
  }

  Future<void> _loadDuplicates() async {
    setState(() {
      _loading = true;
      _computingDhash = false;
      _error = null;
    });

    try {
      final db = DatabaseService.instance;
      final allItems = await db.getAllScreenshots();

      // Compute and persist missing dhash values so duplicates are detected
      // immediately, even for screenshots indexed before Stage 2 ran.
      final missingDhash = allItems.where((item) {
        final d = item.dhash;
        return d == null || d.isEmpty;
      }).toList();

      if (missingDhash.isNotEmpty && mounted) {
        setState(() {
          _computingDhash = true;
          _dhashProcessed = 0;
          _dhashTotal = missingDhash.length;
        });
        final provider = context.read<ScreenshotProvider>();
        final updates = <ScreenshotItem>[];
        for (int i = 0; i < missingDhash.length; i++) {
          if (!mounted) break;
          final item = missingDhash[i];
          String dhash = '';
          try {
            final bytes = await provider.storage.loadFileBytes(item.assetId);
            if (bytes != null && bytes.isNotEmpty) {
              final analysis = await ImageAnalyzer.analyzeBytes(bytes);
              dhash = analysis.dhash;
            }
          } catch (_) {
            dhash = '';
          }
          if (dhash.isNotEmpty) {
            updates.add(item.copyWith(dhash: dhash));
          }
          if (!mounted) break;
          setState(() => _dhashProcessed = i + 1);
        }
        if (updates.isNotEmpty && mounted) {
          await db.upsertScreenshots(updates);
        }
        if (!mounted) return;
        // Refresh items so persisted dhash values are reflected.
        final refreshed = await db.getAllScreenshots();
        if (!mounted) return;
        setState(() {
          _computingDhash = false;
        });
        _buildAndSetClusters(refreshed);
        return;
      }

      _buildAndSetClusters(allItems);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Failed to load duplicates: $e';
        _loading = false;
        _computingDhash = false;
      });
    }
  }

  void _buildAndSetClusters(List<ScreenshotItem> allItems) {
    // Build assetId -> dhash map
    final assetIdToDhash = <String, String>{};
    for (final item in allItems) {
      if (item.dhash != null && item.dhash!.isNotEmpty) {
        assetIdToDhash[item.assetId] = item.dhash!;
      }
    }

    // Find clusters using hamming distance <= 6
    final clusters = findDuplicateClusters(assetIdToDhash, maxDistance: 6);

    // Convert to UI model with full items
    final uiClusters = <_DuplicateCluster>[];
    for (final cluster in clusters) {
      final items = <ScreenshotItem>[];
      for (final assetId in cluster) {
        final item = allItems.firstWhere((i) => i.assetId == assetId);
        items.add(item);
      }
      // Sort by resolution (descending) so best quality is first
      items.sort((a, b) {
        final areaA = a.width * a.height;
        final areaB = b.width * b.height;
        return areaB.compareTo(areaA);
      });
      uiClusters.add(_DuplicateCluster(items: items));
    }

    if (!mounted) return;
    setState(() {
      _clusters = uiClusters;
      _loading = false;
      _computingDhash = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Review Duplicates'),
        actions: [
          if (!_loading && _clusters.isNotEmpty)
            TextButton.icon(
              key: const Key('delete-all-duplicates-button'),
              icon: const Icon(Icons.delete_sweep),
              label: const Text('Delete Selected'),
              onPressed: _deleteSelected,
              style: TextButton.styleFrom(
                foregroundColor: Theme.of(context).colorScheme.error,
              ),
            ),
        ],
      ),
      body: _computingDhash
          ? Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const SizedBox(
                    width: 40,
                    height: 40,
                    child: CircularProgressIndicator(strokeWidth: 3),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'Computing duplicate hashes '
                        '($_dhashProcessed / $_dhashTotal)...',
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                ],
              ),
            )
          : _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(_error!),
                      const SizedBox(height: 16),
                      FilledButton(
                        onPressed: _loadDuplicates,
                        child: const Text('Retry'),
                      ),
                    ],
                  ),
                )
              : _clusters.isEmpty
                  ? const Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.check_circle_outline, size: 64, color: Colors.green),
                          SizedBox(height: 16),
                          Text('No duplicates found',
                              style: TextStyle(fontSize: 18)),
                          SizedBox(height: 8),
                          Text('Your screenshots are all unique!'),
                        ],
                      ),
                    )
                  : RefreshIndicator(
                      onRefresh: _loadDuplicates,
                      child: ListView.builder(
                        padding: const EdgeInsets.all(16),
                        itemCount: _clusters.length,
                        itemBuilder: (context, index) {
                          return _DuplicateClusterCard(
                            key: ValueKey('cluster-$index'),
                            cluster: _clusters[index],
                            clusterIndex: index + 1,
                            totalClusters: _clusters.length,
                          );
                        },
                      ),
                    ),
    );
  }

  Future<void> _deleteSelected() async {
    final provider = context.read<ScreenshotProvider>();
    final toDelete = <String>[];

    for (final cluster in _clusters) {
      // Skip the first (best) item in each cluster
      for (var i = 1; i < cluster.items.length; i++) {
        if (cluster.selectedIndices.contains(i)) {
          toDelete.add(cluster.items[i].assetId);
        }
      }
    }

    if (toDelete.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No duplicates selected for deletion')),
      );
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete Duplicates?'),
        content: Text(
            'Permanently delete ${toDelete.length} duplicate screenshot(s) from device and database?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
            ),
            child: const Text('Delete'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    int deleted = 0;
    for (final assetId in toDelete) {
      final success = await provider.deleteScreenshot(assetId);
      if (success) deleted++;
    }

    if (!mounted) return;
    unawaited(_loadDuplicates());
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Deleted $deleted duplicate(s)')),
    );
  }
}

class _DuplicateCluster {
  _DuplicateCluster({required this.items}) {
    selectedIndices = <int>{};
    // Select all but the first (best) by default
    for (var i = 1; i < items.length; i++) {
      selectedIndices.add(i);
    }
  }

  final List<ScreenshotItem> items;
  late Set<int> selectedIndices;

  int get totalCount => items.length;
}

class _DuplicateClusterCard extends StatefulWidget {
  const _DuplicateClusterCard({
    required this.cluster,
    required this.clusterIndex,
    required this.totalClusters,
    super.key,
  });

  final _DuplicateCluster cluster;
  final int clusterIndex;
  final int totalClusters;

  @override
  State<_DuplicateClusterCard> createState() => _DuplicateClusterCardState();
}

class _DuplicateClusterCardState extends State<_DuplicateClusterCard> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final cluster = widget.cluster;
    final theme = Theme.of(context);

    return Card(
      margin: const EdgeInsets.only(bottom: 16),
      child: Column(
        children: [
          // Cluster header
          ListTile(
            leading: CircleAvatar(
              backgroundColor: theme.colorScheme.primaryContainer,
              child: Text(
                '${widget.clusterIndex}',
                style: TextStyle(
                  color: theme.colorScheme.onPrimaryContainer,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            title: Text('Cluster ${widget.clusterIndex} / ${widget.totalClusters}'),
            subtitle: Text('${cluster.totalCount} similar screenshots'),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('${cluster.selectedIndices.length} selected'),
                IconButton(
                  icon: Icon(_expanded ? Icons.expand_less : Icons.expand_more),
                  onPressed: () => setState(() => _expanded = !_expanded),
                ),
              ],
            ),
            onTap: () => setState(() => _expanded = !_expanded),
          ),

          // Expanded comparison view
          AnimatedCrossFade(
            firstChild: const SizedBox.shrink(),
            secondChild: _buildComparisonView(cluster),
            crossFadeState: _expanded
                ? CrossFadeState.showSecond
                : CrossFadeState.showFirst,
            duration: const Duration(milliseconds: 200),
          ),
        ],
      ),
    );
  }

  Widget _buildComparisonView(_DuplicateCluster cluster) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: Column(
        children: [
          // Table header
          Container(
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(8)),
            ),
            child: const Row(
              children: [
                Expanded(flex: 3, child: Text('Screenshot', style: TextStyle(fontWeight: FontWeight.w600))),
                Expanded(flex: 2, child: Text('Resolution', style: TextStyle(fontWeight: FontWeight.w600), textAlign: TextAlign.center)),
                Expanded(flex: 1, child: Text('Size', style: TextStyle(fontWeight: FontWeight.w600), textAlign: TextAlign.center)),
                Expanded(flex: 1, child: Text('Created', style: TextStyle(fontWeight: FontWeight.w600), textAlign: TextAlign.center)),
                SizedBox(width: 48), // checkbox area
              ],
            ),
          ),
          // Rows
          ...cluster.items.asMap().entries.map((entry) {
            final index = entry.key;
            final item = entry.value;
            final isBest = index == 0;
            final isSelected = cluster.selectedIndices.contains(index);

            return _DuplicateItemRow(
              item: item,
              index: index,
              isBest: isBest,
              isSelected: isSelected,
              onSelectionChanged: (selected) {
                setState(() {
                  if (selected) {
                    cluster.selectedIndices.add(index);
                  } else {
                    cluster.selectedIndices.remove(index);
                  }
                  // Always protect the best copy
                  if (isBest) {
                    cluster.selectedIndices.remove(0);
                  }
                });
              },
            );
          }),
        ],
      ),
    );
  }
}

class _DuplicateItemRow extends StatelessWidget {
  const _DuplicateItemRow({
    required this.item,
    required this.index,
    required this.isBest,
    required this.isSelected,
    required this.onSelectionChanged,
  });

  final ScreenshotItem item;
  final int index;
  final bool isBest;
  final bool isSelected;
  final ValueChanged<bool> onSelectionChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final fileSize = _formatFileSize(item.width * item.height * 4); // approximate
    final created = DateTime.fromMillisecondsSinceEpoch(item.createdAt);

    return Container(
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
      decoration: BoxDecoration(
        color: isBest
            ? theme.colorScheme.primaryContainer.withOpacity(0.3)
            : theme.colorScheme.surface,
        border: Border(
          bottom: BorderSide(color: theme.dividerColor.withOpacity(0.3)),
        ),
      ),
      child: Row(
        children: [
          // Thumbnail + badge
          Expanded(
            flex: 3,
            child: Row(
              children: [
                SizedBox(
                  width: 60,
                  height: 45,
                  child: _StoredThumbnail(assetId: item.assetId),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (isBest)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: Colors.green,
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: const Text(
                            'BEST',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        )
                      else
                        const SizedBox(height: 20),
                      Text(
                        'Item ${index + 1}',
                        style: theme.textTheme.bodySmall,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          // Resolution
          Expanded(
            flex: 2,
            child: Text(
              '${item.width}×${item.height}',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall,
            ),
          ),
          // File size (approximate)
          Expanded(
            flex: 1,
            child: Text(
              fileSize,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall,
            ),
          ),
          // Created date
          Expanded(
            flex: 1,
            child: Text(
              '${created.day}/${created.month}/${created.year}',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall,
            ),
          ),
          // Checkbox (disabled for best)
          SizedBox(
            width: 48,
            child: Checkbox(
              value: isSelected,
              onChanged: isBest ? null : (v) => onSelectionChanged(v ?? false),
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
          ),
        ],
      ),
    );
  }

  String _formatFileSize(int bytes) {
    if (bytes < 1024) return '${bytes}B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)}KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)}MB';
  }
}

class _StoredThumbnail extends StatefulWidget {
  final String assetId;
  const _StoredThumbnail({required this.assetId});

  @override
  State<_StoredThumbnail> createState() => _StoredThumbnailState();
}

class _StoredThumbnailState extends State<_StoredThumbnail> {
  late Future<Uint8List?> _future;

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  Future<Uint8List?> _load() {
    return context.read<ScreenshotProvider>().storage.loadThumbnail(
      widget.assetId,
      size: 120,
    );
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Uint8List?>(
      future: _future,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return Container(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            child: const Center(child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))),
          );
        }
        final bytes = snapshot.data;
        if (bytes == null || bytes.isEmpty) {
          return Container(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            child: Icon(Icons.broken_image_outlined, color: Theme.of(context).colorScheme.onSurfaceVariant, size: 24),
          );
        }
        return ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: Image.memory(bytes, fit: BoxFit.cover, width: 60, height: 45),
        );
      },
    );
  }
}