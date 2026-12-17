// Full-screen viewer: pinch-to-zoom, action bar, expandable OCR text sheet,
// tags & notes editor, category/app badge.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:share_plus/share_plus.dart';
import 'package:provider/provider.dart';
import 'package:snap_index/core/date_grouping.dart';
import 'package:snap_index/data/models/extracted_entity.dart';
import 'package:snap_index/data/models/screenshot_item.dart';
import 'package:snap_index/services/desktop/clipboard_service.dart';
import 'package:snap_index/services/desktop/drag_service.dart';
import 'package:snap_index/services/ocr/url_extractor.dart';
import 'package:snap_index/services/voice/voice_input_service.dart';
import 'package:snap_index/state/screenshot_provider.dart';
import 'package:snap_index/ui/widgets/tag_note_editor.dart';
import 'package:snap_index/ui/widgets/zoomable_image.dart';

class ViewerScreen extends StatefulWidget {
  final int initialIndex;
  final List<ScreenshotItem> items;

  /// Injectable so widget tests never touch the native clipboard plugin.
  final ClipboardService? clipboardService;

  /// Injectable so note dictation can be tested without the speech plugin.
  final VoiceInputService? voiceInputService;

  const ViewerScreen({
    super.key,
    required this.initialIndex,
    required this.items,
    this.clipboardService,
    this.voiceInputService,
  });

  @override
  State<ViewerScreen> createState() => _ViewerScreenState();
}

class _ViewerScreenState extends State<ViewerScreen>
    with SingleTickerProviderStateMixin {
  late PageController _pageController;
  late int _currentIndex;
  late final ClipboardService _clipboard;
  final _shortcutFocusNode = FocusNode(debugLabel: 'viewer-shortcuts');
  ScreenshotItem get _currentItem => widget.items[_currentIndex];
  bool _showDetailsSheet = false;

  bool _zoomGestureLocked = false;
  int _zoomResetToken = 0;
  double _dragOffset = 0;
  double _dragOpacity = 1;
  late final AnimationController _dragResetController;
  Animation<double>? _dragResetAnimation;

  @override
  void initState() {
    super.initState();
    _currentIndex = widget.initialIndex;
    _pageController = PageController(initialPage: widget.initialIndex);
    _clipboard = widget.clipboardService ?? DesktopClipboardService();
    _dragResetController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 180),
    )..addListener(_onDragResetTick);
  }

  @override
  void dispose() {
    _dragResetController.dispose();
    _pageController.dispose();
    _shortcutFocusNode.dispose();
    super.dispose();
  }

  void _onDragResetTick() {
    final animation = _dragResetAnimation;
    if (animation == null || !mounted) return;
    setState(() {
      _dragOffset = animation.value;
      _dragOpacity = _opacityForOffset(_dragOffset);
    });
  }

  double _opacityForOffset(double offset) {
    final height = MediaQuery.sizeOf(context).height;
    if (height <= 0) return 1;
    return (1 - offset / (height * 0.55)).clamp(0.15, 1.0).toDouble();
  }

  void _onPageChanged(int index) {
    _dragResetController.stop();
    setState(() {
      _currentIndex = index;
      _zoomGestureLocked = false;
      _zoomResetToken++;
      _dragOffset = 0;
      _dragOpacity = 1;
    });
  }

  void _onZoomLockChanged(int index, bool locked) {
    if (index != _currentIndex || locked == _zoomGestureLocked) return;
    setState(() => _zoomGestureLocked = locked);
  }

  bool get _canDragToDismiss => !_zoomGestureLocked;

  void _onVerticalDragUpdate(DragUpdateDetails details) {
    if (!_canDragToDismiss) return;
    _dragResetController.stop();
    final next =
        (_dragOffset + details.delta.dy).clamp(0.0, double.infinity).toDouble();
    setState(() {
      _dragOffset = next;
      _dragOpacity = _opacityForOffset(next);
    });
  }

  void _onVerticalDragEnd(DragEndDetails details) {
    if (!_canDragToDismiss) return;
    final velocity = details.primaryVelocity ?? 0;
    if (_dragOffset > 120 || velocity > 700) {
      Navigator.of(context).pop();
      return;
    }
    _animateDragBack();
  }

  void _animateDragBack() {
    if (_dragOffset <= 0) return;
    _dragResetAnimation = Tween<double>(begin: _dragOffset, end: 0).animate(
      CurvedAnimation(parent: _dragResetController, curve: Curves.easeOut),
    );
    _dragResetController.forward(from: 0).whenComplete(() {
      if (!mounted) return;
      setState(() {
        _dragOffset = 0;
        _dragOpacity = 1;
      });
    });
  }

  Future<void> _copyText() async {
    await Clipboard.setData(ClipboardData(text: _currentItem.extractedText));
    _showMessage('Text copied to clipboard');
  }

  Future<void> _copyImage() async {
    final storage = context.read<ScreenshotProvider>().storage;
    final bytes = await storage.loadFileBytes(_currentItem.assetId);
    if (bytes == null || bytes.isEmpty) {
      _showMessage('Screenshot image is unavailable.');
      return;
    }
    final copied = await _clipboard.copyImage(
      bytes,
      mimeType: imageMimeTypeForBytes(bytes),
    );
    _showMessage(
      copied
          ? 'Screenshot image copied to clipboard'
          : 'Image clipboard is available on Windows desktop.',
    );
  }

  void _goToPage(int delta) {
    if (widget.items.isEmpty) return;
    final next = (_currentIndex + delta).clamp(0, widget.items.length - 1);
    if (next == _currentIndex) return;
    _pageController.animateToPage(
      next,
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOut,
    );
  }

  void _handleEscape() {
    if (_showDetailsSheet) {
      setState(() => _showDetailsSheet = false);
      return;
    }
    Navigator.maybePop(context);
  }

  Map<ShortcutActivator, VoidCallback> _shortcutBindings() {
    return {
      const SingleActivator(LogicalKeyboardKey.keyC, control: true): () {
        _copyImage();
      },
      const SingleActivator(LogicalKeyboardKey.delete): () {
        _deleteScreenshot();
      },
      const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _goToPage(-1),
      const SingleActivator(LogicalKeyboardKey.arrowRight): () => _goToPage(1),
      const SingleActivator(LogicalKeyboardKey.arrowUp): () => _goToPage(-1),
      const SingleActivator(LogicalKeyboardKey.arrowDown): () => _goToPage(1),
      const SingleActivator(LogicalKeyboardKey.escape): _handleEscape,
    };
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  Future<void> _openLink() async {
    if (_currentItem.detectedUrls.isEmpty) return;
    if (_currentItem.detectedUrls.length == 1) {
      await _launchUrl(_currentItem.detectedUrls.first);
    } else {
      _showUrlPicker();
    }
  }

  Future<void> _launchUrl(String url) async {
    final uri = Uri.parse(url);
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  void _showUrlPicker() {
    showModalBottomSheet(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: _currentItem.detectedUrls.map((url) {
            return ListTile(
              leading: const Icon(Icons.link),
              title: Text(url),
              onTap: () {
                Navigator.pop(context);
                _launchUrl(url);
              },
            );
          }).toList(),
        ),
      ),
    );
  }

  Future<void> _shareScreenshot() async {
    final storage = context.read<ScreenshotProvider>().storage;
    final path = _currentItem.filePath.isNotEmpty
        ? _currentItem.filePath
        : await storage.getFilePath(_currentItem.assetId);
    if (path == null || path.isEmpty) {
      _showMessage('Screenshot file is unavailable.');
      return;
    }

    try {
      await Share.shareXFiles(
        [XFile(path)],
        text: _currentItem.extractedText,
      );
    } catch (_) {
      _showMessage('Sharing is not available on this platform.');
    }
  }

  Future<void> _deleteScreenshot() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete Screenshot?'),
        content: const Text(
            'This will permanently delete the screenshot from your device.'),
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

    final provider = context.read<ScreenshotProvider>();
    final deleted = await provider.deleteScreenshot(_currentItem.assetId);
    if (!mounted) return;
    if (deleted) {
      Navigator.pop(context);
    } else {
      _showMessage(provider.errorMessage ?? 'Failed to delete screenshot.');
    }
  }

  Future<void> _showExpiryOptions() async {
    final provider = context.read<ScreenshotProvider>();
    final currentExpiry = _currentItem.expiresAt;

    final option = await showModalBottomSheet<int?>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.timer_off),
              title: const Text('Clear expiry'),
              subtitle: currentExpiry != null ? const Text('Remove temporary flag') : null,
              onTap: () => Navigator.pop(context, null),
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.access_time),
              title: const Text('24 hours'),
              onTap: () => Navigator.pop(context, 24 * 60 * 60 * 1000),
            ),
            ListTile(
              leading: const Icon(Icons.event),
              title: const Text('7 days'),
              onTap: () => Navigator.pop(context, 7 * 24 * 60 * 60 * 1000),
            ),
            ListTile(
              leading: const Icon(Icons.date_range),
              title: const Text('30 days'),
              onTap: () => Navigator.pop(context, 30 * 24 * 60 * 60 * 1000),
            ),
          ],
        ),
      ),
    );

    if (option == null && currentExpiry == null) return; // No change

    if (!mounted) return;
    final expiresAt = option != null ? DateTime.now().millisecondsSinceEpoch + option : null;
    await provider.updateExpiry(_currentItem.assetId, expiresAt);
    _showMessage(expiresAt != null
        ? 'Marked temporary: expires in ${option! ~/ (60 * 60 * 1000)}h'
        : 'Temporary flag cleared');
  }

  Future<void> _copyQrPayload(String payload) async {
    await Clipboard.setData(ClipboardData(text: payload));
    _showMessage('QR data copied to clipboard');
  }

  List<Widget> _buildEntityActionChips(ScreenshotItem item) {
    final chips = <Widget>[];
    for (final entity in item.entities) {
      final actionLabel = entity.type.actionLabel;
      final value = entity.value;
      chips.add(
        _ActionButton(
          icon: _iconForEntity(entity.type),
          label: actionLabel,
          onPressed: () => _copyEntity(value),
        ),
      );
    }
    return chips;
  }

  Future<void> _copyEntity(String value) async {
    await Clipboard.setData(ClipboardData(text: value));
    _showMessage('Copied to clipboard');
  }

  static IconData _iconForEntity(EntityType type) {
    switch (type) {
      case EntityType.phone:
        return Icons.phone;
      case EntityType.email:
        return Icons.email;
      case EntityType.upi:
        return Icons.account_balance;
      case EntityType.amount:
        return Icons.attach_money;
      case EntityType.orderId:
        return Icons.confirmation_number;
    }
  }

  @override
  Widget build(BuildContext context) {
    final item = _currentItem;

    return CallbackShortcuts(
      bindings: _shortcutBindings(),
      child: Focus(
        key: const Key('viewer-shortcut-focus'),
        focusNode: _shortcutFocusNode,
        autofocus: true,
        child: Scaffold(
          backgroundColor: Colors.black.withOpacity(_dragOpacity),
          body: Stack(
            children: [
              // Full-screen image with pinch-to-zoom. The vertical drag
              // recognizer only participates while the current page is not
              // zoomed in, so PageView horizontal swipes still work.
              GestureDetector(
                key: const Key('viewer-drag-dismiss'),
                behavior: HitTestBehavior.opaque,
                onVerticalDragUpdate:
                    _canDragToDismiss ? _onVerticalDragUpdate : null,
                onVerticalDragEnd:
                    _canDragToDismiss ? _onVerticalDragEnd : null,
                child: Transform.translate(
                  offset: Offset(0, _dragOffset),
                  child: PageView.builder(
                    controller: _pageController,
                    physics: _zoomGestureLocked
                        ? const NeverScrollableScrollPhysics()
                        : const PageScrollPhysics(),
                    onPageChanged: _onPageChanged,
                    itemCount: widget.items.length,
                    itemBuilder: (context, index) {
                      final currentItem = widget.items[index];
                      return _buildImageViewer(currentItem, index);
                    },
                  ),
                ),
              ),

              // Top app bar with category/app badge
              SafeArea(
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: Row(
                    children: [
                      IconButton(
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.close, color: Colors.white),
                        style: IconButton.styleFrom(
                          backgroundColor: Colors.black.withOpacity(0.5),
                        ),
                      ),
                      const SizedBox(width: 8),
                      // Category, source app, and exact capture timestamp.
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            CategoryAppBadge(
                              smartCategory: item.smartCategory,
                              sourceApp: item.sourceApp,
                            ),
                            const SizedBox(height: 4),
                            Text(
                              formatFullTimestamp(
                                DateTime.fromMillisecondsSinceEpoch(
                                  item.createdAt,
                                ),
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Text(
                        '${_currentIndex + 1} / ${widget.items.length}',
                        style: const TextStyle(color: Colors.white),
                      ),
                      const SizedBox(width: 48), // balance
                    ],
                  ),
                ),
              ),

              // Bottom action bar
              SafeArea(
                child: Align(
                  alignment: Alignment.bottomCenter,
                  child: Container(
                    margin: const EdgeInsets.all(16),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: Colors.black.withOpacity(0.7),
                      borderRadius: BorderRadius.circular(28),
                    ),
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _ActionButton(
                            icon: Icons.image,
                            label: 'Copy Image',
                            onPressed: _copyImage,
                          ),
                          _ActionButton(
                            icon: Icons.content_copy,
                            label: 'Copy Text',
                            onPressed: _copyText,
                          ),
                          if (item.detectedUrls.isNotEmpty)
                            _ActionButton(
                              icon: Icons.open_in_new,
                              label: 'Open Link',
                              onPressed: _openLink,
                            ),
                          // One-tap entity action chips
                          ..._buildEntityActionChips(item),
                          // QR payload action chip
                          if (item.qrPayload.isNotEmpty)
                            _ActionButton(
                              icon: Icons.qr_code_2,
                              label: 'Copy QR Data',
                              onPressed: () => _copyQrPayload(item.qrPayload),
                            ),
                          _ActionButton(
                            icon: Icons.share,
                            label: 'Share',
                            onPressed: _shareScreenshot,
                          ),
                          _ActionButton(
                            icon: Icons.schedule,
                            label: 'Mark Temporary',
                            onPressed: _showExpiryOptions,
                          ),
                          _ActionButton(
                            icon: Icons.delete,
                            label: 'Delete',
                            onPressed: _deleteScreenshot,
                            isDestructive: true,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),

              // Expandable details sheet (OCR text + Tags & Notes)
              if (_showDetailsSheet) _buildDetailsSheet(),
            ],
          ),
          // While the details sheet is open it owns the bottom-right corner;
          // keeping the FAB would cover the sheet's copy-link controls.
          floatingActionButton: _showDetailsSheet
              ? null
              : FloatingActionButton(
                  onPressed: () => setState(() => _showDetailsSheet = true),
                  backgroundColor: Colors.black.withOpacity(0.7),
                  child: const Icon(
                    Icons.keyboard_arrow_up,
                    color: Colors.white,
                  ),
                ),
        ),
      ),
    );
  }

  Widget _buildImageViewer(ScreenshotItem item, int index) {
    return ScreenshotDragWrapper(
      assetId: item.assetId,
      filePath: item.filePath,
      loadBytes: () => context
          .read<ScreenshotProvider>()
          .storage
          .loadFileBytes(item.assetId),
      child: ZoomableImage(
        key: ValueKey('screenshot-zoom-${item.assetId}'),
        resetToken: _zoomResetToken,
        onZoomLockChanged: (locked) => _onZoomLockChanged(index, locked),
        child: Center(
          child: _StoredImage(
            assetId: item.assetId,
            fit: BoxFit.contain,
          ),
        ),
      ),
    );
  }

  Widget _buildDetailsSheet() {
    final keyboardInset = MediaQuery.viewInsetsOf(context).bottom;
    return Positioned.fill(
      child: AnimatedPadding(
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOut,
        padding: EdgeInsets.only(bottom: keyboardInset),
        child: DraggableScrollableSheet(
          initialChildSize: 0.5,
          minChildSize: 0.3,
          maxChildSize: 0.95,
          builder: (context, scrollController) {
            return Container(
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surface,
                borderRadius:
                    const BorderRadius.vertical(top: Radius.circular(20)),
              ),
              child: Column(
                children: [
                  // Drag handle, exact capture timestamp, and close affordance.
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 4, 0),
                    child: Row(
                      children: [
                        Container(
                          width: 40,
                          height: 4,
                          decoration: BoxDecoration(
                            color: Colors.grey,
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Icon(
                          Icons.schedule,
                          size: 16,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            formatFullTimestamp(
                              DateTime.fromMillisecondsSinceEpoch(
                                _currentItem.createdAt,
                              ),
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style:
                                Theme.of(context).textTheme.bodySmall?.copyWith(
                                      color: Theme.of(context)
                                          .colorScheme
                                          .onSurfaceVariant,
                                      fontWeight: FontWeight.w500,
                                    ),
                          ),
                        ),
                        IconButton(
                          tooltip: 'Hide details',
                          visualDensity: VisualDensity.compact,
                          icon: const Icon(Icons.keyboard_arrow_down),
                          onPressed: () =>
                              setState(() => _showDetailsSheet = false),
                        ),
                      ],
                    ),
                  ),
                  // Tabs for OCR Text and Tags/Notes
                  Expanded(
                    child: _DetailsTabs(
                      currentItem: _currentItem,
                      onCopyText: _copyText,
                      scrollController: scrollController,
                      voiceInputService: widget.voiceInputService,
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

class _DetailsTabs extends StatefulWidget {
  const _DetailsTabs({
    required this.currentItem,
    required this.onCopyText,
    required this.scrollController,
    this.voiceInputService,
  });
  final ScreenshotItem currentItem;
  final VoidCallback onCopyText;
  final ScrollController scrollController;
  final VoiceInputService? voiceInputService;

  @override
  State<_DetailsTabs> createState() => _DetailsTabsState();
}

class _DetailsTabsState extends State<_DetailsTabs>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        // Tab bar
        TabBar(
          controller: _tabController,
          tabs: const [
            Tab(text: 'OCR Text'),
            Tab(text: 'Tags & Note'),
          ],
          labelStyle: Theme.of(context).textTheme.labelLarge?.copyWith(
                fontWeight: FontWeight.w600,
              ),
        ),
        // Tab views
        Expanded(
          child: TabBarView(
            controller: _tabController,
            children: [
              _OcrTextTab(
                currentItem: widget.currentItem,
                onCopyText: widget.onCopyText,
                scrollController: widget.scrollController,
              ),
              _TagsNoteTab(
                currentItem: widget.currentItem,
                voiceInputService: widget.voiceInputService,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _OcrTextTab extends StatelessWidget {
  const _OcrTextTab({
    required this.currentItem,
    required this.onCopyText,
    required this.scrollController,
  });
  final ScreenshotItem currentItem;
  final VoidCallback onCopyText;
  final ScrollController scrollController;

  Future<void> _copyLink(BuildContext context, String url) async {
    await Clipboard.setData(ClipboardData(text: url));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Link copied: $url')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final links = <String>{
      ...currentItem.detectedUrls,
      ...UrlExtractor.extract(currentItem.extractedText),
    }.toList();

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
          child: Row(
            children: [
              Text(
                'Extracted Text',
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
              ),
              const Spacer(),
              TextButton.icon(
                onPressed: onCopyText,
                icon: const Icon(Icons.copy, size: 18),
                label: const Text('Copy All'),
              ),
            ],
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            controller: scrollController,
            padding: EdgeInsets.fromLTRB(
              16,
              0,
              16,
              16 + MediaQuery.viewInsetsOf(context).bottom,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SelectableText(
                  key: const Key('ocr-selectable-text'),
                  currentItem.extractedText.isEmpty
                      ? 'No text detected in this screenshot.'
                      : currentItem.extractedText,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        height: 1.5,
                      ),
                ),
                if (links.isNotEmpty) ...[
                  const SizedBox(height: 20),
                  Text(
                    'Links',
                    style: Theme.of(context).textTheme.labelLarge?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                  ),
                  const SizedBox(height: 8),
                  ...links.map(
                    (url) => Card(
                      margin: const EdgeInsets.only(bottom: 8),
                      child: ListTile(
                        key: ValueKey('ocr-link-$url'),
                        dense: true,
                        leading: const Icon(Icons.link, size: 20),
                        title: Text(
                          url,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: IconButton(
                          key: ValueKey('copy-link-$url'),
                          tooltip: 'Copy Link',
                          icon: const Icon(Icons.copy, size: 18),
                          onPressed: () => _copyLink(context, url),
                        ),
                        onTap: () => _copyLink(context, url),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _TagsNoteTab extends StatelessWidget {
  const _TagsNoteTab({required this.currentItem, this.voiceInputService});
  final ScreenshotItem currentItem;
  final VoiceInputService? voiceInputService;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        16,
        16,
        16,
        16 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: TagNoteEditor(
        item: currentItem,
        voiceInputService: voiceInputService,
      ),
    );
  }
}

class _ActionButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onPressed;
  final bool isDestructive;

  const _ActionButton({
    required this.icon,
    required this.label,
    required this.onPressed,
    this.isDestructive = false,
  });

  @override
  Widget build(BuildContext context) {
    return TextButton.icon(
      onPressed: onPressed,
      icon: Icon(
        icon,
        color:
            isDestructive ? Theme.of(context).colorScheme.error : Colors.white,
        size: 20,
      ),
      label: Text(
        label,
        style: TextStyle(
          color: isDestructive
              ? Theme.of(context).colorScheme.error
              : Colors.white,
          fontWeight: FontWeight.w500,
        ),
      ),
      style: TextButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      ),
    );
  }
}

/// Loads full-resolution bytes once per asset and keeps the future stable
/// across rebuilds/page scrolls.
class _StoredImage extends StatefulWidget {
  final String assetId;
  final BoxFit fit;

  const _StoredImage({
    required this.assetId,
    required this.fit,
  });

  @override
  State<_StoredImage> createState() => _StoredImageState();
}

class _StoredImageState extends State<_StoredImage> {
  late Future<Uint8List?> _future;

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  @override
  void didUpdateWidget(covariant _StoredImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.assetId != widget.assetId) {
      _future = _load();
    }
  }

  Future<Uint8List?> _load() {
    return context.read<ScreenshotProvider>().storage.loadFileBytes(
          widget.assetId,
        );
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Uint8List?>(
      future: _future,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const CircularProgressIndicator(color: Colors.white);
        }
        final bytes = snapshot.data;
        if (bytes == null || bytes.isEmpty) {
          return const Icon(
            Icons.broken_image_outlined,
            color: Colors.white54,
            size: 64,
          );
        }
        return Image.memory(
          bytes,
          fit: widget.fit,
          gaplessPlayback: true,
          errorBuilder: (_, __, ___) => const Icon(
            Icons.broken_image_outlined,
            color: Colors.white54,
            size: 64,
          ),
        );
      },
    );
  }
}
