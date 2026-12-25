import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../models/remote_device.dart';
import '../services/device_repository.dart';
import '../services/cloud_account_service.dart';
import '../services/session_watch_service.dart';
import '../services/official_connector.dart';
import '../services/relay_repository.dart';
import '../widgets/add_device_sheet.dart';
import '../widgets/device_card.dart';
import '../widgets/edit_device_dialog.dart';
import '../widgets/empty_device_view.dart';
import '../widgets/home_header_widgets.dart';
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

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  final _cloud = CloudAccountService.instance;
  final _watch = SessionWatchService.instance;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _probeAllDevices();
    }
  }

  Future<void> _probeAllDevices() async {
    await Future.wait([_cloud.refreshHosts(), _watch.pollNow()]);
  }

  Future<void> _unbind(String id, String name) async {
    final generation = _cloud.generation;
    final ok = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: Text(S.t('从账号解绑 $name？', 'Unbind $name?')),
      content: Text(S.t('只移除账号目录记录。已配对设备仍可连接，请在电脑端撤销访问权限。',
        'This removes the directory entry. Revoke paired devices separately on the PC.')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: Text(S.t('取消','Cancel'))),
        TextButton(onPressed: () => Navigator.pop(ctx,true), child: Text(S.t('解绑','Unbind'))),
      ],
    ));
    if (ok != true || !mounted || generation != _cloud.generation) return;
    try {
      await _cloud.unbindHost(id);
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(S.t('解绑失败，请重试','Could not unbind this PC'))));
    }
  }

  Future<void> _removeLocal(RemoteDevice device) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(S.t('移除「${device.name}」？', 'Remove ${device.name}?')),
        content: Text(S.t('从这台手机移除连接和缓存。账号中的主机记录不变。',
          'Remove the connection and cached history from this phone. The account entry stays available.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(S.t('取消', 'Cancel'))),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text(S.t('移除', 'Remove'))),
        ],
      ),
    );
    if (ok == true && mounted && widget.repo.devices.any((d) =>
        d.id == device.id && d.clientDeviceId == device.clientDeviceId && d.sharedKey == device.sharedKey)) {
      await widget.repo.remove(device.id);
    }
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
      if (mounted) _probeAllDevices();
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

  Future<void> _openScanner({String? expectedHostId}) async {
    final raw = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const ScannerScreen()),
    );
    if (raw == null || !mounted) return;
    await _openAddSheet(initialRaw: raw, autoConnect: true, expectedHostId: expectedHostId);
  }

  Future<void> _openAddSheet({
    String? initialRaw,
    String? expectedHostId,
    bool autoConnect = false,
  }) async {
    final res = await showModalBottomSheet<AddDeviceResult>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => AddDeviceSheet(initialRaw: initialRaw, expectedHostId: expectedHostId),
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
      listenable: Listenable.merge([widget.repo, _watch, _cloud]),
      builder: (context, _) {
        final all = widget.repo.displayDevices;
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
    final paired = {for (final d in all) if (d.hasE2ee) d.instanceId};
    final cloudHosts = {for (final host in _cloud.hosts) host.id: host};
    final pending = cloudHosts.values.where((host) => !paired.contains(host.id)).toList();
    final names = <String, int>{};
    for (final host in _cloud.hosts) {
      names.update(host.name, (n) => n + 1, ifAbsent: () => 1);
    }
    String hostLabel(String name, String id) => names[name] == 1
        ? name : '$name · ${DeviceRepository.shortHostId(id)}';
    return Stack(
      children: [
        if (all.isEmpty && _cloud.hosts.isEmpty)
          EmptyDeviceView(
            onScan: _openScanner,
            onManualAdd: () => _openAddSheet(),
          )
        else
          RefreshIndicator(
            onRefresh: _probeAllDevices,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: EdgeInsets.fromLTRB(16, 8, 16, widget.embedded ? context.dockInset : 108),
              children: [
                if (pending.isNotEmpty) ...[
                  ExpansionTile(
                    initiallyExpanded: true,
                    tilePadding: EdgeInsets.zero,
                    title: Text(S.t('待配对的账号主机 (${pending.length})', 'Unpaired PCs (${pending.length})'), style: AppLayout.item),
                    children: [
                      for (final host in pending)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.computer_outlined),
                          title: Text(hostLabel(host.name, host.id)),
                          subtitle: Text(S.t('扫码配对', 'Scan to pair')),
                          onTap: () => _openScanner(expectedHostId: host.id),
                          trailing: IconButton(
                            tooltip: S.t('从账号解绑','Unbind from account'),
                            icon: const Icon(Icons.link_off),
                            onPressed: () => _unbind(host.id, hostLabel(host.name, host.id)),
                          ),
                        ),
                    ],
                  ),
                ],
                for (final device in all)
                  DeviceCard(
                    device: device,
                    online: _watch.healthOf(device.id)?.reachable,
                    connectionIssue: _watch.healthOf(device.id)?.failure?.label,
                    latencyMs: _watch.healthOf(device.id)?.latencyMs,
                    onConnect: () => _connect(device),
                    onRetry: _probeAllDevices,
                    onTogglePin: () => widget.repo.togglePin(device.id),
                    onEdit: () => _editDevice(widget.repo.devices.firstWhere((d) => d.id == device.id)),
                    onCopyLink: () => _copyLink(device),
                    onQrRelay: device.mode == ConnectionMode.directBridge
                        ? () => showRemoteQrRelaySheet(context, device)
                        : null,
                    onDelete: () => _removeLocal(device),
                    onUnbind: device.hasE2ee && cloudHosts.containsKey(device.instanceId)
                        ? () => _unbind(device.instanceId!, device.name)
                        : null,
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
