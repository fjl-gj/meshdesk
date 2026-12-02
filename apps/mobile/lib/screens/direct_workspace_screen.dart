import 'dart:convert';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../app_theme.dart';
import '../models/bridge_models.dart';
import '../models/remote_device.dart';
import '../services/direct_bridge_client.dart';
import '../services/session_stream_manager.dart';
import '../services/workspace_prefs.dart';
import '../widgets/create_session_sheet.dart';
import '../widgets/project_session_group.dart';
import '../widgets/session_row_tile.dart';
import 'chat_screen.dart';

enum _WorkspaceView { recent, projects }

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
  _WorkspaceView _view = _WorkspaceView.recent;
  String? _providerFilter;
  String _query = '';
  bool _loading = true;

  String get _cacheKey => 'meshdesk_sessions_${widget.device.id}';

  @override
  void initState() {
    super.initState();
    WorkspacePrefs.instance.ensureLoaded();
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
        if (list.isNotEmpty) setState(() => _sessions = list);
      }
    } catch (_) {}
    await _refresh();
  }

  Future<void> _refresh({bool silent = false}) async {
    if (!silent) setState(() => _loading = true);
    final health = await _client.checkHealth();
    var sessions = _sessions;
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
  Future<void> _createSession({String? workdir, String? projectName}) async {
    final providers = _health?.providers ?? const [];
    if (providers.isEmpty) return;
    final input = await showModalBottomSheet<CreateSessionInput>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => CreateSessionSheet(
        providers: providers,
        defaultWorkdir: (workdir != null && workdir.isNotEmpty)
            ? workdir
            : (_health?.defaultWorkdir ?? ''),
        lockedProjectName: projectName,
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
      setState(() => _sessions = [sess, ..._sessions]);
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
          allSessions: _sessions,
          providers: _health?.providers ?? const [],
          defaultWorkdir: _health?.defaultWorkdir ?? '',
          onSessionCreated: (created) {
            if (mounted) setState(() => _sessions = [created, ..._sessions]);
          },
          onSessionUpdated: (updated) {
            if (!mounted) return;
            setState(() {
              _sessions = _sessions
                  .map((s) => s.id == updated.id ? updated : s)
                  .toList();
            });
          },
        ),
      ),
    );
    if (mounted) _refresh(silent: true);
  }

  Future<void> _showProjectActions(String projectName) async {
    final p = context.palette;
    final pinned = WorkspacePrefs.instance.isProjectPinned(projectName);
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: p.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: Icon(Icons.push_pin_outlined, color: p.brandStart),
                title: Text(pinned ? '取消置顶「$projectName」' : '置顶项目「$projectName」',
                    style: TextStyle(color: p.textPrimary, fontSize: 14.5)),
                onTap: () {
                  Navigator.of(ctx).pop();
                  WorkspacePrefs.instance.togglePinProject(projectName);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showSessionActions(AgentSession sess) async {
    final p = context.palette;
    final pinned = WorkspacePrefs.instance.isSessionPinned(sess.id);
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: p.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: Icon(Icons.push_pin_outlined, color: p.brandStart),
                title: Text(pinned ? '取消置顶' : '置顶会话',
                    style: TextStyle(color: p.textPrimary, fontSize: 14.5)),
                onTap: () {
                  Navigator.of(ctx).pop();
                  WorkspacePrefs.instance.togglePinSession(sess.id);
                },
              ),
              ListTile(
                leading: Icon(Icons.visibility_off_outlined, color: p.danger),
                title: Text('隐藏此会话', style: TextStyle(color: p.danger, fontSize: 14.5)),
                onTap: () {
                  Navigator.of(ctx).pop();
                  WorkspacePrefs.instance.hideSession(sess.id);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _pickProviderFilter() async {
    final p = context.palette;
    const items = <(String?, String)>[
      (null, '全部智能体'),
      ('antigravity', 'Antigravity'),
      ('codex', 'Codex'),
      ('claude', 'Claude'),
      ('dsh', 'DeepSeek (dsh)'),
    ];
    final chosen = await showModalBottomSheet<String?>(
      context: context,
      backgroundColor: p.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (id, label) in items)
                ListTile(
                  dense: true,
                  title: Text(label, style: TextStyle(color: p.textPrimary, fontSize: 14.5)),
                  trailing: _providerFilter == id
                      ? Icon(Icons.check_rounded, size: 19, color: p.brandStart)
                      : null,
                  onTap: () => Navigator.of(ctx).pop(id ?? '__ALL__'),
                ),
              if (WorkspacePrefs.instance.hiddenSessions.isNotEmpty) ...[
                Divider(height: 1, color: p.border),
                ListTile(
                  dense: true,
                  leading: Icon(Icons.visibility_outlined, size: 18, color: p.textSecondary),
                  title: Text(
                    '恢复已隐藏的 ${WorkspacePrefs.instance.hiddenSessions.length} 条会话',
                    style: TextStyle(color: p.textSecondary, fontSize: 13.5),
                  ),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    WorkspacePrefs.instance.restoreAllHidden();
                  },
                ),
              ],
            ],
          ),
        ),
      ),
    );
    if (chosen == null || !mounted) return;
    setState(() => _providerFilter = chosen == '__ALL__' ? null : chosen);
  }

  List<MapEntry<String, List<AgentSession>>> _groupedByProject(List<AgentSession> list) {
    final prefs = WorkspacePrefs.instance;
    final map = <String, List<AgentSession>>{};
    for (final s in list) {
      map.putIfAbsent(s.projectName, () => []).add(s);
    }
    final entries = map.entries.toList();
    for (final e in entries) {
      e.value.sort((a, b) {
        final ap = prefs.isSessionPinned(a.id) ? 1 : 0;
        final bp = prefs.isSessionPinned(b.id) ? 1 : 0;
        if (ap != bp) return bp - ap;
        return b.updatedAt.compareTo(a.updatedAt);
      });
    }
    entries.sort((a, b) {
      final ap = prefs.isProjectPinned(a.key) ? 1 : 0;
      final bp = prefs.isProjectPinned(b.key) ? 1 : 0;
      if (ap != bp) return bp - ap;
      return b.value.first.updatedAt.compareTo(a.value.first.updatedAt);
    });
    return entries;
  }
  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final ok = _health?.reachable == true;
    final statusColor = _loading ? p.brandStart : (ok ? p.onlineGreen : p.danger);
    final statusLabel = _loading
        ? '正在同步...'
        : (ok ? '已连接 · ${_health!.latencyMs}ms' : (_health?.message ?? '离线'));

    return ListenableBuilder(
      listenable: Listenable.merge([SessionStreamManager.instance, WorkspacePrefs.instance]),
      builder: (context, _) {
        final streamingIds = SessionStreamManager.instance.streamingSessionIds;
        final prefs = WorkspacePrefs.instance;
        final q = _query.trim().toLowerCase();
        final filtered = _sessions.where((s) {
          if (prefs.isSessionHidden(s.id)) return false;
          if (_providerFilter != null && s.providerId != _providerFilter) return false;
          if (q.isEmpty) return true;
          return s.title.toLowerCase().contains(q) ||
              s.projectName.toLowerCase().contains(q) ||
              s.model.toLowerCase().contains(q);
        }).toList()
          ..sort((a, b) {
            final ap = prefs.isSessionPinned(a.id) ? 1 : 0;
            final bp = prefs.isSessionPinned(b.id) ? 1 : 0;
            if (ap != bp) return bp - ap;
            return b.updatedAt.compareTo(a.updatedAt);
          });

        final runningList = filtered
            .where((s) => s.running || streamingIds.contains(s.id))
            .toList();
        final normalList = filtered
            .where((s) => !s.running && !streamingIds.contains(s.id))
            .toList();
        final projects = _groupedByProject(filtered);

        return Scaffold(
          appBar: AppBar(
            automaticallyImplyLeading: !widget.embedded,
            titleSpacing: widget.embedded ? 18 : 0,
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(widget.device.name, style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w700)),
                const SizedBox(height: 1),
                Row(
                  children: [
                    Container(
                      width: 6,
                      height: 6,
                      decoration: BoxDecoration(color: statusColor, shape: BoxShape.circle),
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        statusLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: p.textSecondary, fontSize: 11.5, fontWeight: FontWeight.w400),
                      ),
                    ),
                  ],
                ),
              ],
            ),
            actions: [
              if (ok)
                IconButton(
                  tooltip: '新建会话',
                  onPressed: () => _createSession(),
                  icon: Icon(Icons.edit_square, size: 20, color: p.textPrimary),
                ),
              IconButton(
                tooltip: '刷新',
                onPressed: _loading ? null : _refresh,
                icon: Icon(Icons.refresh_rounded, size: 21, color: p.textSecondary),
              ),
            ],
          ),
          body: RefreshIndicator(
            onRefresh: _refresh,
            child: ListView(
              padding: EdgeInsets.fromLTRB(6, 4, 6, widget.embedded ? 108 : 28),
              children: [
                _buildToolbar(p, filtered.length, projects.length),
                if (filtered.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 64),
                    child: Center(
                      child: Text(
                        _loading ? '正在加载会话...' : '暂无匹配的会话',
                        style: TextStyle(color: p.textSecondary, fontSize: 13.5),
                      ),
                    ),
                  )
                else if (_view == _WorkspaceView.recent) ...[
                  if (runningList.isNotEmpty) ...[
                    _sectionLabel(p, '进行中 (${runningList.length})'),
                    for (final s in runningList)
                      SessionRowTile(
                        session: s,
                        isStreaming: streamingIds.contains(s.id),
                        isPinned: prefs.isSessionPinned(s.id),
                        onTap: () => _openChat(s),
                        onLongPress: () => _showSessionActions(s),
                      ),
                    _sectionLabel(p, '最近对话'),
                  ],
                  for (var i = 0; i < normalList.length; i++) ...[
                    SessionRowTile(
                      session: normalList[i],
                      isPinned: prefs.isSessionPinned(normalList[i].id),
                      onTap: () => _openChat(normalList[i]),
                      onLongPress: () => _showSessionActions(normalList[i]),
                    ),
                    if (i < normalList.length - 1)
                      Divider(height: 1, indent: 14, endIndent: 14, color: p.border.withValues(alpha: 0.45)),
                  ],
                ] else
                  for (var i = 0; i < projects.length; i++)
                    ProjectSessionGroup(
                      key: ValueKey('proj_${projects[i].key}'),
                      projectName: projects[i].key,
                      sessions: projects[i].value,
                      isPinned: prefs.isProjectPinned(projects[i].key),
                      pinnedSessionIds: prefs.pinnedSessions,
                      streamingIds: streamingIds,
                      initiallyExpanded: q.isNotEmpty || projects.length <= 2 || i == 0,
                      onOpenSession: _openChat,
                      onLongPressProject: () => _showProjectActions(projects[i].key),
                      onLongPressSession: _showSessionActions,
                      onCreateInProject: ok
                          ? () => _createSession(
                                workdir: projects[i].value.first.workdir,
                                projectName: projects[i].key,
                              )
                          : null,
                    ),
              ],
            ),
          ),
        );
      },
    );
  }
  Widget _buildToolbar(AppPalette p, int sessionCount, int projectCount) {
    final hasFilter = _providerFilter != null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 4, 10, 10),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: Container(
                  height: 38,
                  decoration: BoxDecoration(
                    color: p.surfaceElevated,
                    borderRadius: BorderRadius.circular(11),
                  ),
                  child: TextField(
                    controller: _searchCtrl,
                    onChanged: (v) => setState(() => _query = v),
                    style: TextStyle(color: p.textPrimary, fontSize: 13.5),
                    decoration: InputDecoration(
                      hintText: '搜索项目或对话...',
                      hintStyle: TextStyle(color: p.textSecondary, fontSize: 13),
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      isDense: true,
                      prefixIcon: Icon(Icons.search_rounded, size: 18, color: p.textSecondary),
                      suffixIcon: _query.isNotEmpty
                          ? IconButton(
                              icon: Icon(Icons.close_rounded, size: 16, color: p.textSecondary),
                              onPressed: () {
                                _searchCtrl.clear();
                                setState(() => _query = '');
                              },
                            )
                          : null,
                      contentPadding: const EdgeInsets.symmetric(vertical: 9),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              InkWell(
                borderRadius: BorderRadius.circular(11),
                onTap: _pickProviderFilter,
                child: Container(
                  height: 38,
                  padding: const EdgeInsets.symmetric(horizontal: 11),
                  decoration: BoxDecoration(
                    color: hasFilter
                        ? p.brandStart.withValues(alpha: 0.14)
                        : p.surfaceElevated,
                    borderRadius: BorderRadius.circular(11),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.tune_rounded,
                        size: 16,
                        color: hasFilter ? p.brandStart : p.textSecondary,
                      ),
                      if (hasFilter) ...[
                        const SizedBox(width: 5),
                        Text(
                          providerShortLabel(_providerFilter!),
                          style: TextStyle(
                            color: p.brandStart,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Container(
            height: 34,
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(
              color: p.surfaceElevated,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: [
                _segBtn(p, _WorkspaceView.recent, '最近 ($sessionCount)'),
                _segBtn(p, _WorkspaceView.projects, '项目 ($projectCount)'),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _segBtn(AppPalette p, _WorkspaceView target, String label) {
    final active = _view == target;
    return Expanded(
      child: GestureDetector(
        onTap: () => setState(() => _view = target),
        child: Container(
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active ? p.surface : Colors.transparent,
            borderRadius: BorderRadius.circular(7),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: active ? p.textPrimary : p.textSecondary,
              fontSize: 12.5,
              fontWeight: active ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
        ),
      ),
    );
  }

  Widget _sectionLabel(AppPalette p, String text) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 4),
      child: Text(
        text,
        style: TextStyle(
          color: p.textSecondary,
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
