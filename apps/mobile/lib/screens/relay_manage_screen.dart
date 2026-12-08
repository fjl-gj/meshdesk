import 'package:material_ui/material_ui.dart';
import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../models/relay_server.dart';
import '../models/remote_device.dart';
import '../services/app_updater.dart';
import '../services/device_repository.dart';
import '../services/direct_bridge_client.dart';
import '../services/dock_alert_center.dart';
import '../services/relay_repository.dart';
import '../widgets/relay_edit_dialog.dart';
import '../widgets/relay_server_card.dart';

class RelayManageScreen extends StatefulWidget {
  const RelayManageScreen({
    super.key,
    required this.repo,
    this.deviceRepo,
  });

  final RelayRepository repo;
  final DeviceRepository? deviceRepo;

  @override
  State<RelayManageScreen> createState() => _RelayManageScreenState();
}

class _RelayManageScreenState extends State<RelayManageScreen> {
  final Map<String, RelayProbeResult> _probes = {};
  final Set<String> _busy = {};
  String _latestRelayVersion = '';

  @override
  void initState() {
    super.initState();
    _probeAll();
    _fetchRelayLatest();
  }

  Future<void> _fetchRelayLatest() async {
    try {
      final info = await AppUpdater.checkLatest();
      if (!mounted) return;
      setState(() => _latestRelayVersion = info.relayVersion);
    } catch (_) {}
  }

  Future<void> _probeAll() async {
    _fetchRelayLatest();
    for (final r in widget.repo.relays) {
      _probeOne(r);
    }
  }

  Future<void> _probeOne(RelayServer server) async {
    setState(() => _busy.add(server.id));
    final res = await RelayRepository.probe(server);
    if (!mounted) return;
    setState(() {
      _probes[server.id] = res;
      _busy.remove(server.id);
    });
    _syncRelayAlerts();
  }

  void _syncRelayAlerts() {
    final issues = <String>{};
    for (final r in widget.repo.relays) {
      final pr = _probes[r.id];
      if (pr != null && (!pr.online || (pr.code.isNotEmpty && pr.code != 'ok'))) {
        issues.add(r.id);
      }
    }
    DockAlertCenter.instance.reportRelayIssues(issues);
  }

  Future<void> _syncFromBridge() async {
    final devs = (widget.deviceRepo?.devices ?? const [])
        .where((d) =>
            d.mode == ConnectionMode.directBridge &&
            (d.sharedKey?.isNotEmpty ?? false))
        .toList();
    if (devs.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请先扫码配对至少一台电脑主机')),
      );
      return;
    }
    var total = 0;
    for (final d in devs) {
      try {
        final items = await DirectBridgeClient(d).listRelays();
        total += await widget.repo.mergeFromBridge(items);
      } catch (_) {}
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(total > 0 ? '已从电脑端同步 $total 条中继配置' : '未同步到新的中继配置')),
    );
    _probeAll();
  }

  Future<void> _addOrEdit([RelayServer? existing]) async {
    final res = await showRelayEditDialog(context, initial: existing);
    if (res == null) return;
    await widget.repo.upsert(res);
    _probeOne(res);
  }

  Future<void> _updateRelay(RelayServer server) async {
    setState(() => _busy.add(server.id));
    try {
      final msg = await RelayRepository.remoteUpdate(server);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
      await Future.delayed(const Duration(seconds: 3));
      if (mounted) _probeOne(server);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
      );
      setState(() => _busy.remove(server.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return ListenableBuilder(
      listenable: widget.repo,
      builder: (context, _) {
        final list = widget.repo.relays;
        return Scaffold(
          appBar: AppBar(
            title: Text(S.t('云端中继', 'Cloud Relays')),
            actions: [
              IconButton(
                tooltip: S.t('从电脑同步中继', 'Sync relays from desktop'),
                icon: const Icon(Icons.cloud_download_outlined),
                onPressed: _syncFromBridge,
              ),
              IconButton(
                tooltip: S.t('刷新状态', 'Refresh status'),
                icon: const Icon(Icons.refresh_rounded),
                onPressed: _probeAll,
              ),
              IconButton(
                tooltip: S.t('添加云端中继', 'Add Cloud Relay'),
                icon: const Icon(Icons.add_rounded),
                onPressed: () => _addOrEdit(),
              ),
            ],
          ),
          body: list.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(32, 0, 32, 96),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.cloud_off_rounded, size: 44, color: p.textSecondary),
                        const SizedBox(height: 12),
                        Text(
                          S.t('暂无云端中继服务器', 'No Cloud Relay Servers'),
                          style: TextStyle(color: p.textPrimary, fontSize: 16, fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          S.t(
                            '扫码添加通过中继连接的主机后会自动录入，也可以手动添加管理。',
                            'Relays are added automatically when pairing via cloud relay, or you can add one manually.',
                          ),
                          textAlign: TextAlign.center,
                          style: TextStyle(color: p.textSecondary, fontSize: 13),
                        ),
                        const SizedBox(height: 16),
                        FilledButton.icon(
                          onPressed: () => _addOrEdit(),
                          icon: const Icon(Icons.add_rounded, size: 18),
                          label: Text(S.t('添加云端中继', 'Add Cloud Relay')),
                        ),
                      ],
                    ),
                  ),
                )
              : RefreshIndicator(
                  onRefresh: _probeAll,
                  child: ListView.separated(
                    padding: EdgeInsets.fromLTRB(
                      16,
                      12,
                      16,
                      MediaQuery.paddingOf(context).bottom + 24,
                    ),
                    itemCount: list.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 12),
                    itemBuilder: (_, i) => _buildCard(list[i], p),
                  ),
                ),
        );
      },
    );
  }

  Future<void> _confirmDelete(RelayServer server) async {
    final name = cleanRelayDisplayName(server.name, server.normalizedUrl);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(S.t('删除云端中继', 'Delete Relay Server')),
        content: Text(S.t('确认移除「$name」吗？', 'Remove "$name"?')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(S.t('取消', 'Cancel')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(S.t('删除', 'Delete')),
          ),
        ],
      ),
    );
    if (ok == true) {
      await widget.repo.remove(server.id);
    }
  }

  Widget _buildCard(RelayServer server, AppPalette p) {
    return RelayServerCard(
      server: server,
      probe: _probes[server.id],
      loading: _busy.contains(server.id),
      latestRelayVersion: _latestRelayVersion,
      onProbe: () => _probeOne(server),
      onUpdate: () => _updateRelay(server),
      onEdit: () => _addOrEdit(server),
      onDelete: () => _confirmDelete(server),
    );
  }
}
