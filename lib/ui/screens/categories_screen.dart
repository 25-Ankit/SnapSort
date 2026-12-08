// Full-screen Categories browser: a 3-column grid of visual cover cards.
// Pull-to-refresh re-runs the incremental indexing pass, then reloads covers.

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:snap_index/data/models/screenshot_item.dart';
import 'package:snap_index/data/models/smart_filter.dart';
import 'package:snap_index/state/screenshot_provider.dart';
import 'package:snap_index/ui/widgets/category_card.dart';

class CategoriesScreen extends StatefulWidget {
  const CategoriesScreen({super.key});

  @override
  State<CategoriesScreen> createState() => _CategoriesScreenState();
}

class _CategoriesScreenState extends State<CategoriesScreen> {
  Future<Map<String, ScreenshotItem>>? _covers;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _covers ??= context.read<ScreenshotProvider>().loadCategoryCovers();
  }

  Future<void> _refresh() async {
    final provider = context.read<ScreenshotProvider>();
    await provider.refresh();
    if (!mounted) return;
    setState(() {
      _covers = provider.loadCategoryCovers();
    });
  }

  Future<void> _selectCategory(SmartCategory category) async {
    final provider = context.read<ScreenshotProvider>();
    await provider.setSmartCategory(category);
    if (mounted) Navigator.of(context).maybePop();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Categories')),
      body: Consumer<ScreenshotProvider>(
        builder: (context, provider, _) {
          return RefreshIndicator(
            onRefresh: _refresh,
            child: FutureBuilder<Map<String, ScreenshotItem>>(
              future: _covers,
              builder: (context, snapshot) {
                final covers = snapshot.data ?? const <String, ScreenshotItem>{};
                final counts = provider.smartCategoryCounts;
                final total = counts.values.fold<int>(0, (a, b) => a + b);

                return GridView.builder(
                  key: const Key('categories-grid'),
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.all(12),
                  gridDelegate:
                      const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3,
                    crossAxisSpacing: 12,
                    mainAxisSpacing: 12,
                    childAspectRatio: 0.82,
                  ),
                  itemCount: SmartCategory.filterableValues.length,
                  itemBuilder: (context, index) {
                    final category = SmartCategory.filterableValues[index];
                    final count = category == SmartCategory.all
                        ? total
                        : counts[category.dbValue] ?? 0;
                    final cover = covers[category.dbValue ?? 'All'];

                    return CategoryCard(
                      key: ValueKey('category-card-${category.name}'),
                      category: category,
                      count: count,
                      cover: cover,
                      selected: provider.smartFilter.smartCategory == category,
                      onTap: () => _selectCategory(category),
                    );
                  },
                );
              },
            ),
          );
        },
      ),
    );
  }
}
