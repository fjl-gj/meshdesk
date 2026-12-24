import 'dart:async';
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
import '../services/session_summary_cache.dart';
import '../services/session_watch_service.dart';
import '../services/workspace_prefs.dart';
import '../widgets/approval_banner.dart';
import '../widgets/create_session_sheet.dart';
import '../widgets/motion_widgets.dart';
import '../widgets/project_session_group.dart';
import '../widgets/provider_filter_dropdown.dart';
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
  HostWorkspacePrefs get _prefs => WorkspacePrefs.instance.forDevice(widget.device.id);
  final _searchCtrl = TextEditingController();
  BridgeHealthResult? _health;
  List<AgentSession> _sessions = [];
  List<BridgeProject>? _projects;
  late _WorkspaceView _view = AppPreferences.instance.defaultProjectsView
      ? _WorkspaceView.projects
      : _WorkspaceView.recent;
  String? _providerFilter;
  String _query = '';
  bool _loading = true;
  bool _showAllRecent = false;
  static const int _recentLimit = 5;

  String get _providersCacheKey => 'meshdesk_providers_${widget.device.id}';

  BridgeHealthResult _preserveCachedProviders(BridgeHealthResult incoming) {
    if (incoming.providers.isNotEmpty) return incoming;
    final prev = _health;
    if (prev == null || prev.providers.isEmpty) return incoming;
    return BridgeHealthResult(
      reachable: incoming.reachable,
      failure: incoming.failure,
      message: incoming.message,
      e2eeVerified: incoming.e2eeVerified,
      latencyMs: incoming.latencyMs,
      remoteDeviceName: incoming.remoteDeviceName ?? prev.remoteDeviceName,
      defaultWorkdir: incoming.defaultWorkdir ?? prev.defaultWorkdir,
      version: incoming.version ?? prev.version,
      providers: prev.providers,
      routeKind: incoming.routeKind,
      activeEndpoint: incoming.activeEndpoint,
    );
  }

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
      _sessions = [];
      _projects = null;
      _health = null;
      _loading = true;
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

  bool _sameSessions(List<AgentSession> next) {
    if (identical(_sessions, next)) return true;
    if (_sessions.length != next.length) return false;
    for (var i = 0; i < next.length; i++) {
      final a = _sessions[i];
      final b = next[i];
      if (a.id != b.id ||
          a.projectKey != b.projectKey ||
          a.projectAccess != b.projectAccess ||
          a.updatedAt != b.updatedAt ||
          a.running != b.running ||
          a.title != b.title ||
          a.projectName != b.projectName ||
          a.workdir != b.workdir ||
          a.providerId != b.providerId ||
          a.model != b.model ||
          a.source != b.source ||
          a.artifactCount != b.artifactCount ||
          a.originForm != b.originForm ||
          a.remoteSessionId != b.remoteSessionId) {
        return false;
      }
    }
    return true;
  }

  bool _sameHealth(BridgeHealthResult? a, BridgeHealthResult? b) {
    if (identical(a, b)) return true;
    if (a == null || b == null) return false;
    return a.reachable == b.reachable &&
        a.routeKind == b.routeKind &&
        a.providers.length == b.providers.length &&
        a.message == b.message;
  }

  void _onWatchUpdate() {
    if (!mounted) return;
    final wHealth = SessionWatchService.instance.healthOf(widget.device.id);
    final wSessions = SessionWatchService.instance.sessionsOf(widget.device.id);
    if (wHealth == null && wSessions == null) return;
    final effHealth = wHealth != null ? _preserveCachedProviders(wHealth) : null;
    final healthChanged = effHealth != null && !_sameHealth(_health, effHealth);
    final sessionsChanged = wSessions != null && !_sameSessions(wSessions);
    if (!healthChanged && !sessionsChanged && !_loading) return;
    if (sessionsChanged) {
      unawaited(SessionSummaryCache.save(widget.device.id, wSessions));
    }
    setState(() {
      if (effHealth != null) _health = effHealth;
      if (wSessions != null) _sessions = wSessions;
      _loading = false;
    });
  }

  Future<void> _loadCacheThenRefresh() async {
    final client = _client;
    final wHealth = SessionWatchService.instance.healthOf(widget.device.id);
    final wSessions = SessionWatchService.instance.sessionsOf(widget.device.id);
    if (wSessions != null) {
      if (mounted) {
        setState(() {
          if (wHealth != null) _health = wHealth;
          _sessions = wSessions;
          _loading = false;
        });
      }
      await _refresh(silent: true);
      return;
    }
    var seededCache = false;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!mounted || client != _client) return;
      final rawProv = prefs.getString(_providersCacheKey);
      BridgeHealthResult? cachedHealth;
      if (rawProv != null && rawProv.isNotEmpty) {
        final pm = jsonDecode(rawProv) as Map<String, dynamic>;
        final provs = ((pm['providers'] as List<dynamic>?) ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(AgentProviderInfo.fromJson)
            .toList();
        if (provs.isNotEmpty) {
          cachedHealth = BridgeHealthResult(
            reachable: false,
            message: S.t('已加载本地缓存，正在连接主机...', 'Loaded local cache, connecting...'),
            remoteDeviceName: pm['remoteDeviceName'] as String?,
            defaultWorkdir: pm['defaultWorkdir'] as String?,
            version: pm['version'] as String?,
            providers: provs,
          );
        }
      }
      final list = SessionWatchService.instance.sessionsOf(widget.device.id) ??
          SessionSummaryCache.read(prefs, widget.device.id);
      if ((list.isNotEmpty || cachedHealth != null) && mounted) {
        seededCache = true;
        setState(() {
          if (cachedHealth != null) _health = cachedHealth;
          if (list.isNotEmpty) _sessions = list;
          _loading = false;
        });
      }
    } catch (_) {}
    await _refresh(silent: seededCache);
  }

  Future<void> _refresh({bool silent = false}) async {
    final client = _client;
    if (!silent && !_loading) setState(() => _loading = true);
    final healthFuture = _client.checkHealth();
    final sessionsFuture = _client.listSessionSnapshot().then<SessionSnapshot?>(
          (v) => v,
          onError: (_) => null,
        );
    final rawHealth = await healthFuture;
    final snapshot = await sessionsFuture;
    final fetched = snapshot?.sessions;
    if (!mounted || client != _client) return;
    _projects = snapshot?.projects;
    final health = _preserveCachedProviders(rawHealth);
    if (fetched != null) {
      unawaited(SessionSummaryCache.save(widget.device.id, fetched));
    }
    if (rawHealth.reachable && rawHealth.providers.isNotEmpty) {
      try {
        final prefs = await SharedPreferences.getInstance();
        if (!mounted || client != _client) return;
        await prefs.setString(
          _providersCacheKey,
          jsonEncode({
            'remoteDeviceName': rawHealth.remoteDeviceName,
            'defaultWorkdir': rawHealth.defaultWorkdir,
            'version': rawHealth.version,
            'providers': [for (final p in rawHealth.providers) p.toJson()],
          }),
        );
      } catch (_) {}
      if (!mounted || client != _client) return;
      client.getWorkspaceSync().then((syncData) {
        if (syncData == null) return;
        final watched = ((syncData['watchedSessions'] as List<dynamic>?) ?? const [])
            .map((e) => e.toString())
            .toList();
        if (watched.isNotEmpty) {
          _prefs.mergeWatchedFromSync(watched);
        }
      });
    }
    final sessions = fetched ?? _sessions;
    final changed = !_sameHealth(_health, health) || !_sameSessions(sessions) || _loading;
    if (!changed) {
      _health = health;
      return;
    }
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
  List<CreateProjectOption> _recentProjectOptions() {
    final sorted = List<AgentSession>.from(_sessions)
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    final choices = <String, String>{};
    for (final s in sorted) {
      final wd = s.workdir.trim();
      if (s.canCreateHere) choices[wd] = s.displayProjectName;
    }
    for (final p in _projects ?? const <BridgeProject>[]) {
      if (p.canCreate) {
        choices[p.dir] = p.name.isEmpty ? p.dir : p.name;
      } else {
        choices.remove(p.dir);
      }
    }
    final fallback = _health?.defaultWorkdir?.trim() ?? '';
    if (_projects == null && fallback.isNotEmpty) {
      choices.putIfAbsent(fallback, () => fallback);
    }
    final names = <String, int>{};
    for (final name in choices.values) {
      names[name] = (names[name] ?? 0) + 1;
    }
    return [
      for (final e in choices.entries)
        CreateProjectOption(name: names[e.value] == 1 ? e.value : e.key, workdir: e.key),
    ];
  }

  Future<void> _createSession({
    String? workdir,
    String? projectName,
    String? providerId,
  }) async {
    final providers = _health?.providers ?? const [];
    if (providers.isEmpty) return;
    final client = _client;
    final choices = _recentProjectOptions();
    if (projectName != null && (workdir == null || workdir.trim().isEmpty)) return;
    final input = await showModalBottomSheet<CreateSessionInput>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => CreateSessionSheet(
        providers: providers,
        defaultWorkdir: workdir ?? (choices.length == 1 ? choices.single.workdir : ''),
        lockedProjectName: projectName,
        initialProviderId: providerId ?? _providerFilter,
        recentProjects: choices,
      ),
    );
    if (input == null || !mounted || client != _client) return;
    try {
      final sess = await client.createSession(
        providerId: input.providerId,
        title: input.title,
        workdir: input.workdir,
        model: input.model,
      );
      if (!mounted || client != _client) return;
      setState(() => _sessions = [sess, ..._sessions]);
      await _openChat(sess, initialReasoningEffort: input.reasoningEffort);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  Future<void> _openChat(
    AgentSession sess, {
    String initialReasoningEffort = '',
  }) async {
    if (!sess.canView) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(AgentSession.accessHint)));
      return;
    }
    DockAlertCenter.instance.markSessionRead(sess.id, deviceId: widget.device.id);
    await Navigator.of(context).push(
      buildSlidePageRoute(
        ChatScreen(
          client: _client,
          session: sess,
          availableModels: _modelsFor(sess.providerId),
          allSessions: _sessions,
          providers: _health?.providers ?? const [],
          defaultWorkdir: _health?.defaultWorkdir ?? '',
          initialReasoningEffort: initialReasoningEffort,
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
    final pinned = _prefs.isProjectPinned(projectName);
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
                  _prefs.togglePinProject(projectName);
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
    final pinned = _prefs.isSessionPinned(sess.id);
    final watched = _prefs.isSessionWatched(sess.id);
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
                leading: Icon(
                  watched ? LucideIcons.bellOff : LucideIcons.bellRing,
                  color: const Color(0xFFF59E0B),
                ),
                title: Text(
                  watched
                      ? S.t('取消重要结束提醒', 'Disable Important Alert')
                      : S.t('设为重要会话（结束强提醒）', 'Mark Important (Strong Alert)'),
                  style: TextStyle(color: p.textPrimary, fontSize: 14.5),
                ),
                subtitle: Text(
                  S.t('任务结束后高优横幅提醒并支持后台监听', 'High-priority heads-up notification when done'),
                  style: TextStyle(color: p.textSecondary, fontSize: 11.5),
                ),
                onTap: () async {
                  Navigator.of(ctx).pop();
                  final client = _client;
                  await _prefs.toggleWatchSession(sess.id);
                  unawaited(client.putWorkspaceSync({
                    'watchedSessions': _prefs.watchedSessions.toList(),
                  }));
                  AppPreferences.instance.hapticLight();
                },
              ),
              ListTile(
                leading: Icon(Icons.push_pin_outlined, color: p.brandStart),
                title: Text(
                    pinned ? S.t('取消置顶', 'Unpin') : S.t('置顶会话', 'Pin Session'),
                    style: TextStyle(color: p.textPrimary, fontSize: 14.5)),
                onTap: () {
                  Navigator.of(ctx).pop();
                  _prefs.togglePinSession(sess.id);
                },
              ),
              ListTile(
                leading: Icon(Icons.visibility_off_outlined, color: p.danger),
                title: Text(S.t('隐藏此会话', 'Hide Session'),
                    style: TextStyle(color: p.danger, fontSize: 14.5)),
                onTap: () {
                  Navigator.of(ctx).pop();
                  _prefs.hideSession(sess.id);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<MapEntry<String, List<AgentSession>>> _groupedByProject(List<AgentSession> list) {
    final prefs = _prefs;
    final map = <String, List<AgentSession>>{};
    final paths = <String, Set<String>>{};
    for (final s in list) {
      paths.putIfAbsent(s.projectName, () => <String>{}).add(s.workdir);
    }
    for (final s in list) {
      final distinct = paths[s.projectName]!.length > 1;
      final label = distinct && s.workdir.isNotEmpty ? s.workdir : s.projectName;
      map.putIfAbsent(label, () => []).add(s);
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
      final au = isUngroupedProjectName(a.key) ? 1 : 0;
      final bu = isUngroupedProjectName(b.key) ? 1 : 0;
      if (au != bu) return au - bu;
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
        SessionStreamManager.forDevice(widget.device.id).streamingIdsNotifier,
        WorkspacePrefs.instance,
        DockAlertCenter.instance,
      ]),
      builder: (context, _) {
        final streamingIds = _health?.reachable == false
            ? const <String>{}
            : SessionStreamManager.forDevice(widget.device.id).streamingIdsNotifier.value;
        final prefs = _prefs;
        final activeRunCount = _sessions
            .where((s) => s.running || streamingIds.contains(s.id))
            .length;
        final routeLabel = _health?.routeKind == 'lan'
            ? S.t('LAN 直连', 'LAN')
            : (_health?.routeKind == 'relay'
                ? S.t('Relay 中继', 'Relay')
                : S.t('已连接', 'Connected'));
        final effectiveStatus = _loading
            ? S.t('正在同步...', 'Syncing...')
            : (ok
                ? (activeRunCount > 0
                    ? S.t(
                        '$routeLabel · ${_health!.latencyMs}ms · $activeRunCount 运行中',
                        '$routeLabel · ${_health!.latencyMs}ms · $activeRunCount running',
                      )
                    : '$routeLabel · ${_health!.latencyMs}ms')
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
              IconButton(
                tooltip: S.t('主机诊断日志', 'Bridge Diagnostics'),
                onPressed: ok
                    ? () {
                        AppPreferences.instance.hapticLight();
                        Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => BridgeDiagnosticsScreen(client: _client),
                          ),
                        );
                      }
                    : null,
                icon: Icon(
                  LucideIcons.activity,
                  size: 19,
                  color: ok ? p.textSecondary : p.textSecondary.withValues(alpha: 0.35),
                ),
              ),
              IconButton(
                tooltip: S.t('新建会话', 'New Session'),
                onPressed: ok ? () => _createSession() : null,
                icon: Icon(
                  Icons.edit_square,
                  size: 20,
                  color: ok ? p.textPrimary : p.textSecondary.withValues(alpha: 0.35),
                ),
              ),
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
              key: PageStorageKey<String>('workspace_list_${widget.device.id}'),
              padding: EdgeInsets.fromLTRB(6, 4, 6, widget.embedded ? 108 : 28),
              children: [
                ApprovalBanner(deviceId: widget.device.id),
                _buildToolbar(
                  p,
                  filtered.length,
                  totalProjectCount,
                  visibleSessions.length,
                  providerCounts,
                ),
                if (filtered.isEmpty && _loading)
                  const WorkspaceSkeletonList(itemCount: 4)
                else if (filtered.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 64),
                    child: Center(
                      child: Text(
                        _query.trim().isEmpty && _providerFilter == null
                            ? S.t('暂无会话，点击右上角新建', 'No sessions yet — tap + above to start')
                            : S.t('暂无匹配的会话', 'No matching sessions'),
                        style: TextStyle(color: p.textSecondary, fontSize: 13.5),
                      ),
                    ),
                  )
                else if (_view == _WorkspaceView.recent) ...[
                  if (runningList.isNotEmpty)
                    _buildRecentCard(
                      p,
                      title: S.t('进行中', 'Running'),
                      badge: '${runningList.length}',
                      accent: p.onlineGreen,
                      items: runningList,
                      streamingIds: streamingIds,
                      prefs: prefs,
                    ),
                  if (normalList.isNotEmpty)
                    _buildRecentCard(
                      p,
                      title: S.t('最近对话', 'Recent Chats'),
                      badge: q.isEmpty && !_showAllRecent && normalList.length > _recentLimit
                          ? '$_recentLimit / ${normalList.length}'
                          : '${normalList.length}',
                      accent: p.brandStart,
                      items: (q.isNotEmpty || _showAllRecent)
                          ? normalList
                          : normalList.take(_recentLimit).toList(),
                      streamingIds: streamingIds,
                      prefs: prefs,
                      totalCount: normalList.length,
                      canToggleExpand: q.isEmpty && normalList.length > _recentLimit,
                    ),
                ] else if (_providerFilter == null)
                  for (final sec in providerSections)
                    ProviderWorkspaceSection(
                      deviceId: widget.device.id,
                      key: ValueKey('prov_sec_${sec.key}'),
                      providerId: sec.key,
                      projects: sec.value,
                      pinnedProjectNames: prefs.pinnedProjects,
                      pinnedSessionIds: prefs.pinnedSessions,
                      watchedSessionIds: prefs.watchedSessions,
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
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
                    child: Container(
                      decoration: BoxDecoration(
                        color: p.surface,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: p.border.withValues(alpha: 0.72),
                        ),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (var i = 0; i < projects.length; i++)
                            ProjectSessionGroup(
                              deviceId: widget.device.id,
                              key: ValueKey('proj_${_providerFilter}_${projects[i].key}'),
                              projectName: projects[i].key,
                              sessions: projects[i].value,
                              isPinned: prefs.isProjectPinned(projects[i].key),
                              pinnedSessionIds: prefs.pinnedSessions,
                              watchedSessionIds: prefs.watchedSessions,
                              streamingIds: streamingIds,
                              showProviderBadge: false,
                              showDivider: i < projects.length - 1,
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
    final hiddenCnt = _prefs.hiddenSessions.length;
    final availIds = (_health?.providers ?? const <AgentProviderInfo>[])
        .where((pr) => pr.available)
        .map((pr) => pr.id)
        .toSet();
    final agents = <(String?, String)>[
      (null, S.t('全部应用', 'All Apps')),
      ('antigravity', 'Antigravity'),
      ('codex', 'Codex'),
      ('dsh', 'DeepSeek'),
      ('workbuddy', 'WorkBuddy'),
      ('opencode', 'OpenCode'),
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
                  onPressed: _prefs.restoreAllHidden,
                  child: Icon(LucideIcons.eye, size: 15, color: p.textSecondary),
                ),
              ],
            ],
          ),
          const SizedBox(height: 8),
          ProviderFilterDropdown(
            selectedId: _providerFilter,
            height: 44,
            options: [
              for (final (id, label) in agents)
                ProviderFilterOption(
                  id: id,
                  label: label,
                  count: id == null ? totalCount : (providerCounts[id] ?? 0),
                  online: id != null && availIds.contains(id),
                ),
            ],
            onChanged: (id) => setState(() => _providerFilter = id),
          ),
          const SizedBox(height: 8),
          Container(
            height: 36,
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(
              color: p.surfaceElevated,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: [
                _segBtn(p, _WorkspaceView.projects, S.t('项目 ($projectCount)', 'Projects ($projectCount)')),
                _segBtn(
                  p,
                  _WorkspaceView.recent,
                  _query.isEmpty && !_showAllRecent && sessionCount > _recentLimit
                      ? S.t('最近 ($_recentLimit)', 'Recent ($_recentLimit)')
                      : S.t('最近 ($sessionCount)', 'Recent ($sessionCount)'),
                ),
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

  Widget _buildRecentCard(
    AppPalette p, {
    required String title,
    required String badge,
    required Color accent,
    required List<AgentSession> items,
    required Set<String> streamingIds,
    required HostWorkspacePrefs prefs,
    int? totalCount,
    bool canToggleExpand = false,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 2, 8, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 7),
            child: Row(
              children: [
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(color: accent, shape: BoxShape.circle),
                ),
                const SizedBox(width: 7),
                Text(
                  title,
                  style: TextStyle(
                    color: p.textPrimary,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  badge,
                  style: TextStyle(
                    color: p.textSecondary,
                    fontSize: 11.5,
                    fontFamily: AppTheme.monoFamily,
                  ),
                ),
              ],
            ),
          ),
          Container(
            decoration: BoxDecoration(
              color: p.surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: p.border.withValues(alpha: 0.72)),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < items.length; i++) ...[
                  SessionRowTile(
                    deviceId: widget.device.id,
                    session: items[i],
                    showProvider: _providerFilter == null,
                    isStreaming: streamingIds.contains(items[i].id),
                    isPinned: prefs.isSessionPinned(items[i].id),
                    isWatched: prefs.isSessionWatched(items[i].id),
                    onTap: () => _openChat(items[i]),
                    onLongPress: () => _showSessionActions(items[i]),
                  ),
                  if (i < items.length - 1 || canToggleExpand)
                    Divider(
                      height: 1,
                      indent: 14,
                      endIndent: 14,
                      color: p.border.withValues(alpha: 0.45),
                    ),
                ],
                if (canToggleExpand)
                  InkWell(
                    onTap: () => setState(() => _showAllRecent = !_showAllRecent),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 11),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            _showAllRecent
                                ? LucideIcons.chevronUp
                                : LucideIcons.chevronDown,
                            size: 14,
                            color: p.brandStart,
                          ),
                          const SizedBox(width: 5),
                          Text(
                            _showAllRecent
                                ? S.t('收起为最近 $_recentLimit 条', 'Show Top $_recentLimit Only')
                                : S.t(
                                    '展开全部最近对话（共 ${totalCount ?? items.length} 条）',
                                    'Show All Recent (${totalCount ?? items.length})',
                                  ),
                            style: TextStyle(
                              color: p.brandStart,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
