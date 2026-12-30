import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../models/bridge_models.dart';
import '../models/remote_device.dart';
import '../services/app_preferences.dart';
import '../services/approval_center.dart';
import '../services/direct_bridge_client.dart';
import '../services/dock_alert_center.dart';
import '../services/project_view_preferences.dart';
import '../services/session_stream_manager.dart';
import '../services/session_summary_cache.dart';
import '../services/session_watch_service.dart';
import '../services/task_outcome.dart';
import '../services/workspace_catalog.dart';
import '../services/workspace_identity.dart';
import '../services/workspace_prefs.dart';
import '../widgets/agent_brand_logo.dart';
import '../widgets/approval_banner.dart';
import '../widgets/create_session_sheet.dart';
import '../widgets/motion_widgets.dart';
import '../widgets/project_session_group.dart';
import '../widgets/provider_workspace_section.dart';
import '../widgets/session_row_tile.dart';
import '../widgets/workspace_cards.dart';
import '../widgets/mesh_visuals.dart';
import 'bridge_diagnostics_screen.dart';
import 'chat_screen.dart';

class WorkspaceBrowser extends StatefulWidget {
  const WorkspaceBrowser({super.key, required this.devices, required this.embedded, this.onChooseHost});
  final List<RemoteDevice> devices;
  final bool embedded;
  final VoidCallback? onChooseHost;

  @override
  State<WorkspaceBrowser> createState() => _WorkspaceBrowserState();
}

class _WorkspaceBrowserState extends State<WorkspaceBrowser> {
  final _watch = SessionWatchService.instance;
  final _search = TextEditingController();
  final _searchExpanded = <Object, bool>{};
  final _legacy = <String, List<AgentSession>>{};
  final _stamps = <String, Object?>{};
  final _creating = <String>{};
  bool _retrying = false;
  bool _searching = false;
  late WorkspaceView _view = _multi || !AppPreferences.instance.defaultProjectsView
      ? WorkspaceView.recent
      : WorkspaceView.projects;
  ProjectViewPreferences? _preferences;
  ProjectHistory? _history;
  late String _scopeKey;
  WorkspaceScope? _scope;
  ProjectGrouping _grouping = ProjectGrouping.agent;
  ProjectSort _sort = ProjectSort.desktop;
  WorkspaceCatalog? _catalog;
  bool get _multi => widget.devices.length > 1;
  bool _current(RemoteDevice host) =>
      mounted &&
      (!host.hasE2ee || _watch.matchesBinding(host)) &&
      widget.devices.any((d) => pairingKey(d) == pairingKey(host));
  bool _ready(RemoteDevice d) =>
      _current(d) &&
      _watch.matchesBinding(d) &&
      _watch.healthOf(d.id)?.reachable == true &&
      !_watch.catalogStale(d.id) &&
      !_watch.syncing(d.id);

  @override
  void initState() {
    super.initState();
    unawaited(WorkspacePrefs.instance.ensureLoaded());
    _bindHosts();
    _watch.addListener(_onWatch);
    WorkspacePrefs.instance.addListener(_invalidate);
    ProjectViewPreferences.revision.addListener(_applyPreferences);
  }

  @override
  void didUpdateWidget(covariant WorkspaceBrowser oldWidget) {
    super.didUpdateWidget(oldWidget);
    final before = oldWidget.devices;
    if (before.length != widget.devices.length ||
        before.indexed.any((entry) => entry.$2 != widget.devices[entry.$1])) {
      _catalog = null;
      _bindHosts();
    }
  }

  void _bindHosts() {
    final workspace = ProjectViewPreferences.workspaceFor(widget.devices);
    if (_preferences?.workspace != workspace) {
      _scopeKey = workspace;
      _preferences = null;
      _scope = null;
      _history = null;
      _legacy.clear();
      _searchExpanded.clear();
      unawaited(_restorePreferences(workspace));
    }
    for (final host in widget.devices) {
      if (host.hasE2ee) {
        _watch.watchDevice(host);
      } else {
        unawaited(_readLegacy(host));
      }
    }
  }

  Future<void> _readLegacy(RemoteDevice host) async {
    final prefs = await SharedPreferences.getInstance();
    if (!_current(host)) return;
    try {
      _legacy[host.id] = SessionSummaryCache.read(prefs, host.id, clientId: host.clientDeviceId);
      _invalidate();
    } on FormatException {
      // A damaged legacy cache is not an authority for an active pairing.
    }
  }

  Future<void> _restorePreferences(String workspace) async {
    final prefs = await ProjectViewPreferences.initialize();
    if (!mounted || workspace != _scopeKey) return;
    _preferences = ProjectViewPreferences(prefs, workspace);
    _applyPreferences();
  }

  void _applyPreferences() {
    final settings = _preferences;
    if (!mounted || settings == null) return;
    setState(() {
      if (_sort != settings.sort) _catalog = null;
      if (_grouping != settings.grouping || _scope != settings.scope) _searchExpanded.clear();
      _grouping = settings.grouping;
      _scope = settings.scope;
      _sort = settings.sort;
      _history = settings.history(_grouping);
    });
  }

  void _toggle(String id, bool open) {
    if (_history == null) return;
    setState(() {
      if (_search.text.trim().isEmpty) {
        unawaited(_history!.toggle(id, open));
      } else {
        _searchExpanded[id] = open;
      }
    });
  }

  @override
  void dispose() {
    _watch.removeListener(_onWatch);
    WorkspacePrefs.instance.removeListener(_invalidate);
    ProjectViewPreferences.revision.removeListener(_applyPreferences);
    _search.dispose();
    super.dispose();
  }

  void _invalidate() {
    if (mounted) setState(() => _catalog = null);
  }

  void _onWatch() {
    if (!mounted) return;
    setState(() {
      if (widget.devices.any((d) => _stamps[d.id] != _watch.catalogStamp(d.id))) _catalog = null;
    });
  }

  WorkspaceCatalog _buildCatalog() {
    _stamps.clear();
    final rows = <CatalogRow>[];
    for (final host in widget.devices) {
      if (host.hasE2ee && !_watch.matchesBinding(host)) continue;
      _stamps[host.id] = _watch.catalogStamp(host.id);
      final prefs = WorkspacePrefs.instance.forDevice(host.id);
      final streams = SessionStreamManager.forDevice(host.id);
      final online = _watch.healthOf(host.id)?.reachable == true;
      final all = host.hasE2ee ? _watch.sessionsOf(host.id) : _legacy[host.id];
      for (final s in all ?? const <AgentSession>[]) {
        if (prefs.isSessionHidden(s.id)) continue;
        rows.add(
          CatalogRow(
            HostedSession(host, s),
            pinned: prefs.sessionPin(s, host) != null,
            watched: prefs.isSessionWatched(s.id),
            running:
                online &&
                (streams.isStreaming(s.id) || _watch.isRemoteRunning(s.id, deviceId: host.id)),
          ),
        );
      }
    }
    return WorkspaceCatalog(rows, sort: _sort);
  }

  Future<void> _refresh() => _multi ? _watch.pollNow() : _watch.retryHost(widget.devices.single);

  Widget _unavailable(BridgeFailure failure) {
    final running = _view == WorkspaceView.running;
    return Padding(
      key: const Key('workspace-status-unknown'),
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
      child: Column(
        children: [
          Text(
            running ? S.t('暂时无法确认任务状态', 'Task status unavailable')
                : S.t('暂时无法同步会话', 'Sessions unavailable'),
            style: TextStyle(color: context.palette.textPrimary, fontWeight: FontWeight.w600),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 6),
          Text(
            switch (failure) {
              BridgeFailure.network => S.t('手机当前离线，联网后将自动同步。', 'Your phone is offline. Sync resumes when connected.'),
              BridgeFailure.auth => failure.label,
              BridgeFailure.offline => S.t('电脑当前离线，连接后将自动同步。', 'Your computer is offline. Sync resumes when connected.'),
              _ => S.t('正在尝试恢复连接，连上后将自动更新。', 'Reconnecting. The list will update automatically.'),
            },
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: context.palette.textSecondary),
          ),
          const SizedBox(height: 10),
          TextButton.icon(
            key: const Key('workspace-retry'),
            onPressed: _retrying ? null : () async {
              setState(() => _retrying = true);
              try {
                await _refresh();
              } finally {
                if (mounted) setState(() => _retrying = false);
              }
            },
            icon: const Icon(Icons.refresh, size: 18),
            label: Text(_retrying ? S.t('正在重试…', 'Retrying…') : S.t('重试连接', 'Retry connection')),
          ),
        ],
      ),
    );
  }

  void _message(String text) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  bool _present(HostedSession item) {
    if (!_current(item.host)) return false;
    final rows = item.host.hasE2ee ? _watch.sessionsOf(item.host.id) : _legacy[item.host.id];
    return rows?.any((s) => s.id == item.session.id && s.sendTarget == item.session.sendTarget) == true;
  }

  Future<void> _open(HostedSession item, {String initialEffort = '', bool created = false}) async {
    final host = item.host;
    final session = item.session;
    if (!_current(host)) return;
    if (!created && !_present(item)) {
      _changed();
      return;
    }
    if (!session.canView) {
      _message(AgentSession.accessHint);
      return;
    }
    final health = _watch.healthOf(host.id);
    final providers = health?.providers ?? const <AgentProviderInfo>[];
    final models = providers.where((p) => p.id == session.providerId).expand((p) => p.models).toList();
    final rows = _watch.sessionsOf(host.id) ?? const <AgentSession>[];
    await Navigator.of(context).push(
      buildSlidePageRoute(
        ChatScreen(
          client: DirectBridgeClient(host),
          session: session,
          availableModels: models,
          initialReasoningEffort: initialEffort,
          allSessions: rows.any((s) => s.id == session.id) ? rows : [session, ...rows],
          providers: providers,
          defaultWorkdir: health?.defaultWorkdir ?? session.workdir,
        ),
      ),
    );
    if (_current(host)) await _watch.pollNow(overrideDevice: host);
  }

  List<CreateProjectOption> _choices(RemoteDevice host) {
    final choices = <String, String>{};
    final projects = _watch.projectsOf(host.id);
    if (projects != null) {
      for (final p in projects.where((p) => p.canCreate)) {
        choices[p.dir] = p.name.isEmpty ? p.dir : p.name;
      }
    } else {
      for (final s in _watch.sessionsOf(host.id) ?? const <AgentSession>[]) {
        if (canCreateFromSession(s)) choices[s.workdir] = s.displayProjectName;
      }
      final fallback = _watch.healthOf(host.id)?.defaultWorkdir ?? '';
      if (fallback.isNotEmpty) choices.putIfAbsent(fallback, () => fallback);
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

  List<WorkspaceScope> _targets(CatalogProject project) {
    final host = project.host;
    if (!_ready(host)) return const [];
    final providers = _watch.healthOf(host.id)?.providers ?? const <AgentProviderInfo>[];
    return project.createTargets(providers);
  }

  Future<WorkspaceScope?> _selectTarget(CatalogProject project) async {
    final choices = _targets(project);
    if (choices.length <= 1) return choices.firstOrNull;
    return showModalBottomSheet<WorkspaceScope>(
      context: context,
      useSafeArea: true,
      builder: (ctx) => ProjectTargetSheet(project: project, choices: choices),
    );
  }

  void _changed() =>
      _message(S.t('主机、来源或项目权限已变化，请刷新后重试。', 'Host, source or access changed. Refresh to retry.'));

  bool _canCreate(CatalogProject project, WorkspaceScope target) {
    final id = project.host.id;
    return _ready(project.host) &&
        project.allowsCreation(
          target,
          providers: _watch.healthOf(id)?.providers ?? const [],
          sessions: _watch.sessionsOf(id) ?? const [],
          projects: _watch.projectsOf(id),
        );
  }

  Future<void> _create([CatalogProject? project]) async {
    final filter = _scope;
    final hosts = widget.devices;
    final target =
        project?.host ??
        (_multi
            ? await showModalBottomSheet<RemoteDevice>(
                context: context,
                useSafeArea: true,
                builder: (ctx) => SafeArea(
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      for (final host in hosts)
                        ListTile(
                          title: Text(host.name),
                          subtitle: Text(_status(host)),
                          enabled: _ready(host),
                          onTap: () => Navigator.pop(ctx, host),
                        ),
                    ],
                  ),
                ),
              )
            : widget.devices.single);
    if (!mounted ||
        target == null ||
        !_current(target) ||
        !_ready(target) ||
        !_creating.add(target.id)) {
      return;
    }
    try {
      final origin = project == null ? filter : await _selectTarget(project);
      if (!mounted || !_current(target) || (project != null && origin == null)) return;
      if (!_ready(target) || (project != null && !_canCreate(project, origin!))) {
        _changed();
        return;
      }
      final providers = _watch.healthOf(target.id)?.providers ?? const <AgentProviderInfo>[];
      if (providers.isEmpty) {
        _message(S.t('当前没有可用智能体，请刷新主机。', 'No agents available. Refresh the host.'));
        return;
      }
      final choices = _choices(target);
      final input = await showModalBottomSheet<CreateSessionInput>(
        context: context,
        useSafeArea: true,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (_) => CreateSessionSheet(
          providers: providers,
          defaultWorkdir: project?.dir ?? (choices.length == 1 ? choices.single.workdir : ''),
          lockedProjectName: project?.name,
          initialProviderId: origin?.provider,
          lockedOriginForm: origin?.origin,
          recentProjects: choices,
        ),
      );
      if (input == null || !_current(target)) return;
      final currentProviders = _watch.healthOf(target.id)?.providers ?? const <AgentProviderInfo>[];
      if (!_ready(target) ||
          _watch.projectsOf(target.id)?.any((p) => p.dir == input.workdir && !p.canCreate) == true ||
          !currentProviders.any((p) => p.id == input.providerId && p.supports(input.originForm)) ||
          (origin != null &&
              (input.providerId != origin.provider ||
                  (origin.origin.isNotEmpty && input.originForm != origin.origin))) ||
          (project != null && (input.workdir != project.dir || !_canCreate(project, origin!))) ||
          (choices.any((c) => c.workdir == input.workdir) &&
              !_choices(target).any((c) => c.workdir == input.workdir))) {
        _changed();
        return;
      }
      final session = await DirectBridgeClient(target).createSession(
        providerId: input.providerId,
        title: input.title,
        workdir: input.workdir,
        originForm: input.originForm,
        model: input.model,
      );
      if (_current(target)) {
        if (session.providerId != input.providerId ||
            (project != null && session.workdir != project.dir) ||
            (session.originForm.isNotEmpty &&
                input.originForm != null &&
                session.origin != input.originForm)) {
          _changed();
          await _watch.pollNow(overrideDevice: target);
          return;
        }
        _creating.remove(target.id);
        await _open(
          HostedSession(target, session),
          initialEffort: input.reasoningEffort,
          created: true,
        );
      }
    } catch (e) {
      if (_current(target)) _message('$e');
    } finally {
      _creating.remove(target.id);
    }
  }

  Future<void> _actions(HostedSession item) async {
    final prefs = item.prefs;
    final id = item.session.id;
    final pin = prefs.sessionPin(item.session, item.host);
    final action = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            ListTile(
              leading: AgentBrandLogo(providerId: item.scope.provider, size: 22),
              title: Text('${item.host.name} · ${scopeLabel(item.scope)}'),
              subtitle: Text(item.session.workdir),
            ),
            ListTile(
              leading: const Icon(Icons.notifications_active_outlined),
              title: Text(
                prefs.isSessionWatched(id)
                    ? S.t('取消重点提醒', 'Stop watching')
                    : S.t('重点提醒', 'Watch session'),
              ),
              subtitle: Text(S.t('任务结束时强提醒，支持后台监听', 'Notify on completion, even in the background')),
              onTap: () => Navigator.pop(ctx, 'watch'),
            ),
            ListTile(
              leading: const Icon(Icons.push_pin_outlined),
              title: Text(pin != null ? S.t('取消置顶', 'Unpin') : S.t('置顶会话', 'Pin session')),
              onTap: () => Navigator.pop(ctx, 'pin'),
            ),
            ListTile(
              leading: const Icon(Icons.visibility_off_outlined),
              title: Text(S.t('隐藏此会话', 'Hide session')),
              onTap: () => Navigator.pop(ctx, 'hide'),
            ),
          ],
        ),
      ),
    );
    if (action == null || !_present(item)) return;
    if (action == 'pin' && prefs.sessionPin(item.session, item.host) == pin) {
      await prefs.togglePinSession(pin ?? sessionPinKey(pairingKey(item.host), item.session));
    }
    if (action == 'hide') await prefs.hideSession(id, pin: pin);
    if (action == 'watch') {
      await prefs.toggleWatchSession(id);
      if (_current(item.host)) {
        await DirectBridgeClient(item.host)
            .putWorkspaceSync({'watchedSessions': prefs.watchedSessions.toList()});
      }
    }
  }

  Future<void> _pin(CatalogProject project) async {
    final prefs = WorkspacePrefs.instance.forDevice(project.host.id);
    final selected = await showModalBottomSheet<WorkspaceScope>(
      context: context,
      useSafeArea: true,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            ListTile(
              title: Text(project.name),
              subtitle: Text('${project.host.name} · ${project.dir}'),
            ),
            for (final source in project.bySource.keys)
              ListTile(
                leading: const Icon(Icons.push_pin_outlined),
                title: Text(
                  project.pinnedSources.containsKey(source)
                      ? S.t('取消置顶', 'Unpin project')
                      : S.t('置顶项目', 'Pin project'),
                ),
                subtitle: Text(scopeLabel(source)),
                onTap: () => Navigator.pop(ctx, source),
              ),
          ],
        ),
      ),
    );
    if (selected == null || !_current(project.host)) return;
    if (!project.bySource[selected]!.any((row) => _present(row.item))) {
      _changed();
      return;
    }
    final existing = project.pinnedSources[selected];
    final id = existing ?? project.pinFor(selected);
    if (prefs.isProjectPinned(id) != (existing != null)) return;
    await prefs.togglePinProject(id);
  }

  String _status(RemoteDevice host) {
    final health = _watch.healthOf(host.id);
    final failure = health?.failure ?? (_watch.catalogStale(host.id) ? BridgeFailure.catalog : null);
    if (failure != null) {
      final last = _watch.lastCatalogSync(host);
      if (last == null) return failure.label;
      final time = last.toLocal().toString().substring(5, 16);
      return [failure.label, S.t('上次同步 $time', 'Last sync $time')].join(' · ');
    }
    if (_watch.syncing(host.id)) return S.t('正在同步', 'Syncing');
    if (health == null || !health.reachable) return S.t('未连接', 'Disconnected');
    return [
      if (health.routeKind == 'lan')
        S.t('局域网直连', 'LAN')
      else if (health.routeKind == 'relay')
        S.t('中继', 'Relay')
      else
        S.t('已连接', 'Connected'),
      if (health.latencyMs != null) '${health.latencyMs} ms',
    ].join(' · ');
  }

  String get _subtitle {
    if (!_multi) return _status(widget.devices.single);
    final n = widget.devices.length;
    final pending = widget.devices.where((h) => _watch.syncing(h.id)).length;
    if (pending > 0) return S.t('正在同步 · ${n - pending}/$n 台', 'Syncing · ${n - pending}/$n PCs');
    final failure = _watch.commonFailure(widget.devices.map((d) => d.id));
    if (failure != null) return failure.label;
    final online = widget.devices.where((d) => _watch.healthOf(d.id)?.reachable == true).length;
    return S.t('$online/$n 台在线', '$online/$n online');
  }

  String _sortLabel(ProjectSort order) => switch (order) {
    ProjectSort.desktop => S.t('跟随桌面', 'Desktop order'),
    ProjectSort.recent => S.t('最近活动', 'Last active'),
    ProjectSort.name => S.t('项目名称', 'Project name'),
  };

  String _groupLabel(ProjectGrouping group) => switch (group) {
    ProjectGrouping.agent => S.t('按智能体', 'By agent'),
    ProjectGrouping.project => S.t('按项目', 'By project'),
    ProjectGrouping.source => S.t('按来源', 'By source'),
  };

  Future<void> _chooseScope(WorkspaceCatalog catalog) async {
    final settings = _preferences;
    if (settings == null) return;
    final projectsView = _view == WorkspaceView.projects;
    final choices = <WorkspaceScope?, ({int projects, int sessions})>{
      null: (projects: catalog.projectCount, sessions: catalog.recent.length),
      for (final s in catalog.sections)
        s.scope: (
          projects: s.projects.length,
          sessions: s.projects.fold(0, (sum, p) => sum + p.rows.length),
        ),
    };
    if (_scope != null) choices.putIfAbsent(_scope, () => (projects: 0, sessions: 0));
    String counts(int projects, int sessions) => S.t(
      '$projects 个项目 · $sessions 个会话',
      "$projects ${projects == 1 ? 'project' : 'projects'} · $sessions ${sessions == 1 ? 'chat' : 'chats'}",
    );
    final result =
        await showModalBottomSheet<
          ({WorkspaceScope? scope, ProjectSort sort, ProjectGrouping grouping})
        >(
          context: context,
          useSafeArea: true,
          isScrollControlled: true,
          builder: (ctx) {
            Widget section(String title) => Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 16, 4),
              child: Text(
                title,
                style: TextStyle(
                  color: ctx.palette.textSecondary,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            );
            Widget? check(bool selected) =>
                selected ? Icon(Icons.check_rounded, color: ctx.palette.brandStart) : null;
            return SafeArea(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * .82),
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (projectsView) ...[
                        section(S.t('分组方式', 'Group by')),
                        for (final group in ProjectGrouping.values)
                          ListTile(
                            key: ValueKey('group_${group.name}'),
                            selected: group == _grouping,
                            title: Text(_groupLabel(group)),
                            trailing: check(group == _grouping),
                            onTap: () =>
                                Navigator.pop(ctx, (scope: _scope, sort: _sort, grouping: group)),
                          ),
                        const Divider(height: 1),
                      ],
                      section(S.t('来源筛选', 'Filter by source')),
                      for (final entry in choices.entries)
                        ListTile(
                          selected: _scope == entry.key,
                          leading: AgentBrandLogo(providerId: entry.key?.provider, size: 22),
                          minLeadingWidth: 24,
                          title: Text(
                            entry.key == null ? S.t('全部来源', 'All sources') : scopeLabel(entry.key!),
                          ),
                          subtitle: projectsView
                              ? Text(counts(entry.value.projects, entry.value.sessions))
                              : null,
                          trailing: projectsView
                              ? check(_scope == entry.key)
                              : Text('${entry.value.sessions}'),
                          onTap: () =>
                              Navigator.pop(ctx, (scope: entry.key, sort: _sort, grouping: _grouping)),
                        ),
                      if (projectsView) ...[
                        const Divider(height: 1),
                        section(S.t('项目排序', 'Project order')),
                        for (final order in ProjectSort.values)
                          ListTile(
                            key: ValueKey('sort_${order.name}'),
                            selected: order == _sort,
                            title: Text(_sortLabel(order)),
                            trailing: check(order == _sort),
                            onTap: () =>
                                Navigator.pop(ctx, (scope: _scope, sort: order, grouping: _grouping)),
                          ),
                      ],
                    ],
                  ),
                ),
              ),
            );
          },
        );
    if (!mounted || result == null || _preferences != settings) return;
    await settings.select(grouping: result.grouping, sort: result.sort, scope: result.scope);
  }

  Widget _toolbar(WorkspaceCatalog catalog) {
    final p = context.palette;
    final running = catalog.recent
        .where((r) => r.running && (_scope == null || _scope == r.scope))
        .length;
    Widget tab(WorkspaceView view, String label) {
      final selected = _view == view;
      return Semantics(
        selected: selected,
        button: true,
        child: InkWell(
          onTap: () => setState(() => _view = view),
          borderRadius: BorderRadius.circular(12),
          child: Container(
            constraints: const BoxConstraints(minWidth: 48, minHeight: 50),
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    fontSize: selected ? 17 : 15,
                    letterSpacing: -.2,
                    color: selected ? p.brandStart : p.textSecondary,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  ),
                ),
                if (view == WorkspaceView.running && running > 0) ...[
                  const SizedBox(width: 5),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(color: p.mint, borderRadius: BorderRadius.circular(7)),
                    child: Text(
                      '$running',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: p.onlineGreen),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    }

    final tabs = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        tab(WorkspaceView.recent, S.t('最近', 'Recent')),
        tab(WorkspaceView.projects, S.t('项目', 'Projects')),
        tab(WorkspaceView.running, S.t('运行中', 'Running')),
      ],
    );
    final scope = _scope;
    final label = scope == null
        ? _view == WorkspaceView.projects
              ? S.t('视图', 'View')
              : S.t('筛选', 'Filter')
        : '${providerCompactTag(scope.provider)} ${originName(scope.origin)}';
    final large = MediaQuery.textScalerOf(context).scale(14) > 18;
    final compact = scope == null && (large || MediaQuery.sizeOf(context).width < 350);
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 0, 14, 6),
      child: Row(
        children: [
          Expanded(
            child: SingleChildScrollView(scrollDirection: Axis.horizontal, child: tabs),
          ),
          if (compact)
            IconButton(
              key: const ValueKey('workspace_scope'),
              tooltip: label,
              onPressed: () => _chooseScope(catalog),
              icon: const Icon(Icons.tune_rounded, size: 20),
            )
          else ConstrainedBox(
            constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * .34),
            child: TextButton(
              key: const ValueKey('workspace_scope'),
              onPressed: () => _chooseScope(catalog),
              style: TextButton.styleFrom(
                foregroundColor: scope == null ? p.textSecondary : p.brandStart,
                minimumSize: const Size(48, 48),
                padding: const EdgeInsets.symmetric(horizontal: 4),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      label,
                      semanticsLabel: scope == null ? null : scopeLabel(scope),
                      maxLines: large || scope != null ? 2 : 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 5),
                  const Icon(Icons.tune_rounded, size: 17),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _toggleSearch() {
    setState(() {
      _searching = !_searching;
      _searchExpanded.clear();
      _search.clear();
    });
  }

  PreferredSizeWidget _header() {
    final p = context.palette;
    final host = widget.devices.first;
    final title = _multi ? S.t('全部主机', 'All hosts') : host.name;
    final hasHidden = widget.devices.any(
      (h) => WorkspacePrefs.instance.forDevice(h.id).hiddenSessions.isNotEmpty,
    );
    return AppBar(
      backgroundColor: p.canvas,
      automaticallyImplyLeading: !widget.embedded && !_searching,
      titleSpacing: widget.embedded || (!_searching && !Navigator.canPop(context)) ? 16 : 0,
      toolbarHeight: MediaQuery.textScalerOf(context).scale(48).clamp(70, 100).toDouble(),
      leading: _searching
          ? IconButton(
              tooltip: S.t('退出搜索', 'Close search'),
              icon: const Icon(Icons.arrow_back),
              onPressed: _toggleSearch,
            )
          : null,
      title: _searching
          ? TextField(
              controller: _search,
              autofocus: true,
              onChanged: (_) => setState(_searchExpanded.clear),
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: S.t('搜索项目、会话或来源', 'Search projects, sessions or sources'),
                isDense: true,
                suffixIcon: IconButton(
                  key: const ValueKey('clear_catalog_search'),
                  tooltip: S.t('清空搜索', 'Clear search'),
                  icon: const Icon(Icons.close, size: 18),
                  onPressed: () => setState(() {
                    _search.clear();
                    _searchExpanded.clear();
                    FocusScope.of(context).unfocus();
                  }),
                ),
              ),
            )
          : InkWell(
              onTap: widget.onChooseHost,
              child: Row(
                children: [
                  if (MediaQuery.sizeOf(context).width >= 350 && widget.embedded) ...[
                    Stack(
                      children: [
                        TintIcon(
                          _multi ? Icons.devices_rounded : Icons.desktop_windows_outlined,
                          accent: p.textPrimary,
                          size: 39,
                        ),
                        if (widget.devices.any(_ready))
                          Positioned(
                            bottom: 0,
                            right: 0,
                            child: Container(
                              width: 12,
                              height: 12,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: p.onlineGreen,
                                border: Border.all(color: p.canvas, width: 2),
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(width: 10),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 17,
                                  height: 1.35,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            if (widget.onChooseHost != null) const Icon(Icons.expand_more, size: 18),
                          ],
                        ),
                        Text(
                          _subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            height: 1.45,
                            fontWeight: FontWeight.w400,
                            color: p.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
      actions: _searching
          ? [const SizedBox(width: 12)]
          : [
              IconButton(
                key: const ValueKey('catalog_search'),
                tooltip: S.t('搜索', 'Search'),
                icon: const Icon(Icons.search),
                onPressed: _toggleSearch,
              ),
              PopupMenuButton<String>(
                icon: const Icon(Icons.more_horiz),
                tooltip: S.t('更多', 'More'),
                onSelected: (id) async {
                  if (id == 'refresh') await _refresh();
                  if (id == 'diagnostics' && mounted && _current(host)) {
                    await Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => BridgeDiagnosticsScreen(client: DirectBridgeClient(host)),
                      ),
                    );
                  }
                  if (id == 'show') {
                    for (final d in widget.devices) {
                      await WorkspacePrefs.instance.forDevice(d.id).restoreAllHidden();
                    }
                  }
                },
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: 'refresh',
                    child: Text(
                      !_multi && !_ready(host) ? S.t('重试连接', 'Retry connection') : S.t('刷新', 'Refresh'),
                    ),
                  ),
                  if (!_multi)
                    PopupMenuItem(
                      value: 'diagnostics',
                      child: Text(S.t('主机诊断日志', 'Bridge diagnostics')),
                    ),
                  if (hasHidden)
                    PopupMenuItem(value: 'show', child: Text(S.t('恢复隐藏会话', 'Restore hidden sessions'))),
                ],
              ),
              IconButton(
                tooltip: S.t('新建会话', 'New session'),
                icon: CircleAvatar(
                  radius: 18,
                  backgroundColor: widget.devices.any(_ready) ? p.textPrimary : p.surfaceElevated,
                  child: Icon(
                    Icons.edit_square,
                    size: 18,
                    color: widget.devices.any(_ready) ? p.canvas : p.textSecondary,
                  ),
                ),
                onPressed: widget.devices.any(_ready) ? () => _create() : null,
              ),
              const SizedBox(width: 6),
            ],
    );
  }

  bool _matchesApproval(CatalogRow row, PendingApproval item) {
    final s = row.session;
    return item.sessionId.isNotEmpty && item.sessionId == s.id && s.canControl &&
        (item.providerId.isEmpty || item.providerId == s.providerId) &&
        (item.projectName.isEmpty || item.projectName == s.displayProjectName);
  }

  String? _activity(CatalogRow row) {
    if (_multi) return null;
    if (!_ready(row.host)) return S.t('状态待确认', 'Status unconfirmed');
    if (ApprovalCenter.forDevice(row.host.id).items.any((a) => _matchesApproval(row, a))) {
      return S.t('等待审批', 'Awaiting approval');
    }
    return switch (SessionStreamManager.forDevice(row.host.id).localTaskState(row.session)) {
      LocalTaskState.unconfirmed => S.t('待核对', 'Check result'),
      LocalTaskState.interrupted => S.t('队列中断', 'Queue interrupted'),
      LocalTaskState.reconnecting => S.t('正在重连', 'Reconnecting'),
      LocalTaskState.queued => S.t('运行中 · 有排队任务', 'Running · more queued'),
      null => null,
    };
  }

  Widget _item(Object row, Map<Object, bool> expansion, {bool inlineSource = false, String? status}) {
    if (row is CatalogHeading) {
      final open = expansion[row.id] ?? true;
      return ProviderHeading(
        key: ValueKey(row.id),
        provider: row.provider,
        origin: row.origin == null ? null : originName(row.origin!),
        count: row.count,
        expanded: open,
        onToggle: () => _toggle(row.id, !open),
      );
    }
    if (row is ProjectSourceLabel) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(15, 9, 15, 4),
        child: Row(
          children: [
            AgentBrandLogo(providerId: row.scope.provider, size: 17),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                scopeLabel(row.scope),
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: context.palette.textSecondary,
                ),
              ),
            ),
            Text('${row.count}', style: TextStyle(fontSize: 12, color: context.palette.textSecondary)),
          ],
        ),
      );
    }
    if (row is ProjectHeader) {
      final project = row.project;
      final byProject = _grouping == ProjectGrouping.project;
      final scopes = project.bySource.keys;
      final detail = [
        if (_multi) project.host.name,
        if (!project.resolved && project.showPath) project.rows.first.session.title,
        if (project.showPath && project.dir.isNotEmpty) project.dir,
        if (!project.resolved) S.t('目录未确认', 'Unverified folder'),
        if (byProject && !row.expanded && scopes.length > 1)
          S.t('${scopes.length} 个来源', '${scopes.length} sources')
        else if (byProject && scopes.length == 1 && !row.expanded)
          scopeLabel(scopes.single)
        else if (!byProject && scopes.length > 1)
          scopes.map((s) => originName(s.origin)).toSet().join(' · '),
      ];
      return ProjectHeading(
        key: ValueKey(row.id),
        name: project.name,
        source: byProject || scopes.length != 1 ? null : originName(scopes.single.origin),
        detail: detail.isEmpty ? null : detail.join(' · '),
        count: row.matches,
        expanded: row.expanded,
        pinned: project.pinned,
        running: project.rows.any((r) => r.running),
        onToggle: () => _toggle(row.id, !row.expanded),
        onLongPress: !project.resolved ? null : () => _pin(project),
        onCreate: row.expanded && _targets(project).isNotEmpty ? () => _create(project) : null,
      );
    }
    final r = row as CatalogRow;
    if (_view == WorkspaceView.running && _search.text.trim().isEmpty) {
      return RunningDeck(
        key: ValueKey(r.id),
        rows: [r],
        multiHost: _multi,
        mint: r.scope.origin == 'desktop',
        activity: _activity,
        failure: (id) => _watch.healthOf(id)?.failure?.label,
        onOpen: _open,
        onActions: _actions,
      );
    }
    final projectView = _view == WorkspaceView.projects;
    final host = r.host;
    final failure = _watch.healthOf(host.id)?.failure;
    return SessionRowTile(
      key: ValueKey(r.id),
      session: r.session,
      workspace: true,
      projectLabel: r.projectLabel,
      hostLabel: _multi && !projectView ? host.name : failure?.label,
      deviceId: host.id,
      runningOverride: r.running,
      statusLabel: status,
      isPinned: r.pinned,
      isWatched: r.watched,
      showProvider: inlineSource || (!projectView && _scope == null && _catalog!.multipleProviders),
      showOrigin: inlineSource ||
          (_scope == null && (!projectView || _grouping == ProjectGrouping.agent)),
      showProject: !projectView,
      onTap: () => _open(r.item),
      onLongPress: () => _actions(r.item),
    );
  }

  @override
  Widget build(BuildContext context) {
    final intercept = _searching && TickerMode.valuesOf(context).enabled;
    return PopScope<void>(
      canPop: !intercept,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && intercept && _searching) _toggleSearch();
      },
      child: ListenableBuilder(
        listenable: Listenable.merge([
          DockAlertCenter.instance,
          if (!_multi && _view != WorkspaceView.projects) ...[
            ApprovalCenter.forDevice(widget.devices.single.id),
            SessionStreamManager.forDevice(widget.devices.single.id),
          ],
        ]),
        builder: (context, _) => _buildPage(context),
      ),
    );
  }

  Widget _buildPage(BuildContext context) {
    final catalog = _catalog ??= _buildCatalog();
    final q = _search.text.trim();
    final expanded = _history?.expanded ?? const <String, bool>{};
    final items = catalog.visible(
      view: _view,
      scope: _scope,
      query: q,
      expanded: expanded,
      grouping: _grouping,
      searchExpansion: _searchExpanded,
      initiallyExpandFirst: catalog.sections.length == 1,
    );
    // Hide the extra source heading only for singletons. Several sessions
    // with the same source keep one shared heading and the original row layout.
    final inlineSources = Set<Object>.identity();
    if (_view == WorkspaceView.projects && _grouping == ProjectGrouping.project) {
      for (var i = 0; i + 1 < items.length; i++) {
        final label = items[i];
        if (label is ProjectSourceLabel && label.count == 1 && items[i + 1] is CatalogRow) {
          inlineSources.add(items[i + 1]);
        }
      }
      items.removeWhere((row) => row is ProjectSourceLabel && row.count == 1);
    }
    final home = _view == WorkspaceView.recent && q.isEmpty;
    final attention = <CatalogRow, String>{};
    var approvalsInList = false;
    if (home && !_multi && _scope == null && _ready(widget.devices.single)) {
      final hostId = widget.devices.single.id;
      final approvals = ApprovalCenter.forDevice(hostId).items;
      final streams = SessionStreamManager.forDevice(hostId);
      final visible = items.whereType<CatalogRow>().toList();
      // Only collapse approvals when each can be opened unambiguously in
      // its original chat. Legacy and unmatched approvals keep their cards.
      approvalsInList = approvals.isNotEmpty &&
          approvals.every((a) => visible.where((r) => _matchesApproval(r, a)).take(2).length == 1);
      for (final row in visible) {
        if (!row.session.canView) continue;
        final state = streams.localTaskState(row.session);
        if (approvalsInList && approvals.any((a) => _matchesApproval(row, a))) {
          attention[row] = S.t('待审批', 'Approval');
        } else if (state == LocalTaskState.unconfirmed) {
          attention[row] = S.t('待核对', 'Check result');
        } else if (state == LocalTaskState.interrupted) {
          attention[row] = S.t('队列中断', 'Queue paused');
        } else if (!row.running &&
            DockAlertCenter.instance.unreadOutcome(hostId, row.session.id) == TaskOutcome.failed) {
          attention[row] = TaskOutcome.failed.badge;
        }
      }
      if (attention.isNotEmpty) items.removeWhere(attention.containsKey);
    }
    final live = home
        ? items.whereType<CatalogRow>().where((row) => row.running).toList()
        : <CatalogRow>[];
    if (live.isNotEmpty) items.removeWhere((row) => row is CatalogRow && row.running);
    final expansion = q.isEmpty ? expanded : _searchExpanded;
    final loading = widget.devices.any((d) => d.hasE2ee && _watch.syncing(d.id));
    final failure = _watch.commonFailure(widget.devices.map((d) => d.id)) ??
        (widget.devices.any((d) => _watch.catalogStale(d.id)) ? BridgeFailure.catalog : null);
    final bottom = widget.embedded ? context.dockInset : 20.0;
    final projects = _view == WorkspaceView.projects;
    final memory = projects && q.isEmpty && items.isNotEmpty ? _history : null;
    final key = (_scopeKey, _view, projects ? _grouping : null, _scope, q.isNotEmpty, memory != null);
    return Scaffold(
      backgroundColor: context.palette.canvas,
      appBar: _header(),
      body: Column(
        children: [
          _toolbar(catalog),
          Expanded(
            child: RefreshIndicator(
              onRefresh: _refresh,
              child: Builder(
                builder: (ctx) => _ProjectScroll(
                  key: ValueKey(key),
                  history: memory,
                  filter: _scope,
                  builder: (controller) => CustomScrollView(
                    controller: controller,
                    key: PageStorageKey(key),
                    physics: const AlwaysScrollableScrollPhysics(),
                    keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                    slivers: [
                      if (!approvalsInList)
                        for (final host in widget.devices)
                          SliverToBoxAdapter(
                            child: ApprovalBanner(
                              key: ValueKey(host.id),
                              deviceId: host.id,
                              showHost: _multi,
                            ),
                          ),
                      if (attention.isNotEmpty) ...[
                        SliverToBoxAdapter(
                          child: CatalogLabel(
                            key: const Key('single-host-attention'),
                            label: S.t('待处理', 'Needs attention'),
                            count: attention.length,
                          ),
                        ),
                        SliverList.list(children: [
                          for (final entry in attention.entries)
                            _item(entry.key, expansion, status: entry.value),
                        ]),
                      ],
                      if (live.isNotEmpty)
                        SliverToBoxAdapter(
                          child: RunningDeck(
                            key: ValueKey((_scopeKey, _scope)),
                            rows: live,
                            multiHost: _multi,
                            activity: _activity,
                            failure: (id) => _watch.healthOf(id)?.failure?.label,
                            onOpen: _open,
                            onActions: _actions,
                          ),
                        ),
                      if (home && items.isNotEmpty)
                        SliverToBoxAdapter(
                          child: CatalogLabel(label: S.t('历史会话', 'History'), count: items.length),
                        ),
                      if (items.isEmpty && live.isEmpty && attention.isEmpty && !loading && failure != null)
                        SliverToBoxAdapter(child: _unavailable(failure))
                      else if (items.isEmpty && live.isEmpty && attention.isEmpty)
                        SliverToBoxAdapter(
                          child: loading
                              ? const WorkspaceSkeletonList(itemCount: 4)
                              : Padding(
                                  padding: const EdgeInsets.all(32),
                                  child: Text(
                                    q.isNotEmpty || _scope != null
                                        ? S.t('暂无匹配的会话', 'No matching sessions')
                                        : _view == WorkspaceView.running
                                        ? S.t('暂无运行中的会话', 'No running sessions')
                                        : S.t(
                                            '暂无会话，点击右上角新建',
                                            'No sessions yet. Start one from the top bar.',
                                          ),
                                    textAlign: TextAlign.center,
                                    style: TextStyle(color: context.palette.textSecondary),
                                  ),
                                ),
                        )
                      else
                        SliverList.builder(
                          itemCount: items.length,
                          itemBuilder: (_, i) {
                            final child = _item(items[i], expansion, inlineSource: inlineSources.contains(items[i]));
                            if (_view != WorkspaceView.projects) return child;
                            if (items[i] is CatalogHeading) return child;
                            final inside = items[i] is CatalogRow || items[i] is ProjectSourceLabel;
                            final first =
                                items[i] is ProjectHeader && (items[i] as ProjectHeader).expanded;
                            final last =
                                i + 1 == items.length ||
                                (items[i + 1] is! CatalogRow && items[i + 1] is! ProjectSourceLabel);
                            const edge = Radius.circular(18);
                            return Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 15),
                              child: Material(
                                clipBehavior: Clip.antiAlias,
                                borderRadius: BorderRadius.vertical(
                                  top: first ? edge : Radius.zero,
                                  bottom: inside && last ? edge : Radius.zero,
                                ),
                                color: first || inside
                                    ? ctx.palette.isDark
                                          ? ctx.palette.surface
                                          : ctx.palette.bg
                                    : ctx.palette.canvas,
                                child: child,
                              ),
                            );
                          },
                        ),
                      SliverToBoxAdapter(child: SizedBox(height: bottom)),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Choose one runtime before opening a locked composer. The host and folder
/// stay visible, including when more than one computer has the same project.
class ProjectTargetSheet extends StatelessWidget {
  const ProjectTargetSheet({super.key, required this.project, required this.choices});

  final CatalogProject project;
  final List<WorkspaceScope> choices;

  @override
  Widget build(BuildContext context) => SafeArea(
    child: ListView(
      shrinkWrap: true,
      children: [
        ListTile(
          title: Text(S.t('选择新会话的来源', 'Choose a source for the new session')),
          subtitle: Text('${project.host.name} · ${project.dir}'),
        ),
        for (final source in choices)
          ListTile(
            leading: AgentBrandLogo(providerId: source.provider, size: 22),
            title: Text(scopeLabel(source)),
            onTap: () => Navigator.pop(context, source),
          ),
      ],
    ),
  );
}

/// Create the controller only once the catalog and preferences are ready.
/// A temporary search always starts at zero and never overwrites this offset.
class _ProjectScroll extends StatefulWidget {
  const _ProjectScroll({super.key, required this.history, required this.filter, required this.builder});

  final ProjectHistory? history;
  final WorkspaceScope? filter;
  final Widget Function(ScrollController? controller) builder;

  @override
  State<_ProjectScroll> createState() => _ProjectScrollState();
}

class _ProjectScrollState extends State<_ProjectScroll> {
  late final ScrollController? _controller = widget.history == null
      ? null
      : ScrollController(
          initialScrollOffset: widget.history!.offset(widget.filter),
          keepScrollOffset: false,
        );

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => NotificationListener<ScrollEndNotification>(
    onNotification: (event) {
      if (event.depth == 0 && event.metrics.axis == Axis.vertical) {
        unawaited(widget.history?.rememberOffset(widget.filter, event.metrics.pixels));
      }
      return false;
    },
    child: widget.builder(_controller),
  );
}
