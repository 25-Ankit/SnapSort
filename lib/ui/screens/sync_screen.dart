// Phase 4 sync UI: Host Mode QR, Client Mode scanner/manual pairing, and the
// remote device gallery with save / push / delete actions.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:snap_index/data/models/screenshot_item.dart';
import 'package:snap_index/data/models/sync_session.dart';
import 'package:snap_index/state/screenshot_provider.dart';
import 'package:snap_index/state/sync_provider.dart';

class SyncScreen extends StatefulWidget {
  const SyncScreen({super.key});

  @override
  State<SyncScreen> createState() => _SyncScreenState();
}

class _SyncScreenState extends State<SyncScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;

  final _ipController = TextEditingController();
  final _portController = TextEditingController();
  final _tokenController = TextEditingController();
  final _payloadController = TextEditingController();
  final _searchController = TextEditingController();

  Timer? _searchDebounce;
  MobileScannerController? _scannerController;
  bool _scannerActive = false;

  List<RemoteScreenshotDto> _remoteItems = const [];
  bool _loadingRemote = false;
  String? _remoteError;
  String _remoteQuery = '';
  String? _remoteCategory;
  String? _remoteApp;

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
      final items = await sync.fetchRemoteScreenshots(
        query: _remoteQuery,
        category: _remoteCategory,
        app: _remoteApp,
      );
      if (!mounted) return;
      setState(() => _remoteItems = items);
    } catch (error) {
      if (!mounted) return;
      setState(() => _remoteError = '$error');
    } finally {
      if (mounted) setState(() => _loadingRemote = false);
    }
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
    final sync = context.read<SyncProvider>();
    await showDialog<void>(
      context: context,
      builder: (context) => Dialog(
        backgroundColor: Colors.black,
        insetPadding: const EdgeInsets.all(12),
        child: Stack(
          children: [
            SizedBox(
              width: double.infinity,
              height: MediaQuery.of(context).size.height * 0.8,
              child: _RemoteFullImage(
                loader: () => sync.fetchRemoteFile(item.assetId),
              ),
            ),
            Positioned(
              top: 4,
              right: 4,
              child: IconButton(
                icon: const Icon(Icons.close, color: Colors.white),
                style: IconButton.styleFrom(
                  backgroundColor: Colors.black54,
                ),
                onPressed: () => Navigator.pop(context),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _saveRemote(RemoteScreenshotDto item) async {
    final sync = context.read<SyncProvider>();
    final local = context.read<ScreenshotProvider>();
    try {
      await sync.saveRemoteScreenshot(item);
      if (!mounted) return;
      _showMessage('Saved to this device');
      unawaited(local.refresh());
    } catch (error) {
      if (mounted) _showMessage('Save failed: $error');
    }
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
      if (mounted) _showMessage('Delete failed: $error');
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
      if (mounted) _showMessage('Push failed: $error');
    }
  }

  @override
  Widget build(BuildContext context) {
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
                        color: Colors.green.shade600,
                      ),
                      const SizedBox(width: 8),
                      Text(
                        'Hosting as ${session.device}',
                        style: Theme.of(context).textTheme.titleMedium?.copyWith(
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

    final apps = <String>{
      for (final item in _remoteItems)
        if (item.sourceApp.trim().isNotEmpty) item.sourceApp,
    }.toList()
      ..sort();
    // Keep the selected value valid while a filtered result set is loading.
    if (_remoteApp != null && !apps.contains(_remoteApp)) {
      apps.insert(0, _remoteApp!);
    }

    return Column(
      children: [
        Material(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
            child: Column(
              children: [
                Row(
                  children: [
                    const Icon(Icons.devices, size: 20),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '${sync.remoteDevice ?? 'Remote Device'} · '
                        '${sync.remoteCount} items',
                        style: Theme.of(context).textTheme.labelLarge,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    IconButton(
                      tooltip: 'Refresh',
                      onPressed:
                          _loadingRemote ? null : () => unawaited(_loadRemote()),
                      icon: const Icon(Icons.refresh),
                    ),
                    IconButton(
                      tooltip: 'Push local screenshot',
                      onPressed: _pushLocalScreenshot,
                      icon: const Icon(Icons.upload_file),
                    ),
                  ],
                ),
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
                                _remoteApp = value == null || value == 'All Apps'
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
              ],
            ),
          ),
        ),
        if (_remoteError != null)
          Padding(
            padding: const EdgeInsets.all(12),
            child: _buildErrorCard(_remoteError!),
          ),
        Expanded(
          child: _loadingRemote && _remoteItems.isEmpty
              ? const Center(child: CircularProgressIndicator())
              : RefreshIndicator(
                  onRefresh: _loadRemote,
                  child: _remoteItems.isEmpty
                      ? ListView(
                          children: const [
                            SizedBox(height: 80),
                            Center(child: Text('No remote screenshots found.')),
                          ],
                        )
                      : GridView.builder(
                          padding: const EdgeInsets.all(12),
                          physics: const AlwaysScrollableScrollPhysics(),
                          gridDelegate:
                              SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount:
                                MediaQuery.of(context).size.width < 600 ? 2 : 3,
                            crossAxisSpacing: 10,
                            mainAxisSpacing: 10,
                            childAspectRatio: 0.72,
                          ),
                          itemCount: _remoteItems.length,
                          itemBuilder: (context, index) {
                            final item = _remoteItems[index];
                            return _RemoteTile(
                              item: item,
                              thumbnailLoader: () =>
                                  sync.fetchRemoteThumbnail(item.assetId),
                              onView: () => _viewRemote(item),
                              onSave: () => _saveRemote(item),
                              onDelete: () => _deleteRemote(item),
                            );
                          },
                        ),
                ),
        ),
      ],
    );
  }

  Widget _buildErrorCard(String message) {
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

class _RemoteFullImage extends StatefulWidget {
  const _RemoteFullImage({required this.loader});

  final Future<Uint8List> Function() loader;

  @override
  State<_RemoteFullImage> createState() => _RemoteFullImageState();
}

class _RemoteFullImageState extends State<_RemoteFullImage> {
  late Future<Uint8List> _future;

  @override
  void initState() {
    super.initState();
    _future = widget.loader();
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
        final bytes = snapshot.data;
        if (bytes == null || bytes.isEmpty) {
          return const Center(
            child: Icon(Icons.broken_image, color: Colors.white54, size: 64),
          );
        }
        return InteractiveViewer(
          minScale: 1,
          maxScale: 5,
          child: Center(
            child: Image.memory(bytes, fit: BoxFit.contain),
          ),
        );
      },
    );
  }
}
