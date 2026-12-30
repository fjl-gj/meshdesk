import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../models/bridge_models.dart';
import '../services/app_preferences.dart';
import '../services/bridge_event_bus.dart';
import '../services/direct_bridge_client.dart';
import '../services/prompt_delivery.dart';

class BridgeDiagnosticsScreen extends StatefulWidget {
  const BridgeDiagnosticsScreen({super.key, required this.client});

  final DirectBridgeClient client;

  @override
  State<BridgeDiagnosticsScreen> createState() =>
      _BridgeDiagnosticsScreenState();
}

class _BridgeDiagnosticsScreenState extends State<BridgeDiagnosticsScreen> {
  BridgeDiagnosticsSnapshot? _snap;
  bool _loading = true;
  bool _onlyErrors = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final snap = await widget.client.getDiagnostics();
      if (!mounted) return;
      setState(() {
        _snap = snap;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  String _formatUptime(int sec) {
    if (sec < 60) return '${sec}s';
    final mins = sec ~/ 60;
    if (mins < 60) return '${mins}m ${sec % 60}s';
    final hrs = mins ~/ 60;
    if (hrs < 24) return '${hrs}h ${mins % 60}m';
    return '${hrs ~/ 24}d ${hrs % 24}h';
  }

  String _formatClock(DateTime? dt) {
    if (dt == null) return '--:--:--';
    final l = dt.toLocal();
    final h = l.hour.toString().padLeft(2, '0');
    final m = l.minute.toString().padLeft(2, '0');
    final s = l.second.toString().padLeft(2, '0');
    return '$h:$m:$s';
  }

  List<BridgeDiagLog> _logs(BridgeDiagnosticsSnapshot? snap) {
    final entries = [...?snap?.logs, ...PromptDelivery.recent(widget.client.device)];
    entries.sort((a, b) => (b.at?.millisecondsSinceEpoch ?? 0)
        .compareTo(a.at?.millisecondsSinceEpoch ?? 0));
    return entries;
  }

  Future<void> _copyReport() async {
    final snap = _snap;
    final logs = _logs(snap);
    final buf = StringBuffer()..writeln('MeshDesk Bridge Diagnostics');
    if (snap != null) {
      buf
        ..writeln('Host: ${snap.deviceName} (v${snap.version})')
        ..writeln('Platform: ${snap.goos}/${snap.goarch} · Uptime: ${_formatUptime(snap.uptimeSec)}')
        ..writeln('SSE Bus: ${BridgeEventBus.forDevice(widget.client.device.id).connected ? "connected" : "fallback"}')
        ..writeln('Runs: ${snap.activeRuns} · Queued: ${snap.queuedTurns} · Approvals: ${snap.pendingApprovals}');
    }
    buf.writeln('Recent Logs (${logs.length}):');
    for (final l in logs.take(30)) {
      buf.writeln(
        '[${_formatClock(l.at)}] ${l.ok ? "OK" : "ERR"} ${l.trace.isNotEmpty ? l.trace : '${l.provider}/${l.model}'} '
        '${l.action} (${l.elapsedMs}ms)${l.error.isNotEmpty ? " -> ${l.error}" : ""}',
      );
    }
    await Clipboard.setData(ClipboardData(text: buf.toString()));
    AppPreferences.instance.hapticLight();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(S.t('已复制诊断报告到剪贴板', 'Diagnostics report copied'))),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final snap = _snap;

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: Text(
          S.t('主机诊断日志', 'Bridge Diagnostics'),
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        ),
        actions: [
          if (snap != null || PromptDelivery.recent(widget.client.device).isNotEmpty)
            IconButton(
              tooltip: S.t('复制报告', 'Copy report'),
              onPressed: _copyReport,
              icon: const Icon(LucideIcons.copy, size: 18),
            ),
          IconButton(
            tooltip: S.t('刷新', 'Refresh'),
            onPressed: _loading ? null : _refresh,
            icon: const Icon(LucideIcons.refreshCw, size: 18),
          ),
        ],
      ),
      body: _buildBody(p, snap),
    );
  }

  Widget _buildBody(AppPalette p, BridgeDiagnosticsSnapshot? snap) {
    final all = _logs(snap);
    if (_loading && snap == null && all.isEmpty) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    if (_error != null && snap == null && all.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(LucideIcons.circleAlert, size: 32, color: p.danger),
              const SizedBox(height: 10),
              Text(_error!, textAlign: TextAlign.center, style: TextStyle(color: p.textSecondary)),
              const SizedBox(height: 12),
              OutlinedButton(onPressed: _refresh, child: Text(S.t('重试', 'Retry'))),
            ],
          ),
        ),
      );
    }
    final logs = all
        .where((l) => !_onlyErrors || !l.ok)
        .toList();
    final errCount = all.where((l) => !l.ok).length;

    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 24),
        children: [
          if (snap != null)
            _buildOverviewCard(p, snap)
          else
            Text(S.t('仅显示本机发送记录', 'Showing phone delivery logs only'),
                style: TextStyle(color: p.textSecondary)),
          const SizedBox(height: 12),
          Row(
            children: [
              ChoiceChip(
                label: Text(S.t('全部 (${all.length})', 'All (${all.length})')),
                selected: !_onlyErrors,
                onSelected: (_) => setState(() => _onlyErrors = false),
              ),
              const SizedBox(width: 8),
              ChoiceChip(
                label: Text(S.t('仅报错 ($errCount)', 'Errors ($errCount)')),
                selected: _onlyErrors,
                onSelected: (_) => setState(() => _onlyErrors = true),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (logs.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 40),
              child: Center(
                child: Text(
                  _onlyErrors
                      ? S.t('暂无报错记录，运行良好', 'No error logs — looking healthy')
                      : S.t('暂无调用日志', 'No diagnostic logs yet'),
                  style: TextStyle(color: p.textSecondary, fontSize: 13),
                ),
              ),
            )
          else
            for (final log in logs) _buildLogCard(p, log),
        ],
      ),
    );
  }

  Widget _buildOverviewCard(AppPalette p, BridgeDiagnosticsSnapshot snap) {
    final sseOk = BridgeEventBus.forDevice(widget.client.device.id).connected;
    return ShadCard(
      padding: const EdgeInsets.all(14),
      radius: BorderRadius.circular(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(LucideIcons.server, size: 16, color: p.brandStart),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${snap.deviceName} · v${snap.version}',
                  style: TextStyle(
                    color: p.textPrimary,
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: (sseOk ? p.onlineGreen : p.textSecondary)
                      .withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  sseOk ? S.t('SSE 实时推送', 'SSE Live') : S.t('轮询兜底', 'Polling'),
                  style: TextStyle(
                    color: sseOk ? p.onlineGreen : p.textSecondary,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '${snap.goos}/${snap.goarch} · ${S.t('已运行', 'Uptime')} ${_formatUptime(snap.uptimeSec)}'
            '${snap.pairMode.isNotEmpty ? ' · ${snap.pairMode}' : ''}',
            style: TextStyle(
              fontFamily: 'JetBrainsMono',
              fontSize: 11.5,
              color: p.textSecondary,
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              _metricChip(p, S.t('运行中', 'Active'), '${snap.activeRuns}',
                  snap.activeRuns > 0 ? p.onlineGreen : p.textSecondary),
              _metricChip(p, S.t('排队', 'Queued'), '${snap.queuedTurns}',
                  snap.queuedTurns > 0 ? p.brandStart : p.textSecondary),
              _metricChip(p, S.t('待审批', 'Approvals'), '${snap.pendingApprovals}',
                  snap.pendingApprovals > 0 ? p.danger : p.textSecondary),
            ],
          ),
        ],
      ),
    );
  }

  Widget _metricChip(AppPalette p, String label, String val, Color accent) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: p.surfaceElevated,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: p.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('$label ', style: TextStyle(color: p.textSecondary, fontSize: 11.5)),
          Text(val,
              style: TextStyle(
                  color: accent, fontSize: 12, fontWeight: FontWeight.w700)),
        ],
      ),
    );
  }

  Widget _buildLogCard(AppPalette p, BridgeDiagLog log) {
    final badgeColor = log.ok ? p.onlineGreen : p.danger;
    final dur = log.elapsedMs >= 1000
        ? '${(log.elapsedMs / 1000).toStringAsFixed(1)}s'
        : '${log.elapsedMs}ms';
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: log.ok ? p.border : p.danger.withValues(alpha: 0.4),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(
                  color: badgeColor.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  log.ok ? 'OK' : 'ERR',
                  style: TextStyle(
                    color: badgeColor,
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '${log.provider.isNotEmpty ? '${log.provider} · ' : ''}${log.action}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: p.textPrimary,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Text(
                '$dur · ${_formatClock(log.at)}',
                style: TextStyle(
                  fontFamily: 'JetBrainsMono',
                  fontSize: 10.5,
                  color: p.textSecondary,
                ),
              ),
            ],
          ),
          if (log.trace.isNotEmpty || log.model.isNotEmpty || log.sessionId.isNotEmpty) ...[
            const SizedBox(height: 3),
            Text(
              [
                if (log.trace.isNotEmpty) log.trace,
                if (log.model.isNotEmpty) log.model,
                if (log.effort.isNotEmpty) 'effort:${log.effort}',
                if (log.sessionId.isNotEmpty) 'id:${log.sessionId}',
              ].join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: 'JetBrainsMono',
                fontSize: 11,
                color: p.textSecondary,
              ),
            ),
          ],
          if (log.error.isNotEmpty) ...[
            const SizedBox(height: 6),
            SelectionArea(
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: p.danger.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  log.error,
                  style: TextStyle(
                    fontFamily: 'JetBrainsMono',
                    fontSize: 11,
                    color: p.danger,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
