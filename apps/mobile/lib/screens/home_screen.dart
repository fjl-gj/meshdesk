import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../models/remote_device.dart';
import '../services/device_repository.dart';
import '../services/direct_bridge_client.dart';
import '../services/dock_alert_center.dart';
import '../services/official_connector.dart';
import '../services/relay_repository.dart';
import '../widgets/add_device_sheet.dart';
import '../widgets/device_card.dart';
import '../widgets/edit_device_dialog.dart';
import '../widgets/empty_device_view.dart';
import '../widgets/home_header_widgets.dart';
import '../widgets/official_remote_panel.dart';
import '../widgets/remote_qr_relay_sheet.dart';
import 'direct_workspace_screen.dart';
import 'relay_manage_screen.dart';
import 'scanner_screen.dart';
import 'settings_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.repo,
    this.relayRepo,
    this.embedded = false,
    this.sectionNotifier,
  });
  final DeviceRepository repo;
  final RelayRepository? relayRepo;
  final bool embedded;
  final ValueNotifier<int>? sectionNotifier;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _sectionIndex = 0;
  final Map<String, BridgeHealthResult> _healthMap = {};

  @override
  void initState() {
    super.initState();
    _sectionIndex = widget.sectionNotifier?.value ?? 0;
    widget.sectionNotifier?.addListener(_onExternalSectionChanged);
    widget.repo.addListener(_probeAllDevices);
    _probeAllDevices();
  }

  @override
  void dispose() {
    widget.sectionNotifier?.removeListener(_onExternalSectionChanged);
    widget.repo.removeListener(_probeAllDevices);
    super.dispose();
  }

  void _onExternalSectionChanged() {
    final next = widget.sectionNotifier?.value ?? 0;
    if (mounted && next != _sectionIndex) {
      setState(() => _sectionIndex = next);
    }
  }

  void _setSection(int next) {
    if (widget.sectionNotifier != null) {
      widget.sectionNotifier!.value = next;
    }
    if (_sectionIndex != next) {
      setState(() => _sectionIndex = next);
    }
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
    if (mounted) {
      _setSection(device.mode == ConnectionMode.officialTunnel ? 1 : 0);
    }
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
              if (widget.relayRepo != null)
                IconButton(
                  tooltip: S.t('云端中继', 'Cloud Relays'),
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => RelayManageScreen(
                        repo: widget.relayRepo!,
                        deviceRepo: widget.repo,
                      ),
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
                    child: Icon(LucideIcons.cloud, size: 18, color: p.textPrimary),
                  ),
                ),
              if (widget.embedded)
                IconButton(
                  tooltip: S.t('手动添加主机', 'Add Host'),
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
              : _buildDeviceBody(all),
        );
      },
    );
  }

  Future<void> _editDevice(RemoteDevice device) async {
    final res = await showEditDeviceDialog(context, device);
    if (res != null) {
      await widget.repo.rename(device.id, res.name, note: res.note);
    }
  }

  Future<void> _copyLink(RemoteDevice device) async {
    await Clipboard.setData(ClipboardData(text: device.endpoint));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已复制连接地址')),
    );
  }

  Widget _buildDeviceBody(List<RemoteDevice> all) {
    final direct =
        all.where((d) => d.mode == ConnectionMode.directBridge).toList();
    final official =
        all.where((d) => d.mode == ConnectionMode.officialTunnel).toList();

    return Stack(
      children: [
        Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
              child: HostSectionTabs(
                index: _sectionIndex,
                bridgeCount: direct.length,
                officialCount: official.length,
                onChanged: _setSection,
              ),
            ),
            Expanded(
              child: _sectionIndex == 0
                  ? (direct.isEmpty
                      ? EmptyDeviceView(
                          onScan: _openScanner,
                          onManualAdd: () => _openAddSheet(),
                        )
                      : RefreshIndicator(
                          onRefresh: _probeAllDevices,
                          child: ListView(
                            padding: const EdgeInsets.fromLTRB(16, 4, 16, 108),
                            children: [
                              for (final device in direct)
                                DeviceCard(
                                  device: device,
                                  online: _healthMap[device.id]?.reachable,
                                  latencyMs: _healthMap[device.id]?.latencyMs,
                                  onConnect: () => _connect(device),
                                  onTogglePin: () =>
                                      widget.repo.togglePin(device.id),
                                  onEdit: () => _editDevice(device),
                                  onCopyLink: () => _copyLink(device),
                                  onQrRelay: () =>
                                      showRemoteQrRelaySheet(context, device),
                                  onDelete: () => widget.repo.remove(device.id),
                                ),
                            ],
                          ),
                        ))
                  : OfficialRemotePanel(
                      devices: official,
                      onOpenUrl: _openOfficial,
                      onScan: _openScanner,
                      onManualAdd: () => _openAddSheet(),
                      onConnectDevice: _connect,
                      onTogglePin: (d) => widget.repo.togglePin(d.id),
                      onEdit: _editDevice,
                      onCopyLink: _copyLink,
                      onDelete: (d) => widget.repo.remove(d.id),
                    ),
            ),
          ],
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
