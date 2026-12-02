import 'dart:convert';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../app_theme.dart';
import '../models/bridge_models.dart';
import '../models/remote_device.dart';
import '../services/direct_bridge_client.dart';
import '../widgets/create_session_sheet.dart';
import '../widgets/project_session_group.dart';
import 'chat_screen.dart';

class DirectWorkspaceScreen extends StatefulWidget {
  const DirectWorkspaceScreen({
    super.key,
    required this.device,
    this.embedded = false,
  });
  final RemoteDevice device;
  final bool embedded;

  @override
  State<DirectWorkspaceScreen> createState() => _DirectWorkspaceScreenState();
}

class _DirectWorkspaceScreenState extends State<DirectWorkspaceScreen> {
  late final DirectBridgeClient _client = DirectBridgeClient(widget.device);
  final _searchCtrl = TextEditingController();
  BridgeHealthResult? _health;
  List<AgentSession> _sessions = [];
  String? _providerFilter;
  String _query = '';
  bool _loading = true;

  String get _cacheKey => 'meshdesk_sessions_${widget.device.id}';

  @override
  void initState() {
    super.initState();
    _loadCacheThenRefresh();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadCacheThenRefresh() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_cacheKey);
      if (raw != null && raw.isNotEmpty && mounted) {
        final list = (jsonDecode(raw) as List<dynamic>)
            .whereType<Map<String, dynamic>>()
            .map(AgentSession.fromJson)
            .toList();
        if (list.isNotEmpty) {
          setState(() => _sessions = list);
        }
      }
    } catch (_) {}
    await _refresh();
  }

  Future<void> _refresh() async {
    setState(() => _loading = true);
    final health = await _client.checkHealth();
    List<AgentSession> sessions = _sessions;
    if (health.reachable) {
      try {
        sessions = await _client.listSessions();
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(
          _cacheKey,
          jsonEncode(sessions.take(120).map((s) => s.toSummaryJson()).toList()),
        );
      } catch (_) {}
    }
    if (!mounted) return;
    setState(() {
      _health = health;
      _sessions = sessions;
      _loading = false;
    });
  }

  List<ModelOption> _modelsFor(String providerId) {
    for (final p in _health?.providers ?? const <AgentProviderInfo>[]) {
      if (p.id == providerId) return p.models;
    }
    return const [];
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
        builder: (_) => ChatScreen(
          client: _client,
          session: sess,
          availableModels: _modelsFor(sess.providerId),
        ),
      ),
    );
    _refresh();
  }

  Map<String, List<AgentSession>> _groupByProject(List<AgentSession> list) {
    final map = <String, List<AgentSession>>{};
    for (final s in list) {
      map.putIfAbsent(s.projectName, () => []).add(s);
    }
    return map;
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
    final q = _query.trim().toLowerCase();
    final filtered = _sessions.where((s) {
      if (_providerFilter != null && s.providerId != _providerFilter) return false;
      if (q.isEmpty) return true;
      return s.title.toLowerCase().contains(q) ||
          s.projectName.toLowerCase().contains(q) ||
          s.model.toLowerCase().contains(q);
    }).toList();
    final grouped = _groupByProject(filtered);

    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: !widget.embedded,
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
          padding: EdgeInsets.fromLTRB(16, 8, 16, widget.embedded ? 108 : 32),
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
                          ? '正在同步电脑端项目与会话...'
                          : ok
                              ? 'E2EE 已加密 · ${grouped.length} 个项目 / ${filtered.length} 条会话 (${_health!.latencyMs}ms)'
                              : _health?.message ?? '无法连接',
                      style: TextStyle(
                        color: p.textPrimary,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (ok || _sessions.isNotEmpty) ...[
              const SizedBox(height: 10),
              TextField(
                controller: _searchCtrl,
                onChanged: (v) => setState(() => _query = v),
                style: TextStyle(color: p.textPrimary, fontSize: 13.5),
                decoration: InputDecoration(
                  hintText: '搜索项目、会话标题或模型...',
                  isDense: true,
                  prefixIcon: Icon(Icons.search_rounded, size: 19, color: p.textSecondary),
                  suffixIcon: _query.isNotEmpty
                      ? IconButton(
                          icon: Icon(Icons.close_rounded, size: 18, color: p.textSecondary),
                          onPressed: () {
                            _searchCtrl.clear();
                            setState(() => _query = '');
                          },
                        )
                      : null,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                ),
              ),
              const SizedBox(height: 10),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    _filterChip(p, '全部', null),
                    const SizedBox(width: 8),
                    _filterChip(p, 'Antigravity', 'antigravity'),
                    const SizedBox(width: 8),
                    _filterChip(p, 'Codex', 'codex'),
                    const SizedBox(width: 8),
                    _filterChip(p, 'Claude', 'claude'),
                    const SizedBox(width: 8),
                    _filterChip(p, 'DeepSeek (dsh)', 'dsh'),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 14),
            for (final entry in grouped.entries)
              ProjectSessionGroup(
                projectName: entry.key,
                sessions: entry.value,
                onOpenSession: _openChat,
              ),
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
}
