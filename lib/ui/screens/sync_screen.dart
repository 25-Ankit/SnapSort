// Phase 4 sync UI: Host Mode QR, Client Mode scanner/manual pairing, and the
// remote device gallery with save / push / delete actions. Phase 3 adds the
// Photos & Videos tab with streaming video playback and resumable downloads.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:snap_index/data/models/media_item.dart';
import 'package:snap_index/data/models/remote_media_dto.dart';
import 'package:snap_index/data/models/screenshot_item.dart';
import 'package:snap_index/data/models/sync_session.dart';
import 'package:snap_index/services/ocr/url_extractor.dart';
import 'package:snap_index/state/screenshot_provider.dart';
import 'package:snap_index/state/media_provider.dart';
import 'package:snap_index/state/settings_provider.dart';
import 'package:snap_index/state/sync_provider.dart';
import 'package:snap_index/ui/screens/media_viewer_screen.dart';
import 'package:snap_index/ui/screens/viewer_screen.dart';
import 'package:snap_index/ui/widgets/tag_note_editor.dart';

class SyncScreen extends StatefulWidget {
  const SyncScreen({super.key});

  @override
  State<SyncScreen> createState() => _SyncScreenState();
}

class _SyncScreenState extends State<SyncScreen>
    with
        SingleTickerProviderStateMixin,
        AutomaticKeepAliveClientMixin<SyncScreen> {
  late final TabController _tabs;

  @override
  bool get wantKeepAlive => true;

  final _ipController = TextEditingController();
  final _portController = TextEditingController();
  final _tokenController = TextEditingController();
  final _payloadController = TextEditingController();
  final _searchController = TextEditingController();

  Timer? _searchDebounce;
  MobileScannerController? _scannerController;
  bool _scannerActive = false;

  // Screenshots tab
  List<RemoteScreenshotDto> _remoteItems = const [];
  // Photos & Videos tab
  List<RemoteMediaDto> _remoteMediaItems = const [];
  bool _loadingRemote = false;
  String? _remoteError;
  String _remoteQuery = '';
  String? _remoteCategory;
  String? _remoteApp;
  // Current remote tab: 'screenshots', 'photos', or 'videos'.
  String _remoteTab = 'screenshots';
  int _remoteMediaPage = 1;
  bool _hasMoreMedia = true;

  /// Media items filtered by the current remote tab.
  List<RemoteMediaDto> get _remoteMediaFiltered {
    if (_remoteTab == 'photos') {
      return _remoteMediaItems.where((item) => !item.isVideo).toList();
    }
    if (_remoteTab == 'videos') {
      return _remoteMediaItems.where((item) => item.isVideo).toList();
    }
    return _remoteMediaItems;
  }

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 3, vsync: this);
    _tabs.addListener(_onTabChanged);
  }

  void _onTabChanged() {
    if (_tabs.indexIsChanging) return;
    if (_tabs.index == 2 &&
        context.read<SyncProvider>().isConnected &&
        _remoteItems.isEmpty &&
        !_loadingRemote) {
      unawaited(_loadRemote());
    }
  }

  @override
  void dispose() {
    _tabs.removeListener(_onTabChanged);
    _tabs.dispose();
    _searchDebounce?.cancel();
    _ipController.dispose();
    _portController.dispose();
    _tokenController.dispose();
    _payloadController.dispose();
    _searchController.dispose();
    final scanner = _scannerController;
    _scannerController = null;
    if (scanner != null) unawaited(scanner.dispose());
    super.dispose();
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  Future<void> _copy(String value, String label) async {
    await Clipboard.setData(ClipboardData(text: value));
    _showMessage('$label copied');
  }

  Future<void> _startHost() async {
    final sync = context.read<SyncProvider>();
    final session = await sync.startHosting();
    if (!mounted) return;
    if (session != null) {
      _showMessage('Host mode is live on ${session.ip}:${session.port}');
    } else if (sync.errorMessage != null) {
      _showMessage(sync.errorMessage!);
    }
  }

  Future<void> _stopHost() async {
    await context.read<SyncProvider>().stopHosting();
    if (mounted) _showMessage('Host mode stopped');
  }

  Future<void> _toggleScanner() async {
    if (_scannerActive) {
      await _stopScanner();
      return;
    }
    final controller = MobileScannerController(
      detectionSpeed: DetectionSpeed.noDuplicates,
    );
    setState(() {
      _scannerController = controller;
      _scannerActive = true;
    });
  }

  Future<void> _stopScanner() async {
    final controller = _scannerController;
    _scannerController = null;
    if (mounted) setState(() => _scannerActive = false);
    if (controller != null) {
      await controller.stop();
      await controller.dispose();
    }
  }

  void _onDetect(BarcodeCapture capture) {
    for (final barcode in capture.barcodes) {
      final raw = barcode.rawValue;
      if (raw == null || raw.isEmpty) continue;
      final session = SyncSession.tryParse(raw);
      if (session != null) {
        unawaited(_stopScanner());
        unawaited(_connectSession(session));
        return;
      }
    }
  }

  Future<void> _connectSession(SyncSession session) async {
    final sync = context.read<SyncProvider>();
    final connected = await sync.connect(session);
    if (!mounted) return;
    if (!connected) {
      _showMessage(sync.errorMessage ?? 'Could not connect');
      return;
    }
    _showMessage('Connected to ${sync.remoteDevice ?? session.device}');
    _tabs.animateTo(2);
    await _loadRemote();
  }

  Future<void> _connectManual() async {
    final ip = _ipController.text.trim();
    final port = int.tryParse(_portController.text.trim());
    final token = _tokenController.text.trim();
    if (ip.isEmpty || port == null || token.isEmpty) {
      _showMessage('Enter a valid IP, port, and token.');
      return;
    }
    await _connectSession(
      SyncSession(
        device: 'Remote SnapSort',
        platform: 'unknown',
        ip: ip,
        port: port,
        token: token,
      ),
    );
  }

  Future<void> _connectPayload() async {
    final payload = _payloadController.text.trim();
    if (payload.isEmpty) {
      _showMessage('Paste the pairing JSON first.');
      return;
    }
    final session = SyncSession.tryParse(payload);
    if (session == null) {
      _showMessage('That pairing JSON is invalid.');
      return;
    }
    await _connectSession(session);
  }

  Future<void> _loadRemote() async {
    final sync = context.read<SyncProvider>();
    if (!sync.isConnected) return;
    setState(() {
      _loadingRemote = true;
      _remoteError = null;
    });
    try {
      if (_remoteTab == 'screenshots') {
        final items = await sync.fetchRemoteScreenshots(
          query: _remoteQuery,
          category: _remoteCategory,
          app: _remoteApp,
        );
        if (!mounted) return;
        setState(() => _remoteItems = items);
      } else {
        final items = await sync.fetchRemoteMediaItems(
            tab: 'gallery', page: _remoteMediaPage);
        if (!mounted) return;
        if (_remoteMediaPage == 1) {
          setState(() => _remoteMediaItems = items);
        } else {
          setState(() => _remoteMediaItems = [..._remoteMediaItems, ...items]);
        }
        _hasMoreMedia = items.length >= 50;
      }
    } catch (error) {
      if (!mounted) return;
      setState(() => _remoteError = SyncProvider.friendlyError(error));
    } finally {
      if (mounted) setState(() => _loadingRemote = false);
    }
  }

  Future<void> _loadMoreMedia() async {
    if (_loadingRemote || !_hasMoreMedia) return;
    _remoteMediaPage++;
    await _loadRemote();
  }

  Future<void> _reconnect() async {
    final sync = context.read<SyncProvider>();
    final session = sync.remoteSession;
    if (session == null) {
      _tabs.animateTo(1);
      return;
    }
    final connected = await sync.connect(session);
    if (!mounted) return;
    if (!connected) {
      _showMessage(sync.errorMessage ?? 'Host disconnected or unreachable');
      return;
    }
    setState(() => _remoteError = null);
    await _loadRemote();
  }

  void _onSearchChanged(String value) {
    _remoteQuery = value;
    _searchDebounce?.cancel();
    _searchDebounce = Timer(
      const Duration(milliseconds: 300),
      () => unawaited(_loadRemote()),
    );
  }

  Future<void> _viewRemote(RemoteScreenshotDto item) async {
    final index = _remoteItems.indexWhere(
      (remote) => remote.assetId == item.assetId,
    );
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => RemoteViewerScreen(
          items: List<RemoteScreenshotDto>.unmodifiable(_remoteItems),
          initialIndex: index < 0 ? 0 : index,
        ),
      ),
    );
  }

  SettingsProvider? _readSettings() {
    try {
      return context.read<SettingsProvider>();
    } catch (_) {
      return null;
    }
  }

  Future<void> _saveRemote(RemoteScreenshotDto item) async {
    final sync = context.read<SyncProvider>();
    final local = context.read<ScreenshotProvider>();
    final promptAgain = _readSettings()?.duplicateSavePrompt ?? true;

    if (promptAgain && sync.isRemoteScreenshotSaved(item.assetId)) {
      final saveAgain = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Save again?'),
          content: const Text(
            'This photo has been saved to your gallery recently.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Save'),
            ),
          ],
        ),
      );
      if (saveAgain != true || !mounted) return;
    }

    try {
      final saved = await sync.saveRemoteScreenshot(item);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Saved to this device'),
          action: SnackBarAction(
            label: 'View',
            onPressed: () => _openSavedScreenshot(saved),
          ),
        ),
      );
      unawaited(local.refresh());
    } catch (error) {
      if (mounted) {
        _showMessage('Save failed: ${SyncProvider.friendlyError(error)}');
      }
    }
  }

  void _openSavedScreenshot(ScreenshotItem saved) {
    if (!mounted) return;
    final local = context.read<ScreenshotProvider>();
    final index =
        local.items.indexWhere((item) => item.assetId == saved.assetId);
    final items = index >= 0 ? local.items : <ScreenshotItem>[saved];
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ViewerScreen(
          initialIndex: index >= 0 ? index : 0,
          items: items,
        ),
      ),
    );
  }

  Future<void> _deleteRemote(RemoteScreenshotDto item) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete on Remote Device?'),
        content: Text(
          'This deletes the screenshot from ${context.read<SyncProvider>().remoteDevice ?? 'the remote device'}.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final sync = context.read<SyncProvider>();
    try {
      final deleted = await sync.deleteRemoteScreenshot(item.assetId);
      if (!mounted) return;
      if (!deleted) {
        _showMessage('Delete was cancelled on the remote device.');
        return;
      }
      setState(() {
        _remoteItems = _remoteItems
            .where((remote) => remote.assetId != item.assetId)
            .toList();
      });
      _showMessage('Deleted on remote device');
    } catch (error) {
      if (mounted) {
        _showMessage('Delete failed: ${SyncProvider.friendlyError(error)}');
      }
    }
  }

  Future<void> _pushLocalScreenshot() async {
    final local = context.read<ScreenshotProvider>();
    final items = local.items;
    if (items.isEmpty) {
      _showMessage('No local screenshots to push.');
      return;
    }

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.6,
        maxChildSize: 0.9,
        builder: (context, scrollController) => Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  Text(
                    'Push Local Screenshot',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                  ),
                  const Spacer(),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(sheetContext),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: ListView.builder(
                controller: scrollController,
                itemCount: items.length,
                itemBuilder: (context, index) {
                  final item = items[index];
                  return ListTile(
                    leading: const Icon(Icons.image_outlined),
                    title: Text(item.sourceApp),
                    subtitle: Text(
                      '${item.smartCategory} · '
                      '${DateTime.fromMillisecondsSinceEpoch(item.createdAt)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: const Icon(Icons.upload),
                    onTap: () {
                      Navigator.pop(sheetContext);
                      unawaited(_pushItem(item));
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _pushItem(ScreenshotItem item) async {
    final sync = context.read<SyncProvider>();
    try {
      await sync.pushLocalScreenshot(item);
      if (mounted) {
        _showMessage('Pushed to remote device');
        unawaited(_loadRemote());
      }
    } catch (error) {
      if (mounted) {
        _showMessage('Push failed: ${SyncProvider.friendlyError(error)}');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Sync Devices'),
        bottom: TabBar(
          controller: _tabs,
          tabs: const [
            Tab(icon: Icon(Icons.wifi_tethering), text: 'Host'),
            Tab(icon: Icon(Icons.qr_code_scanner), text: 'Connect'),
            Tab(icon: Icon(Icons.devices), text: 'Remote'),
          ],
        ),
      ),
      body: Consumer<SyncProvider>(
        builder: (context, sync, _) {
          return TabBarView(
            controller: _tabs,
            children: [
              _buildHostTab(sync),
              _buildConnectTab(sync),
              _buildRemoteTab(sync),
            ],
          );
        },
      ),
    );
  }

  Widget _buildHostTab(SyncProvider sync) {
    final session = sync.hostSession;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (sync.errorMessage != null) _buildErrorCard(sync.errorMessage!),
        if (!sync.isHosting || session == null)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                children: [
                  const Icon(Icons.wifi_tethering, size: 48),
                  const SizedBox(height: 12),
                  Text(
                    'Host Mode',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Share this device over local Wi-Fi or a hotspot. '
                    'No internet connection is used.',
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 20),
                  FilledButton.icon(
                    onPressed: sync.isStartingHost ? null : _startHost,
                    icon: sync.isStartingHost
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.play_arrow),
                    label: Text(
                      sync.isStartingHost ? 'Starting...' : 'Start Host Mode',
                    ),
                  ),
                ],
              ),
            ),
          )
        else ...[
          Card(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.circle,
                        size: 12,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                      const SizedBox(width: 8),
                      Text(
                        'Hosting as ${session.device}',
                        style:
                            Theme.of(context).textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Container(
                    color: Colors.white,
                    padding: const EdgeInsets.all(12),
                    child: QrImageView(
                      data: jsonEncode(session.toJson()),
                      version: QrVersions.auto,
                      size: 230,
                      backgroundColor: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 16),
                  SelectableText(
                    '${session.ip}:${session.port}',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    'Scan the QR code from another SnapSort device, or enter '
                    'the address and token manually.',
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 16),
                  _buildCopyRow(
                    label: 'IP:Port',
                    value: '${session.ip}:${session.port}',
                  ),
                  const SizedBox(height: 8),
                  _buildCopyRow(
                    label: 'Token',
                    value: session.token,
                    wrap: true,
                  ),
                  if (sync.hostAddresses.length > 1) ...[
                    const SizedBox(height: 12),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        'Other local addresses: '
                        '${sync.hostAddresses.skip(1).join(', ')}',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                  ],
                  const SizedBox(height: 20),
                  OutlinedButton.icon(
                    onPressed: _stopHost,
                    icon: const Icon(Icons.stop),
                    label: const Text('Stop Host Mode'),
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildCopyRow({
    required String label,
    required String value,
    bool wrap = false,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 64,
          child: Text(
            label,
            style: Theme.of(context).textTheme.labelMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
          ),
        ),
        Expanded(
          child: wrap
              ? SelectableText(
                  value,
                  style: Theme.of(context).textTheme.bodySmall,
                )
              : Text(value, overflow: TextOverflow.ellipsis),
        ),
        IconButton(
          icon: const Icon(Icons.copy, size: 18),
          tooltip: 'Copy $label',
          onPressed: () => _copy(value, label),
        ),
      ],
    );
  }

  Widget _buildConnectTab(SyncProvider sync) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (sync.errorMessage != null) _buildErrorCard(sync.errorMessage!),
        if (sync.isConnected)
          Card(
            color: Theme.of(context).colorScheme.primaryContainer,
            child: ListTile(
              leading: const Icon(Icons.check_circle),
              title: Text('Connected to ${sync.remoteDevice ?? 'device'}'),
              subtitle: Text('${sync.remoteCount} screenshots available'),
              trailing: TextButton(
                onPressed: () {
                  sync.disconnect();
                  setState(() => _remoteItems = const []);
                },
                child: const Text('Disconnect'),
              ),
            ),
          ),
        if (Platform.isAndroid)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Scan QR Code',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  if (_scannerActive && _scannerController != null)
                    ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: SizedBox(
                        height: 240,
                        child: MobileScanner(
                          controller: _scannerController,
                          onDetect: _onDetect,
                        ),
                      ),
                    )
                  else
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 12),
                      child: Icon(Icons.qr_code_scanner, size: 64),
                    ),
                  const SizedBox(height: 8),
                  FilledButton.tonalIcon(
                    onPressed: _toggleScanner,
                    icon: Icon(
                      _scannerActive ? Icons.stop : Icons.camera_alt,
                    ),
                    label: Text(
                      _scannerActive ? 'Stop Scanner' : 'Open Camera',
                    ),
                  ),
                ],
              ),
            ),
          ),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Manual Pairing',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _ipController,
                  keyboardType: TextInputType.url,
                  decoration: const InputDecoration(
                    labelText: 'Host IP',
                    hintText: '192.168.43.105',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _portController,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Port',
                    hintText: '54821',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _tokenController,
                  decoration: const InputDecoration(
                    labelText: 'Session Token',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: sync.isConnecting ? null : _connectManual,
                  icon: sync.isConnecting
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.link),
                  label: Text(
                    sync.isConnecting ? 'Connecting...' : 'Connect',
                  ),
                ),
              ],
            ),
          ),
        ),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Paste Pairing JSON',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _payloadController,
                  minLines: 3,
                  maxLines: 6,
                  decoration: const InputDecoration(
                    hintText: '{"v":1,"app":"snapsort",...}',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: sync.isConnecting ? null : _connectPayload,
                  icon: const Icon(Icons.content_paste),
                  label: const Text('Connect from JSON'),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildRemoteTab(SyncProvider sync) {
    if (!sync.isConnected) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.devices_other, size: 56),
              const SizedBox(height: 12),
              const Text(
                'Connect to another SnapSort device to browse its gallery.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: () => _tabs.animateTo(1),
                child: const Text('Open Connect Tab'),
              ),
            ],
          ),
        ),
      );
    }

    // Build filter controls based on current tab.
    final isScreenshotsTab = _remoteTab == 'screenshots';
    final apps = <String>{};
    if (isScreenshotsTab) {
      for (final item in _remoteItems) {
        final app = item.sourceApp.trim();
        if (app.isNotEmpty) apps.add(app);
      }
    } else {
      for (final item in _remoteMediaItems) {
        final app = item.cameraModel.trim();
        if (app.isNotEmpty) apps.add(app);
      }
    }
    final sortedApps = apps.toList()..sort();
    if (isScreenshotsTab &&
        _remoteApp != null &&
        !sortedApps.contains(_remoteApp)) {
      apps.add(_remoteApp!);
      sortedApps
        ..clear()
        ..addAll(apps);
    }

    return Column(
      children: [
        Material(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
            child: Column(
              children: [
                // Tab switcher: Screenshots | Photos & Videos
                Row(
                  children: [
                    const Icon(Icons.devices, size: 20),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '${sync.remoteDevice ?? 'Remote Device'} · '
                        '${isScreenshotsTab ? sync.remoteCount : _remoteMediaFiltered.length} items',
                        style: Theme.of(context).textTheme.labelLarge,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 8),
                    // Tab switcher: Screenshots | Photos | Videos
                    ToggleButtons(
                      isSelected: [
                        _remoteTab == 'screenshots',
                        _remoteTab == 'photos',
                        _remoteTab == 'videos',
                      ],
                      onPressed: (index) {
                        setState(() {
                          _remoteTab = index == 0
                              ? 'screenshots'
                              : index == 1
                                  ? 'photos'
                                  : 'videos';
                          _remoteMediaPage = 1;
                          _hasMoreMedia = true;
                          _remoteQuery = '';
                          _remoteCategory = null;
                          _remoteApp = null;
                        });
                        unawaited(_loadRemote());
                      },
                      borderRadius: BorderRadius.circular(8),
                      selectedColor: Theme.of(context).colorScheme.onPrimary,
                      fillColor: Theme.of(context).colorScheme.primary,
                      children: const [
                        Padding(
                          padding: EdgeInsets.symmetric(horizontal: 16),
                          child: Text('Screenshots'),
                        ),
                        Padding(
                          padding: EdgeInsets.symmetric(horizontal: 12),
                          child: Text('Photos'),
                        ),
                        Padding(
                          padding: EdgeInsets.symmetric(horizontal: 12),
                          child: Text('Videos'),
                        ),
                      ],
                    ),
                    IconButton(
                      tooltip: 'Refresh',
                      onPressed: _loadingRemote
                          ? null
                          : () => unawaited(_loadRemote()),
                      icon: const Icon(Icons.refresh),
                    ),
                    if (isScreenshotsTab)
                      IconButton(
                        tooltip: 'Push local screenshot',
                        onPressed: _pushLocalScreenshot,
                        icon: const Icon(Icons.upload_file),
                      ),
                  ],
                ),
                // Search and filters (only for Screenshots tab for now)
                if (isScreenshotsTab) ...[
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _searchController,
                          decoration: const InputDecoration(
                            isDense: true,
                            prefixIcon: Icon(Icons.search),
                            hintText: 'Search remote screenshots...',
                            border: OutlineInputBorder(),
                          ),
                          onChanged: _onSearchChanged,
                        ),
                      ),
                      const SizedBox(width: 8),
                      DropdownButton<String>(
                        value: _remoteCategory ?? 'All',
                        items: const [
                          DropdownMenuItem(value: 'All', child: Text('All')),
                          DropdownMenuItem(
                            value: 'Receipts',
                            child: Text('Receipts'),
                          ),
                          DropdownMenuItem(
                            value: 'Code & Links',
                            child: Text('Code'),
                          ),
                          DropdownMenuItem(
                            value: 'OTPs & Codes',
                            child: Text('OTPs'),
                          ),
                          DropdownMenuItem(
                            value: 'General',
                            child: Text('General'),
                          ),
                        ],
                        onChanged: (value) {
                          setState(() {
                            _remoteCategory =
                                value == null || value == 'All' ? null : value;
                          });
                          unawaited(_loadRemote());
                        },
                      ),
                    ],
                  ),
                  if (apps.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Row(
                        children: [
                          const Text('App:'),
                          const SizedBox(width: 8),
                          Expanded(
                            child: DropdownButton<String>(
                              isExpanded: true,
                              value: _remoteApp ?? 'All Apps',
                              items: [
                                const DropdownMenuItem(
                                  value: 'All Apps',
                                  child: Text('All Apps'),
                                ),
                                ...apps.map(
                                  (app) => DropdownMenuItem(
                                    value: app,
                                    child: Text(
                                      app,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ),
                              ],
                              onChanged: (value) {
                                setState(() {
                                  _remoteApp =
                                      value == null || value == 'All Apps'
                                          ? null
                                          : value;
                                });
                                unawaited(_loadRemote());
                              },
                            ),
                          ),
                        ],
                      ),
                    ),
                ] else ...[
                  // Photos & Videos tab: simpler search
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _searchController,
                          decoration: const InputDecoration(
                            isDense: true,
                            prefixIcon: Icon(Icons.search),
                            hintText: 'Search remote photos & videos...',
                            border: OutlineInputBorder(),
                          ),
                          onChanged: (value) {
                            _remoteQuery = value;
                            _searchDebounce?.cancel();
                            _searchDebounce = Timer(
                              const Duration(milliseconds: 300),
                              () => unawaited(_loadRemote()),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
        if (_remoteError != null)
          Padding(
            padding: const EdgeInsets.all(12),
            child: _buildErrorCard(
              _remoteError!,
              action: TextButton.icon(
                onPressed: _reconnect,
                icon: const Icon(Icons.refresh),
                label: const Text('Reconnect'),
              ),
            ),
          ),
        Expanded(
          child: _buildRemoteGrid(sync),
        ),
      ],
    );
  }

  Widget _buildRemoteGrid(SyncProvider sync) {
    final isScreenshotsTab = _remoteTab == 'screenshots';
    final items = isScreenshotsTab
        ? _remoteItems
        : _remoteMediaFiltered;
    final isEmpty = items.isEmpty;

    if (_loadingRemote && isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }

    return RefreshIndicator(
      onRefresh: () async {
        _remoteMediaPage = 1;
        _hasMoreMedia = true;
        await _loadRemote();
      },
      child: isEmpty
          ? ListView(
              children: [
                const SizedBox(height: 80),
                Center(
                    child: Text(isScreenshotsTab
                        ? 'No remote screenshots found.'
                        : 'No remote photos or videos found.')),
              ],
            )
          : NotificationListener<ScrollNotification>(
              onNotification: (notification) {
                if (!_loadingRemote &&
                    _hasMoreMedia &&
                    !isScreenshotsTab &&
                    notification.metrics.pixels >=
                        notification.metrics.maxScrollExtent - 200) {
                  unawaited(_loadMoreMedia());
                }
                return false;
              },
              child: GridView.builder(
                padding: const EdgeInsets.all(12),
                physics: const AlwaysScrollableScrollPhysics(),
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount:
                      MediaQuery.of(context).size.width < 600 ? 2 : 3,
                  crossAxisSpacing: 10,
                  mainAxisSpacing: 10,
                  childAspectRatio: 0.72,
                ),
                itemCount:
                    items.length + (_hasMoreMedia && !isScreenshotsTab ? 1 : 0),
                itemBuilder: (context, index) {
                  if (index >= items.length) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  if (isScreenshotsTab) {
                    final item = items[index] as RemoteScreenshotDto;
                    return _RemoteTile(
                      item: item,
                      thumbnailLoader: () =>
                          sync.fetchRemoteThumbnail(item.assetId),
                      onView: () => _viewRemote(item),
                      onSave: () => _saveRemote(item),
                      onDelete: () => _deleteRemote(item),
                    );
                  } else {
                    final item = items[index] as RemoteMediaDto;
                    return _RemoteMediaTile(
                      item: item,
                      thumbnailLoader: () =>
                          sync.fetchRemoteMediaThumbnail(item.id),
                      onView: () => _viewRemoteMedia(item),
                      onSave: () => _saveRemoteMedia(item),
                    );
                  }
                },
              ),
            ),
    );
  }

  // Methods for Photos & Videos tab
  Future<void> _viewRemoteMedia(RemoteMediaDto item) async {
    final sync = context.read<SyncProvider>();
    final index = _remoteMediaItems.indexWhere(
      (remote) => remote.id == item.id,
    );
    final items =
        List<MediaItem>.from(_remoteMediaItems.map((m) => m.toMediaItem()));
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => MediaViewerScreen(
          items: items,
          initialIndex: index < 0 ? 0 : index,
          remoteSession: sync.remoteSession,
        ),
      ),
    );
  }

  Future<void> _saveRemoteMedia(RemoteMediaDto item) async {
    final sync = context.read<SyncProvider>();
    try {
      final saved = await sync.saveRemoteMedia(item);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content:
              Text('Saved ${item.isVideo ? 'video' : 'photo'} to this device'),
          action: SnackBarAction(
            label: 'View',
            onPressed: () => _openSavedMedia(saved),
          ),
        ),
      );
    } catch (error) {
      if (mounted) {
        _showMessage('Save failed: ${SyncProvider.friendlyError(error)}');
      }
    }
  }

  void _openSavedMedia(MediaItem saved) {
    if (!mounted) return;
    final local = context.read<MediaProvider>();
    final index = local.items.indexWhere((item) => item.id == saved.id);
    final items = index >= 0 ? local.items : <MediaItem>[saved];
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => MediaViewerScreen(
          initialIndex: index >= 0 ? index : 0,
          items: items,
        ),
      ),
    );
  }

  Widget _buildErrorCard(String message, {Widget? action}) {
    return Card(
      color: Theme.of(context).colorScheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            Icon(
              Icons.error_outline,
              color: Theme.of(context).colorScheme.onErrorContainer,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                message,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onErrorContainer,
                ),
              ),
            ),
            if (action != null) action,
          ],
        ),
      ),
    );
  }
}

class _RemoteTile extends StatefulWidget {
  const _RemoteTile({
    required this.item,
    required this.thumbnailLoader,
    required this.onView,
    required this.onSave,
    required this.onDelete,
  });

  final RemoteScreenshotDto item;
  final Future<Uint8List> Function() thumbnailLoader;
  final VoidCallback onView;
  final VoidCallback onSave;
  final VoidCallback onDelete;

  @override
  State<_RemoteTile> createState() => _RemoteTileState();
}

class _RemoteTileState extends State<_RemoteTile> {
  late Future<Uint8List> _thumbnail;

  @override
  void initState() {
    super.initState();
    _thumbnail = widget.thumbnailLoader();
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: InkWell(
              onTap: widget.onView,
              child: FutureBuilder<Uint8List>(
                future: _thumbnail,
                builder: (context, snapshot) {
                  if (snapshot.connectionState != ConnectionState.done) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  final bytes = snapshot.data;
                  if (bytes == null || bytes.isEmpty) {
                    return const Center(child: Icon(Icons.broken_image));
                  }
                  return Image.memory(
                    bytes,
                    fit: BoxFit.cover,
                    gaplessPlayback: true,
                  );
                },
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 4, 4, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    widget.item.sourceApp,
                    style: Theme.of(context).textTheme.labelSmall,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                IconButton(
                  tooltip: 'Save to this device',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.download, size: 20),
                  onPressed: widget.onSave,
                ),
                IconButton(
                  tooltip: 'Delete on remote',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.delete_outline, size: 20),
                  onPressed: widget.onDelete,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Grid tile for remote media items (photos & videos) with download action.
class _RemoteMediaTile extends StatefulWidget {
  const _RemoteMediaTile({
    required this.item,
    required this.thumbnailLoader,
    required this.onView,
    required this.onSave,
  });

  final RemoteMediaDto item;
  final Future<Uint8List> Function() thumbnailLoader;
  final VoidCallback onView;
  final VoidCallback onSave;

  @override
  State<_RemoteMediaTile> createState() => _RemoteMediaTileState();
}

class _RemoteMediaTileState extends State<_RemoteMediaTile> {
  late Future<Uint8List> _thumbnail;

  @override
  void initState() {
    super.initState();
    _thumbnail = widget.thumbnailLoader();
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: InkWell(
              onTap: widget.onView,
              child: FutureBuilder<Uint8List>(
                future: _thumbnail,
                builder: (context, snapshot) {
                  if (snapshot.connectionState != ConnectionState.done) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  final bytes = snapshot.data;
                  if (bytes == null || bytes.isEmpty) {
                    return Center(
                      child: Icon(
                        widget.item.isVideo
                            ? Icons.movie_outlined
                            : Icons.broken_image,
                        size: 48,
                        color: Colors.grey,
                      ),
                    );
                  }
                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      Image.memory(
                        bytes,
                        fit: BoxFit.cover,
                        gaplessPlayback: true,
                      ),
                      if (widget.item.isVideo)
                        const Center(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: Colors.black45,
                              shape: BoxShape.circle,
                            ),
                            child: Padding(
                              padding: EdgeInsets.all(6),
                              child: Icon(
                                Icons.play_arrow,
                                color: Colors.white,
                                size: 26,
                              ),
                            ),
                          ),
                        ),
                      if (widget.item.isVideo && widget.item.durationMs > 0)
                        Positioned(
                          left: 6,
                          bottom: 6,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black.withOpacity(0.72),
                              borderRadius: BorderRadius.circular(7),
                            ),
                            child: Text(
                              _formatDuration(widget.item.durationMs),
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 4, 4, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    widget.item.isVideo
                        ? 'Video'
                        : (widget.item.cameraModel.isNotEmpty
                            ? widget.item.cameraModel
                            : 'Photo'),
                    style: Theme.of(context).textTheme.labelSmall,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                IconButton(
                  tooltip: 'Save to this device',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.download, size: 20),
                  onPressed: widget.onSave,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _formatDuration(int durationMs) {
    if (durationMs <= 0) return '▶';
    final totalSeconds = (durationMs / 1000).round();
    final hours = totalSeconds ~/ 3600;
    final minutes = (totalSeconds % 3600) ~/ 60;
    final seconds = totalSeconds % 60;
    final twoDigitSeconds = seconds.toString().padLeft(2, '0');
    if (hours > 0) {
      final twoDigitMinutes = minutes.toString().padLeft(2, '0');
      return '▶ $hours:$twoDigitMinutes:$twoDigitSeconds';
    }
    return '▶ $minutes:$twoDigitSeconds';
  }
}

/// Full-screen remote gallery viewer with horizontal paging, pinch-to-zoom,
/// drag-to-dismiss, and an OCR / tags & note details sheet.
class RemoteViewerScreen extends StatefulWidget {
  const RemoteViewerScreen({
    super.key,
    required this.items,
    required this.initialIndex,
  });

  final List<RemoteScreenshotDto> items;
  final int initialIndex;

  @override
  State<RemoteViewerScreen> createState() => _RemoteViewerScreenState();
}

class _RemoteViewerScreenState extends State<RemoteViewerScreen>
    with SingleTickerProviderStateMixin {
  late final PageController _pageController;
  late int _currentIndex;
  bool _showDetails = false;

  double _currentScale = 1;
  double _dragOffset = 0;
  double _dragOpacity = 1;
  late final AnimationController _dragResetController;
  Animation<double>? _dragResetAnimation;

  RemoteScreenshotDto get _currentItem => widget.items[_currentIndex];

  @override
  void initState() {
    super.initState();
    _currentIndex = widget.initialIndex;
    _pageController = PageController(initialPage: widget.initialIndex);
    _dragResetController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 180),
    )..addListener(_onDragResetTick);
  }

  @override
  void dispose() {
    _dragResetController.dispose();
    _pageController.dispose();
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
      _currentScale = 1;
      _dragOffset = 0;
      _dragOpacity = 1;
    });
  }

  void _onPageScaleChanged(double scale) {
    final clamped = scale < 1 ? 1.0 : scale;
    if ((clamped - _currentScale).abs() < 0.01) return;
    setState(() => _currentScale = clamped);
  }

  bool get _canDragToDismiss => _currentScale <= 1.05;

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
                  Container(
                    margin: const EdgeInsets.only(top: 12),
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: Colors.grey,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  Expanded(
                    child: _RemoteDetailsTabs(
                      currentItem: _currentItem,
                      scrollController: scrollController,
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

  @override
  Widget build(BuildContext context) {
    final sync = context.read<SyncProvider>();
    final item = _currentItem;

    return Scaffold(
      backgroundColor: Colors.black.withOpacity(_dragOpacity),
      body: Stack(
        children: [
          GestureDetector(
            key: const Key('remote-viewer-drag-dismiss'),
            behavior: HitTestBehavior.opaque,
            onVerticalDragUpdate:
                _canDragToDismiss ? _onVerticalDragUpdate : null,
            onVerticalDragEnd: _canDragToDismiss ? _onVerticalDragEnd : null,
            child: Transform.translate(
              offset: Offset(0, _dragOffset),
              child: PageView.builder(
                controller: _pageController,
                physics: _currentScale > 1.05
                    ? const NeverScrollableScrollPhysics()
                    : const PageScrollPhysics(),
                onPageChanged: _onPageChanged,
                itemCount: widget.items.length,
                itemBuilder: (context, index) {
                  final remote = widget.items[index];
                  return _RemoteZoomableImage(
                    key: ValueKey('remote-image-${remote.assetId}'),
                    assetId: remote.assetId,
                    loader: () => sync.fetchRemoteFile(remote.assetId),
                    onScaleChanged: (scale) {
                      if (index == _currentIndex) _onPageScaleChanged(scale);
                    },
                  );
                },
              ),
            ),
          ),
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
                  CategoryAppBadge(
                    smartCategory: item.smartCategory,
                    sourceApp: item.sourceApp,
                  ),
                  const Spacer(),
                  Text(
                    '${_currentIndex + 1} / ${widget.items.length}',
                    style: const TextStyle(color: Colors.white),
                  ),
                  const Spacer(),
                  const SizedBox(width: 48),
                ],
              ),
            ),
          ),
          if (_showDetails) _buildDetailsSheet(),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: () => setState(() => _showDetails = !_showDetails),
        backgroundColor: Colors.black.withOpacity(0.7),
        child: Icon(
          _showDetails ? Icons.keyboard_arrow_down : Icons.keyboard_arrow_up,
          color: Colors.white,
        ),
      ),
    );
  }
}

class _RemoteDetailsTabs extends StatefulWidget {
  const _RemoteDetailsTabs({
    required this.currentItem,
    required this.scrollController,
  });

  final RemoteScreenshotDto currentItem;
  final ScrollController scrollController;

  @override
  State<_RemoteDetailsTabs> createState() => _RemoteDetailsTabsState();
}

class _RemoteDetailsTabsState extends State<_RemoteDetailsTabs>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;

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
        Expanded(
          child: TabBarView(
            controller: _tabController,
            children: [
              _RemoteOcrTextTab(
                currentItem: widget.currentItem,
                scrollController: widget.scrollController,
              ),
              _RemoteTagsNoteTab(currentItem: widget.currentItem),
            ],
          ),
        ),
      ],
    );
  }
}

class _RemoteOcrTextTab extends StatelessWidget {
  const _RemoteOcrTextTab({
    required this.currentItem,
    required this.scrollController,
  });

  final RemoteScreenshotDto currentItem;
  final ScrollController scrollController;

  Future<void> _copyText(BuildContext context) async {
    await Clipboard.setData(ClipboardData(text: currentItem.extractedText));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Text copied to clipboard')),
    );
  }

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
                onPressed: () => _copyText(context),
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
                        key: ValueKey('remote-ocr-link-$url'),
                        dense: true,
                        leading: const Icon(Icons.link, size: 20),
                        title: Text(
                          url,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: IconButton(
                          key: ValueKey('remote-copy-link-$url'),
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

class _RemoteTagsNoteTab extends StatelessWidget {
  const _RemoteTagsNoteTab({required this.currentItem});

  final RemoteScreenshotDto currentItem;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListView(
      padding: EdgeInsets.fromLTRB(
        16,
        16,
        16,
        16 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      children: [
        Text(
          'Tags',
          style: theme.textTheme.labelMedium?.copyWith(
            fontWeight: FontWeight.w600,
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 8),
        if (currentItem.tags.isEmpty)
          Text(
            'No tags on the remote device.',
            style: theme.textTheme.bodyMedium,
          )
        else
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: currentItem.tags
                .map((tag) => Chip(label: Text('#$tag')))
                .toList(),
          ),
        const SizedBox(height: 20),
        Text(
          'Note',
          style: theme.textTheme.labelMedium?.copyWith(
            fontWeight: FontWeight.w600,
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 8),
        SelectableText(
          currentItem.note.isEmpty
              ? 'No note on the remote device.'
              : currentItem.note,
          style: theme.textTheme.bodyMedium,
        ),
      ],
    );
  }
}

class _RemoteZoomableImage extends StatefulWidget {
  const _RemoteZoomableImage({
    super.key,
    required this.assetId,
    required this.loader,
    required this.onScaleChanged,
  });

  final String assetId;
  final Future<Uint8List> Function() loader;
  final ValueChanged<double> onScaleChanged;

  @override
  State<_RemoteZoomableImage> createState() => _RemoteZoomableImageState();
}

class _RemoteZoomableImageState extends State<_RemoteZoomableImage> {
  final TransformationController _transformationController =
      TransformationController();
  late Future<Uint8List> _future;
  double _scale = 1;

  @override
  void initState() {
    super.initState();
    _future = widget.loader();
    _transformationController.addListener(_handleTransform);
  }

  @override
  void didUpdateWidget(covariant _RemoteZoomableImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.assetId != widget.assetId) {
      _future = widget.loader();
    }
  }

  @override
  void dispose() {
    _transformationController.removeListener(_handleTransform);
    _transformationController.dispose();
    super.dispose();
  }

  void _handleTransform() {
    final scale = _transformationController.value.getMaxScaleOnAxis();
    if ((scale - _scale).abs() < 0.01) return;
    _scale = scale;
    widget.onScaleChanged(scale);
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Uint8List>(
      future: _future,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(
            child: CircularProgressIndicator(color: Colors.white),
          );
        }
        if (snapshot.hasError) {
          return Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.wifi_off,
                  color: Colors.white70,
                  size: 48,
                ),
                const SizedBox(height: 12),
                Text(
                  SyncProvider.friendlyError(snapshot.error!),
                  style: const TextStyle(color: Colors.white),
                ),
                const SizedBox(height: 8),
                TextButton(
                  onPressed: () => setState(() => _future = widget.loader()),
                  child: const Text('Retry'),
                ),
              ],
            ),
          );
        }
        final bytes = snapshot.data;
        if (bytes == null || bytes.isEmpty) {
          return const Center(
            child: Icon(Icons.broken_image, color: Colors.white54, size: 64),
          );
        }
        return InteractiveViewer(
          transformationController: _transformationController,
          minScale: 1,
          maxScale: 5,
          panEnabled: _scale > 1.05,
          child: Center(
            child: Image.memory(bytes, fit: BoxFit.contain),
          ),
        );
      },
    );
  }
}
