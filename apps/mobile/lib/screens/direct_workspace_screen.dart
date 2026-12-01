import 'package:material_ui/material_ui.dart';
import '../app_theme.dart';
import '../models/bridge_models.dart';
import '../models/remote_device.dart';
import '../services/direct_bridge_client.dart';
import '../widgets/create_session_sheet.dart';
import 'chat_screen.dart';

class DirectWorkspaceScreen extends StatefulWidget {
  const DirectWorkspaceScreen({super.key, required this.device});
  final RemoteDevice device;

  @override
  State<DirectWorkspaceScreen> createState() => _DirectWorkspaceScreenState();
}

class _DirectWorkspaceScreenState extends State<DirectWorkspaceScreen> {
  late final DirectBridgeClient _client = DirectBridgeClient(widget.device);
  BridgeHealthResult? _health;
  List<AgentSession> _sessions = [];
  String? _providerFilter;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    setState(() => _loading = true);
    final health = await _client.checkHealth();
    List<AgentSession> sessions = [];
    if (health.reachable) {
      try {
        sessions = await _client.listSessions();
      } catch (_) {}
    }
    if (!mounted) return;
    setState(() {
      _health = health;
      _sessions = sessions;
      _loading = false;
    });
  }

  Future<void> _createSession() async {
    final providers = _health?.providers ?? const [];
    if (providers.isEmpty) return;
    final input = await showModalBottomSheet<CreateSessionInput>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => CreateSessionSheet(
        providers: providers,
        defaultWorkdir: _health?.defaultWorkdir ?? '',
      ),
    );
    if (input == null || !mounted) return;
    try {
      final sess = await _client.createSession(
        providerId: input.providerId,
        title: input.title,
        workdir: input.workdir,
      );
      if (!mounted) return;
      await _openChat(sess);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  Future<void> _openChat(AgentSession sess) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ChatScreen(client: _client, session: sess),
      ),
    );
    _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final ok = _health?.reachable == true;
    final statusColor = _loading
        ? p.brandStart
        : ok
            ? p.onlineGreen
            : p.danger;
    final filtered = _providerFilter == null
        ? _sessions
        : _sessions.where((s) => s.providerId == _providerFilter).toList();

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.device.name),
        actions: [
          if (ok)
            IconButton(
              tooltip: '新建会话',
              onPressed: _createSession,
              icon: Icon(Icons.add_comment_outlined, color: p.textPrimary),
            ),
          IconButton(
            tooltip: '刷新会话',
            onPressed: _loading ? null : _refresh,
            icon: Icon(Icons.refresh_rounded, color: p.textPrimary),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          children: [
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: p.surface,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: statusColor.withValues(alpha: 0.4)),
              ),
              child: Row(
                children: [
                  Container(
                    width: 9,
                    height: 9,
                    decoration: BoxDecoration(color: statusColor, shape: BoxShape.circle),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _loading
                          ? '正在同步电脑端会话...'
                          : ok
                              ? 'E2EE 已加密 · 已发现 ${_sessions.length} 条会话 (${_health!.latencyMs}ms)'
                              : _health?.message ?? '无法连接',
                      style: TextStyle(color: p.textPrimary, fontSize: 13, fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
            ),
            if (ok) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                children: [
                  _filterChip(p, '全部', null),
                  _filterChip(p, 'Antigravity', 'antigravity'),
                  _filterChip(p, 'Codex', 'codex'),
                ],
              ),
            ],
            const SizedBox(height: 12),
            for (final s in filtered) _sessionTile(p, s),
          ],
        ),
      ),
    );
  }

  Widget _filterChip(AppPalette p, String label, String? id) {
    final active = _providerFilter == id;
    return GestureDetector(
      onTap: () => setState(() => _providerFilter = id),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: active ? p.brandStart.withValues(alpha: 0.16) : p.surface,
          borderRadius: BorderRadius.circular(11),
          border: Border.all(color: active ? p.brandStart : p.border),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: active ? p.brandStart : p.textSecondary,
            fontSize: 12,
            fontWeight: active ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
      ),
    );
  }

  Widget _sessionTile(AppPalette p, AgentSession s) {
    final isAgy = s.providerId == 'antigravity';
    final accent = isAgy ? p.brandStart : p.directAccent;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: p.border),
      ),
      child: ListTile(
        title: Text(
          s.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: p.textPrimary, fontSize: 14, fontWeight: FontWeight.w600),
        ),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  isAgy ? 'Antigravity' : s.providerId.toUpperCase(),
                  style: TextStyle(color: accent, fontSize: 10, fontWeight: FontWeight.w700),
                ),
              ),
              if (s.artifactCount > 0) ...[
                const SizedBox(width: 8),
                Text(
                  '📎 ${s.artifactCount} 产物',
                  style: TextStyle(color: p.brandEnd, fontSize: 11, fontWeight: FontWeight.w600),
                ),
              ],
              const Spacer(),
              Text(
                '${s.updatedAt.month}-${s.updatedAt.day} ${s.updatedAt.hour.toString().padLeft(2, '0')}:${s.updatedAt.minute.toString().padLeft(2, '0')}',
                style: TextStyle(color: p.textSecondary, fontSize: 11),
              ),
            ],
          ),
        ),
        onTap: () => _openChat(s),
      ),
    );
  }
}
