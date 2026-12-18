// App shell with the three v1.1+ top-level destinations:
// Screenshots, Photos & Videos, and Sync / Remote.
//
// The body is a PageView so users can swipe directly between tabs. Each page
// uses AutomaticKeepAliveClientMixin, so its scroll position survives tab
// changes. Pages are created lazily so a cold launch does not build every
// screen immediately.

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
  late final PageController _pageController =
      PageController(initialPage: _index);
  final Map<int, Widget> _pages = <int, Widget>{};

  /// Shared with the galleries. While a two-finger pinch-to-resize gesture is
  /// active we disable outer PageView paging so the pinch feels anchored.
  final ValueNotifier<bool> _pinchActive = ValueNotifier<bool>(false);
  bool _pinchLocksPaging = false;

  @override
  void initState() {
    super.initState();
    _pinchActive.addListener(_onPinchActiveChanged);
  }

  @override
  void dispose() {
    _pinchActive
      ..removeListener(_onPinchActiveChanged)
      ..dispose();
    _pageController.dispose();
    super.dispose();
  }

  void _onPinchActiveChanged() {
    if (_pinchLocksPaging == _pinchActive.value) return;
    setState(() => _pinchLocksPaging = _pinchActive.value);
  }

  Widget _pageFor(int index) {
    return _pages.putIfAbsent(index, () {
      switch (index) {
        case 1:
          return MediaScreen(tabSwipeLock: _pinchActive);
        case 2:
          return const SyncScreen();
        case 0:
        default:
          return HomeScreen(
            tabSwipeLock: _pinchActive,
            currentTabIndex: index,
          );
      }
    });
  }

  void _onPageChanged(int index) {
    if (index == _index) return;
    setState(() => _index = index);
  }

  void _selectTab(int index) {
    if (index == _index) return;
    setState(() => _index = index);
    _pageController.animateToPage(
      index,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: PageView.builder(
        key: const Key('main-tab-pageview'),
        controller: _pageController,
        physics: _pinchLocksPaging
            ? const NeverScrollableScrollPhysics()
            : const PageScrollPhysics(),
        onPageChanged: _onPageChanged,
        itemCount: 3,
        itemBuilder: (context, index) {
          final active = index == _index;
          return TickerMode(
            enabled: active,
            child: ExcludeFocus(
              excluding: !active,
              child: _pageFor(index),
            ),
          );
        },
      ),
      bottomNavigationBar: NavigationBar(
        key: const Key('main-bottom-navigation'),
        selectedIndex: _index,
        onDestinationSelected: _selectTab,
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
