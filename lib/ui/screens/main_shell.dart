// App shell with the three v1.1 top-level destinations:
// Screenshots, Photos & Videos, and Sync / Remote.
//
// Pages are created lazily so opening the app does not request media
// permission or scan the camera roll until the Photos & Videos tab is used.

import 'package:flutter/material.dart';
import 'package:snap_index/ui/screens/home_screen.dart';
import 'package:snap_index/ui/screens/media_screen.dart';
import 'package:snap_index/ui/screens/sync_screen.dart';

class MainShell extends StatefulWidget {
  const MainShell({super.key, this.initialIndex = 0});

  /// Optional starting destination (0 = Screenshots, 1 = Photos & Videos,
  /// 2 = Sync). Kept small so tests and future deep links can start elsewhere.
  final int initialIndex;

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  late int _index = widget.initialIndex.clamp(0, 2).toInt();
  final Map<int, Widget> _pages = <int, Widget>{};

  Widget _pageFor(int index) {
    return _pages.putIfAbsent(index, () {
      switch (index) {
        case 1:
          return const MediaScreen();
        case 2:
          return const SyncScreen();
        case 0:
        default:
          return const HomeScreen();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(
        index: _index,
        children: List<Widget>.generate(3, (index) {
          final active = index == _index;
          final page = active
              ? _pageFor(index)
              : (_pages[index] ?? const SizedBox.shrink());
          // Offstage tabs must not keep focus (keyboard shortcuts) or run
          // animations. The wrappers stay consistent so page state survives.
          return TickerMode(
            enabled: active,
            child: ExcludeFocus(excluding: !active, child: page),
          );
        }),
      ),
      bottomNavigationBar: NavigationBar(
        key: const Key('main-bottom-navigation'),
        selectedIndex: _index,
        onDestinationSelected: (index) => setState(() => _index = index),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.screenshot_monitor_outlined),
            selectedIcon: Icon(Icons.screenshot_monitor),
            label: 'Screenshots',
          ),
          NavigationDestination(
            icon: Icon(Icons.photo_library_outlined),
            selectedIcon: Icon(Icons.photo_library),
            label: 'Photos & Videos',
          ),
          NavigationDestination(
            icon: Icon(Icons.sync_alt_outlined),
            selectedIcon: Icon(Icons.sync_alt),
            label: 'Sync',
          ),
        ],
      ),
    );
  }
}
