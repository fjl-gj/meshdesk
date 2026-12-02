import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import '../app_theme.dart';
import '../models/remote_device.dart';
import '../services/device_repository.dart';
import '../services/direct_bridge_client.dart';
import '../services/dock_alert_center.dart';
import '../services/link_parser.dart';
import '../services/official_connector.dart';
import '../widgets/add_device_sheet.dart';
import '../widgets/device_card.dart';
import '../widgets/edit_device_dialog.dart';
import '../widgets/empty_device_view.dart';
import '../widgets/home_header_widgets.dart';
import 'direct_workspace_screen.dart';
import 'scanner_screen.dart';
import 'settings_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.repo, this.embedded = false});
  final DeviceRepository repo;
  final bool embedded;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  ConnectionMode? _filter;
  final Map<String, BridgeHealthResult> _healthMap = {};

  @override
  void initState() {
    super.initState();
    widget.repo.addListener(_probeAllDevices);
    _probeAllDevices();
  }

  @override
  void dispose() {
    widget.repo.removeListener(_probeAllDevices);
    super.dispose();
  }

  Future<void> _probeAllDevices() async {
    final targets = widget.repo.devices
        .where((d) => d.mode == ConnectionMode.directBridge && d.hasE2ee)
        .toList();
    final offline = <String>{};
    await Future.wait(targets.map((d) async {
      final res = await DirectBridgeClient(d).checkHealth();
      if (!res.reachable) offline.add(d.id);
      if (!mounted) return;
      setState(() => _healthMap[d.id] = res);
    }));
    DockAlertCenter.instance.reportHostOffline(offline);
  }

  Future<void> _connect(RemoteDevice device) async {
    await widget.repo.markConnected(device.id);
    if (!mounted) return;
    if (device.mode == ConnectionMode.officialTunnel) {
      await _openOfficial(device.endpoint);
    } else {
      await Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => DirectWorkspaceScreen(device: device)),
      );
    }
  }

  Future<void> _openOfficial(String url) async {
    try {
      await OfficialConnector.open(context, url);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('未找到可用的 Chrome / Custom Tabs 浏览器')),
      );
    }
  }

  Future<void> _openScanner() async {
    final raw = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const ScannerScreen()),
    );
    if (raw == null || !mounted) return;
    await _openAddSheet(initialRaw: raw, autoConnect: true);
  }

  Future<void> _openAddSheet({
    String? initialRaw,
    bool autoConnect = false,
  }) async {
    final res = await showModalBottomSheet<AddDeviceResult>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => AddDeviceSheet(initialRaw: initialRaw),
    );
    if (res == null || !mounted) return;
    final device = await widget.repo.addOrUpdateFromParsed(
      res.parsed,
      customName: res.name,
      note: res.note,
      clientDeviceId: res.clientDeviceId,
      sharedKey: res.sharedKey,
    );
    if (autoConnect && mounted) await _connect(device);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return ListenableBuilder(
      listenable: widget.repo,
      builder: (context, _) {
        final all = widget.repo.devices;
        return Scaffold(
          appBar: AppBar(
            titleSpacing: 16,
            title: Text(
              'MeshDesk',
              style: TextStyle(
                color: p.textPrimary,
                fontSize: 19,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.3,
              ),
            ),
            actions: [
              if (widget.embedded)
                IconButton(
                  tooltip: '手动添加主机',
                  onPressed: () => _openAddSheet(),
                  icon: Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: p.surface,
                      borderRadius: BorderRadius.circular(11),
                      border: Border.all(color: p.border),
                    ),
                    child: Icon(Icons.add_rounded, size: 20, color: p.textPrimary),
                  ),
                )
              else
                IconButton(
                  tooltip: '设置',
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => SettingsScreen(repo: widget.repo),
                    ),
                  ),
                  icon: Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: p.surface,
                      borderRadius: BorderRadius.circular(11),
                      border: Border.all(color: p.border),
                    ),
                    child: Icon(Icons.tune_rounded, size: 18, color: p.textPrimary),
                  ),
                ),
              const SizedBox(width: 8),
            ],
          ),
          body: !widget.repo.isLoaded
              ? const Center(child: CircularProgressIndicator())
              : all.isEmpty
                  ? EmptyDeviceView(
                      onScan: _openScanner,
                      onManualAdd: () => _openAddSheet(),
                      onOpenDashboard: () =>
                          _openOfficial(LinkParser.officialDashboardUrl),
                    )
                  : _buildDeviceBody(all),
        );
      },
    );
  }

  Widget _buildDeviceBody(List<RemoteDevice> all) {
    final hasOfficial = all.any((d) => d.mode == ConnectionMode.officialTunnel);
    final hasDirect = all.any((d) => d.mode == ConnectionMode.directBridge);
    final showFilter = hasOfficial && hasDirect;
    final filtered = (!showFilter || _filter == null)
        ? all
        : all.where((d) => d.mode == _filter).toList();

    return Stack(
      children: [
        RefreshIndicator(
          onRefresh: _probeAllDevices,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 108),
            children: [
              if (showFilter) ...[
                ModeFilterBar(
                  selected: _filter,
                  onChanged: (m) => setState(() => _filter = m),
                ),
                const SizedBox(height: 12),
              ],
              for (final device in filtered)
                DeviceCard(
                  device: device,
                  online: _healthMap[device.id]?.reachable,
                  latencyMs: _healthMap[device.id]?.latencyMs,
                  onConnect: () => _connect(device),
                  onTogglePin: () => widget.repo.togglePin(device.id),
                  onEdit: () async {
                    final res = await showEditDeviceDialog(context, device);
                    if (res != null) {
                      await widget.repo.rename(device.id, res.name, note: res.note);
                    }
                  },
                  onCopyLink: () async {
                    await Clipboard.setData(ClipboardData(text: device.endpoint));
                    if (!mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('已复制连接地址')),
                    );
                  },
                  onDelete: () => widget.repo.remove(device.id),
                ),
            ],
          ),
        ),
        if (!widget.embedded)
          Positioned(
            left: 0,
            right: 0,
            bottom: 20,
            child: Center(
              child: FloatingActionDock(
                onScan: _openScanner,
                onManualAdd: () => _openAddSheet(),
              ),
            ),
          ),
      ],
    );
  }
}
