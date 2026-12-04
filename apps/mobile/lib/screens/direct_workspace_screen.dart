import 'dart:convert';
import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../models/bridge_models.dart';
import '../models/remote_device.dart';
import '../services/app_preferences.dart';
import '../services/direct_bridge_client.dart';
import '../services/dock_alert_center.dart';
import '../services/session_stream_manager.dart';
import '../services/session_watch_service.dart';
import '../services/workspace_prefs.dart';
import '../widgets/approval_banner.dart';
import '../widgets/create_session_sheet.dart';
import '../widgets/project_session_group.dart';
import '../widgets/provider_workspace_section.dart';
import '../widgets/session_row_tile.dart';
import 'bridge_diagnostics_screen.dart';
import 'chat_screen.dart';

enum _WorkspaceView { projects, recent }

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
  late DirectBridgeClient _client = DirectBridgeClient(widget.device);
  final _searchCtrl = TextEditingController();
  BridgeHealthResult? _health;
  List<AgentSession> _sessions = [];
  late _WorkspaceView _view = AppPreferences.instance.defaultProjectsView
      ? _WorkspaceView.projects
      : _WorkspaceView.recent;
  String? _providerFilter;
  String _query = '';
  bool _loading = true;

  String get _cacheKey => 'meshdesk_sessions_${widget.device.id}';

  @override
  void initState() {
    super.initState();
    WorkspacePrefs.instance.ensureLoaded();
    SessionWatchService.instance.addListener(_onWatchUpdate);
    SessionWatchService.instance.watchDevice(widget.device);
    _loadCacheThenRefresh();
  }

  @override
  void didUpdateWidget(covariant DirectWorkspaceScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.device.id != widget.device.id ||
        oldWidget.device.endpoint != widget.device.endpoint ||
        oldWidget.device.sharedKey != widget.device.sharedKey) {
      _client = DirectBridgeClient(widget.device);
      SessionWatchService.instance.watchDevice(widget.device);
      _loadCacheThenRefresh();
    }
  }

  @override
  void dispose() {
    SessionWatchService.instance.removeListener(_onWatchUpdate);
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onWatchUpdate() {
    if (!mounted) return;
    final wHealth = SessionWatchService.instance.healthOf(widget.device.id);
    final wSessions = SessionWatchService.instance.sessionsOf(widget.device.id);
    if (wHealth == null && wSessions == null) return;
    setState(() {
      if (wHealth != null) _health = wHealth;
      if (wSessions != null) _sessions = wSessions;
      _loading = false;
    });
  }

  Future<void> _loadCacheThenRefresh() async {
    final wHealth = SessionWatchService.instance.healthOf(widget.device.id);
    final wSessions = SessionWatchService.instance.sessionsOf(widget.device.id);
    if (wHealth != null || (wSessions != null && wSessions.isNotEmpty)) {
      if (mounted) {
        setState(() {
          if (wHealth != null) _health = wHealth;
          if (wSessions != null) _sessions = wSessions;
          _loading = false;
        });
      }
      await _refresh(silent: true);
      return;
    }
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
    final healthFuture = _client.checkHealth();
    final sessionsFuture = _client.listSessions().then<List<AgentSession>?>(
          (v) => v,
          onError: (_) => null,
        );
    final health = await healthFuture;
    final fetched = await sessionsFuture;
    var sessions = _sessions;
    if (fetched != null) {
      sessions = fetched;
      try {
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
  Future<void> _createSession({
    String? workdir,
    String? projectName,
    String? providerId,
  }) async {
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
        initialProviderId: providerId ?? _providerFilter,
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
    DockAlertCenter.instance.markSessionRead(sess.id);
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
                title: Text(
                    pinned
                        ? S.t('取消置顶「$projectName」', 'Unpin "$projectName"')
                        : S.t('置顶项目「$projectName」', 'Pin Project "$projectName"'),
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
                title: Text(
                    pinned ? S.t('取消置顶', 'Unpin') : S.t('置顶会话', 'Pin Session'),
                    style: TextStyle(color: p.textPrimary, fontSize: 14.5)),
                onTap: () {
                  Navigator.of(ctx).pop();
                  WorkspacePrefs.instance.togglePinSession(sess.id);
                },
              ),
              ListTile(
                leading: Icon(Icons.visibility_off_outlined, color: p.danger),
                title: Text(S.t('隐藏此会话', 'Hide Session'),
                    style: TextStyle(color: p.danger, fontSize: 14.5)),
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

  List<MapEntry<String, List<MapEntry<String, List<AgentSession>>>>>
      _groupedByProviderThenProject(
    List<AgentSession> list,
    Set<String> streamingIds,
  ) {
    final byProv = <String, List<AgentSession>>{};
    for (final s in list) {
      byProv.putIfAbsent(s.providerId, () => []).add(s);
    }
    final provEntries = byProv.entries.toList()
      ..sort((a, b) {
        final aRun = a.value.any((s) => s.running || streamingIds.contains(s.id)) ? 1 : 0;
        final bRun = b.value.any((s) => s.running || streamingIds.contains(s.id)) ? 1 : 0;
        if (aRun != bRun) return bRun - aRun;
        return b.value.first.updatedAt.compareTo(a.value.first.updatedAt);
      });
    return [
      for (final e in provEntries)
        MapEntry(e.key, _groupedByProject(e.value)),
    ];
  }
  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final ok = _health?.reachable == true;
    final statusColor = _loading ? p.brandStart : (ok ? p.onlineGreen : p.danger);

    return ListenableBuilder(
      listenable: Listenable.merge([
        SessionStreamManager.instance.streamingIdsNotifier,
        WorkspacePrefs.instance,
        DockAlertCenter.instance,
      ]),
      builder: (context, _) {
        final streamingIds = SessionStreamManager.instance.streamingIdsNotifier.value;
        final prefs = WorkspacePrefs.instance;
        final activeRunCount = _sessions
            .where((s) => s.running || streamingIds.contains(s.id))
            .length;
        final effectiveStatus = _loading
            ? S.t('正在同步...', 'Syncing...')
            : (ok
                ? (activeRunCount > 0
                    ? S.t(
                        '已连接 · ${_health!.latencyMs}ms · $activeRunCount 运行中',
                        'Connected · ${_health!.latencyMs}ms · $activeRunCount running',
                      )
                    : S.t(
                        '已连接 · ${_health!.latencyMs}ms',
                        'Connected · ${_health!.latencyMs}ms',
                      ))
                : (_health?.message ?? S.t('离线', 'Offline')));
        final q = _query.trim().toLowerCase();
        final visibleSessions = _sessions
            .where((s) => !prefs.isSessionHidden(s.id))
            .toList();
        final providerCounts = <String, int>{};
        for (final s in visibleSessions) {
          providerCounts[s.providerId] = (providerCounts[s.providerId] ?? 0) + 1;
        }
        final filtered = visibleSessions.where((s) {
          if (_providerFilter != null && s.providerId != _providerFilter) return false;
          if (q.isEmpty) return true;
          return s.title.toLowerCase().contains(q) ||
              s.projectName.toLowerCase().contains(q) ||
              s.model.toLowerCase().contains(q) ||
              s.providerId.toLowerCase().contains(q) ||
              providerShortLabel(s.providerId).toLowerCase().contains(q);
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
        final providerSections = _providerFilter == null
            ? _groupedByProviderThenProject(filtered, streamingIds)
            : const <MapEntry<String, List<MapEntry<String, List<AgentSession>>>>>[];
        final projects = _providerFilter != null
            ? _groupedByProject(filtered)
            : const <MapEntry<String, List<AgentSession>>>[];
        final totalProjectCount = _providerFilter == null
            ? providerSections.fold<int>(0, (sum, e) => sum + e.value.length)
            : projects.length;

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
                        effectiveStatus,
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
              if (ok) ...[
                IconButton(
                  tooltip: S.t('主机诊断日志', 'Bridge Diagnostics'),
                  onPressed: () {
                    AppPreferences.instance.hapticLight();
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => BridgeDiagnosticsScreen(client: _client),
                      ),
                    );
                  },
                  icon: Icon(LucideIcons.activity, size: 19, color: p.textSecondary),
                ),
                IconButton(
                  tooltip: S.t('新建会话', 'New Session'),
                  onPressed: () => _createSession(),
                  icon: Icon(Icons.edit_square, size: 20, color: p.textPrimary),
                ),
              ],
              IconButton(
                tooltip: S.t('刷新', 'Refresh'),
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
                const ApprovalBanner(),
                _buildToolbar(
                  p,
                  filtered.length,
                  totalProjectCount,
                  visibleSessions.length,
                  providerCounts,
                ),
                if (filtered.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 64),
                    child: Center(
                      child: Text(
                        _loading
                            ? S.t('正在加载会话...', 'Loading sessions...')
                            : S.t('暂无匹配的会话', 'No matching sessions'),
                        style: TextStyle(color: p.textSecondary, fontSize: 13.5),
                      ),
                    ),
                  )
                else if (_view == _WorkspaceView.recent) ...[
                  if (runningList.isNotEmpty) ...[
                    _sectionLabel(p, S.t('进行中 (${runningList.length})', 'Running (${runningList.length})')),
                    for (final s in runningList)
                      SessionRowTile(
                        session: s,
                        showProvider: _providerFilter == null,
                        isStreaming: streamingIds.contains(s.id),
                        isPinned: prefs.isSessionPinned(s.id),
                        onTap: () => _openChat(s),
                        onLongPress: () => _showSessionActions(s),
                      ),
                    _sectionLabel(p, S.t('最近对话', 'Recent Chats')),
                  ],
                  for (var i = 0; i < normalList.length; i++) ...[
                    SessionRowTile(
                      session: normalList[i],
                      showProvider: _providerFilter == null,
                      isPinned: prefs.isSessionPinned(normalList[i].id),
                      onTap: () => _openChat(normalList[i]),
                      onLongPress: () => _showSessionActions(normalList[i]),
                    ),
                    if (i < normalList.length - 1)
                      Divider(height: 1, indent: 14, endIndent: 14, color: p.border.withValues(alpha: 0.45)),
                  ],
                ] else if (_providerFilter == null)
                  for (final sec in providerSections)
                    ProviderWorkspaceSection(
                      key: ValueKey('prov_sec_${sec.key}'),
                      providerId: sec.key,
                      projects: sec.value,
                      pinnedProjectNames: prefs.pinnedProjects,
                      pinnedSessionIds: prefs.pinnedSessions,
                      streamingIds: streamingIds,
                      expandAllProjects: q.isNotEmpty,
                      onOpenSession: _openChat,
                      onLongPressProject: _showProjectActions,
                      onLongPressSession: _showSessionActions,
                      onCreateInProject: ok
                          ? (projName, wd) => _createSession(
                                workdir: wd,
                                projectName: projName,
                                providerId: sec.key,
                              )
                          : null,
                    )
                else
                  for (var i = 0; i < projects.length; i++)
                    ProjectSessionGroup(
                      key: ValueKey('proj_${_providerFilter}_${projects[i].key}'),
                      projectName: projects[i].key,
                      sessions: projects[i].value,
                      isPinned: prefs.isProjectPinned(projects[i].key),
                      pinnedSessionIds: prefs.pinnedSessions,
                      streamingIds: streamingIds,
                      showProviderBadge: false,
                      initiallyExpanded: q.isNotEmpty || projects.length <= 2 || i == 0,
                      onOpenSession: _openChat,
                      onLongPressProject: () => _showProjectActions(projects[i].key),
                      onLongPressSession: _showSessionActions,
                      onCreateInProject: ok
                          ? () => _createSession(
                                workdir: projects[i].value.first.workdir,
                                projectName: projects[i].key,
                                providerId: _providerFilter,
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
  Widget _buildToolbar(
    AppPalette p,
    int sessionCount,
    int projectCount,
    int totalCount,
    Map<String, int> providerCounts,
  ) {
    final hiddenCnt = WorkspacePrefs.instance.hiddenSessions.length;
    final availIds = (_health?.providers ?? const <AgentProviderInfo>[])
        .where((pr) => pr.available)
        .map((pr) => pr.id)
        .toSet();
    final agents = <(String?, String)>[
      (null, S.t('全部', 'All')),
      ('antigravity', 'Antigravity'),
      ('codex', 'Codex'),
      ('dsh', 'DeepSeek'),
      ('workbuddy', 'WorkBuddy'),
      ('claude', 'Claude'),
    ];
    final knownIds = {for (final a in agents) if (a.$1 != null) a.$1!};
    for (final pr in _health?.providers ?? const <AgentProviderInfo>[]) {
      if (knownIds.add(pr.id)) {
        agents.add((pr.id, pr.name.isNotEmpty ? pr.name : pr.id));
      }
    }
    for (final pid in providerCounts.keys) {
      if (knownIds.add(pid)) {
        agents.add((pid, providerShortLabel(pid)));
      }
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 4, 10, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: ShadInput(
                  controller: _searchCtrl,
                  onChanged: (v) => setState(() => _query = v),
                  placeholder: Text(S.t('搜索项目、对话或智能体...', 'Search projects, chats or agents...')),
                  leading: Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: Icon(LucideIcons.search, size: 15, color: p.textSecondary),
                  ),
                  trailing: _query.isNotEmpty
                      ? GestureDetector(
                          onTap: () {
                            _searchCtrl.clear();
                            setState(() => _query = '');
                          },
                          child: Icon(LucideIcons.x, size: 15, color: p.textSecondary),
                        )
                      : null,
                ),
              ),
              if (hiddenCnt > 0) ...[
                const SizedBox(width: 8),
                ShadButton.outline(
                  size: ShadButtonSize.sm,
                  onPressed: WorkspacePrefs.instance.restoreAllHidden,
                  child: Icon(LucideIcons.eye, size: 15, color: p.textSecondary),
                ),
              ],
            ],
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 32,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: agents.length,
              separatorBuilder: (_, _) => const SizedBox(width: 6),
              itemBuilder: (_, i) {
                final (id, label) = agents[i];
                final active = _providerFilter == id;
                final online = id != null && availIds.contains(id);
                final count = id == null ? totalCount : (providerCounts[id] ?? 0);
                final child = Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (online) ...[
                      Container(
                        width: 5.5,
                        height: 5.5,
                        margin: const EdgeInsets.only(right: 5),
                        decoration: BoxDecoration(
                          color: p.onlineGreen,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ],
                    Text(
                      count > 0 ? '$label $count' : label,
                      style: const TextStyle(fontSize: 12),
                    ),
                  ],
                );
                return active
                    ? ShadButton(
                        size: ShadButtonSize.sm,
                        padding: const EdgeInsets.symmetric(horizontal: 11),
                        onPressed: () => setState(() => _providerFilter = id),
                        child: child,
                      )
                    : ShadButton.outline(
                        size: ShadButtonSize.sm,
                        padding: const EdgeInsets.symmetric(horizontal: 11),
                        onPressed: () => setState(() => _providerFilter = id),
                        child: child,
                      );
              },
            ),
          ),
          const SizedBox(height: 8),
          Container(
            height: 32,
            padding: const EdgeInsets.all(2.5),
            decoration: BoxDecoration(
              color: p.surfaceElevated,
              borderRadius: BorderRadius.circular(9),
            ),
            child: Row(
              children: [
                _segBtn(p, _WorkspaceView.projects, S.t('项目 ($projectCount)', 'Projects ($projectCount)')),
                _segBtn(p, _WorkspaceView.recent, S.t('最近 ($sessionCount)', 'Recent ($sessionCount)')),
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
