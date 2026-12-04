import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../app_theme.dart';
import '../models/relay_server.dart';
import '../models/remote_device.dart';
import '../services/app_updater.dart';
import '../services/device_repository.dart';
import '../services/direct_bridge_client.dart';
import '../services/dock_alert_center.dart';
import '../services/relay_repository.dart';
import '../widgets/relay_edit_dialog.dart';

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
            title: const Text('云端中继'),
            actions: [
              IconButton(
                tooltip: '从电脑同步中继',
                icon: const Icon(Icons.cloud_download_outlined),
                onPressed: _syncFromBridge,
              ),
              IconButton(
                tooltip: '刷新状态',
                icon: const Icon(Icons.refresh_rounded),
                onPressed: _probeAll,
              ),
              IconButton(
                tooltip: '添加云端中继',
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
                        Text('暂无云端中继服务器', style: TextStyle(color: p.textPrimary, fontSize: 16, fontWeight: FontWeight.w600)),
                        const SizedBox(height: 6),
                        Text('扫码添加通过中继连接的主机后会自动录入，也可以手动添加管理。', textAlign: TextAlign.center, style: TextStyle(color: p.textSecondary, fontSize: 13)),
                        const SizedBox(height: 16),
                        FilledButton.icon(
                          onPressed: () => _addOrEdit(),
                          icon: const Icon(Icons.add_rounded, size: 18),
                          label: const Text('添加云端中继'),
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

  Widget _buildCard(RelayServer server, AppPalette p) {
    final pr = _probes[server.id];
    final loading = _busy.contains(server.id);
    final online = pr?.online ?? false;
    final statusColor = pr == null ? p.textSecondary : (online ? p.onlineGreen : p.danger);
    final statusText = loading
        ? '探测中...'
        : (pr == null
            ? '未探测'
            : (online
                ? '在线 · ${pr.latencyMs ?? 0}ms${pr.version.isNotEmpty ? ' · v${pr.version}' : ''}'
                : '离线'));

    return ShadCard(
      padding: const EdgeInsets.all(15),
      radius: BorderRadius.circular(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(color: statusColor, shape: BoxShape.circle),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  server.name,
                  style: TextStyle(color: p.textPrimary, fontSize: 14.5, fontWeight: FontWeight.w600),
                ),
              ),
              Text(statusText, style: TextStyle(color: statusColor, fontSize: 11.5, fontWeight: FontWeight.w500)),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            server.normalizedUrl,
            style: TextStyle(
              color: p.textSecondary,
              fontSize: 12,
              fontFamily: AppTheme.monoFamily,
              fontFamilyFallback: AppTheme.fontFallback,
            ),
          ),
          if (pr != null && pr.diagnosis.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              pr.diagnosis,
              style: TextStyle(
                color: pr.online ? (pr.code == 'ok' ? p.onlineGreen : p.textSecondary) : p.danger,
                fontSize: 12,
              ),
            ),
          ],
          if (pr != null && pr.online && pr.nodes.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: pr.nodes
                  .map((n) => ShadBadge.secondary(
                        child: Text(
                          '节点: ${n.id}',
                          style: const TextStyle(fontSize: 11),
                        ),
                      ))
                  .toList(),
            ),
          ],
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: ShadButton.outline(
                  size: ShadButtonSize.sm,
                  enabled: !loading,
                  onPressed: () => _probeOne(server),
                  child: const Text('探测'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _buildUpdateButton(server, pr, loading),
              ),
              ShadButton.ghost(
                size: ShadButtonSize.sm,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                onPressed: () => _addOrEdit(server),
                child: Icon(LucideIcons.pencil, size: 16, color: p.textSecondary),
              ),
              ShadButton.ghost(
                size: ShadButtonSize.sm,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                onPressed: () => widget.repo.remove(server.id),
                child: Icon(LucideIcons.trash2, size: 16, color: p.danger),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildUpdateButton(RelayServer server, RelayProbeResult? pr, bool loading) {
    if (pr != null && !pr.remoteUpdateEnabled) {
      return const ShadButton.outline(
        size: ShadButtonSize.sm,
        enabled: false,
        child: Text('已禁升级'),
      );
    }
    final hasUpdate = pr != null &&
        pr.online &&
        pr.version.isNotEmpty &&
        _latestRelayVersion.isNotEmpty &&
        AppUpdater.isNewer(_latestRelayVersion, pr.version);
    if (hasUpdate) {
      return ShadButton(
        size: ShadButtonSize.sm,
        enabled: !loading,
        onPressed: () => _updateRelay(server),
        child: Text('升级 v$_latestRelayVersion'),
      );
    }
    return ShadButton.outline(
      size: ShadButtonSize.sm,
      enabled: !loading && !(pr != null && pr.online && _latestRelayVersion.isNotEmpty),
      onPressed: () => _updateRelay(server),
      child: Text(pr != null && pr.online && _latestRelayVersion.isNotEmpty ? '已是最新' : '远程升级'),
    );
  }
}
