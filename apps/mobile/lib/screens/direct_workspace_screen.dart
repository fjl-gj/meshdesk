import 'package:material_ui/material_ui.dart';
import '../app_theme.dart';
import '../models/bridge_models.dart';
import '../models/remote_device.dart';
import '../services/direct_bridge_client.dart';
import '../widgets/create_session_sheet.dart';
import '../widgets/gradient_button.dart';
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

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.device.name),
        actions: [
          IconButton(
            tooltip: '刷新',
            onPressed: _loading ? null : _refresh,
            icon: Icon(Icons.refresh_rounded, color: p.textPrimary),
          ),
        ],
      ),
      floatingActionButton: ok
          ? GradientActionButton(
              label: '新建会话',
              icon: Icons.add_rounded,
              height: 46,
              onTap: _createSession,
            )
          : null,
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
        children: [
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: p.surface,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: statusColor.withValues(alpha: 0.4)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 9,
                      height: 9,
                      decoration: BoxDecoration(
                        color: statusColor,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      _loading
                          ? '正在连接 Bridge...'
                          : ok
                              ? 'Multi-Provider Bridge 在线 · ${_health!.latencyMs}ms'
                              : _health?.message ?? '无法连接',
                      style: TextStyle(
                        color: p.textPrimary,
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
                if (ok && _health!.providers.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      for (final prov in _health!.providers)
                        _ProviderBadge(p: p, prov: prov),
                    ],
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 16),
          if (ok && _sessions.isEmpty)
            Container(
              padding: const EdgeInsets.all(22),
              decoration: BoxDecoration(
                color: p.surface,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: p.border),
              ),
              child: Text(
                '暂无会话，点击右下角「新建会话」选择 Antigravity / Codex / Claude 即可原生对话。',
                textAlign: TextAlign.center,
                style: TextStyle(color: p.textSecondary, height: 1.5),
              ),
            ),
          for (final s in _sessions)
            Container(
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
                  style: TextStyle(color: p.textPrimary, fontWeight: FontWeight.w600),
                ),
                subtitle: Text(
                  '${s.providerId.toUpperCase()} · ${s.workdir}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: p.textSecondary, fontSize: 12),
                ),
                trailing: IconButton(
                  icon: Icon(Icons.delete_outline_rounded, size: 19, color: p.textSecondary),
                  onPressed: () async {
                    await _client.deleteSession(s.id);
                    _refresh();
                  },
                ),
                onTap: () => _openChat(s),
              ),
            ),
        ],
      ),
    );
  }
}

class _ProviderBadge extends StatelessWidget {
  const _ProviderBadge({required this.p, required this.prov});
  final AppPalette p;
  final AgentProviderInfo prov;

  @override
  Widget build(BuildContext context) {
    final c = prov.available ? p.onlineGreen : p.textSecondary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: c.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: c.withValues(alpha: 0.3)),
      ),
      child: Text(
        prov.available ? '● ${prov.name}' : '○ ${prov.name}',
        style: TextStyle(color: c, fontSize: 11, fontWeight: FontWeight.w600),
      ),
    );
  }
}
