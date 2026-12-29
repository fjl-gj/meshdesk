import 'dart:async';

import 'package:material_ui/material_ui.dart';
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
import '../services/workspace_catalog.dart';
import '../services/workspace_prefs.dart';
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
  final _expanded = <Object, bool>{};
  final _searchExpanded = <Object, bool>{};
  final _legacy = <String, List<AgentSession>>{};
  final _stamps = <String, Object?>{};
  final _creating = <String>{};
  bool _searching = false;
  late WorkspaceView _view = _multi || !AppPreferences.instance.defaultProjectsView
      ? WorkspaceView.recent
      : WorkspaceView.projects;
  WorkspaceScope? _scope;
  ProjectSort _sort = ProjectSort.desktop;
  WorkspaceCatalog? _catalog;
  bool get _multi => widget.devices.length > 1;
  String get _scopeKey => _multi ? 'all' : widget.devices.first.id;
  bool _current(RemoteDevice host) =>
      mounted &&
      (!host.hasE2ee || _watch.matchesBinding(host)) &&
      widget.devices.any(
        (d) =>
            d.id == host.id && d.clientDeviceId == host.clientDeviceId && d.sharedKey == host.sharedKey,
      );
  bool _ready(RemoteDevice d) =>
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
    unawaited(_restoreSort());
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

  Future<void> _restoreSort() async {
    final prefs = await SharedPreferences.getInstance();
    final name = prefs.getString('workspace_sort');
    final value = ProjectSort.values.where((s) => s.name == name).firstOrNull;
    if (mounted && value != null && value != _sort) {
      _sort = value;
      _invalidate();
    }
  }

  @override
  void dispose() {
    _watch.removeListener(_onWatch);
    WorkspacePrefs.instance.removeListener(_invalidate);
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
            pinned: prefs.isSessionPinned(s.id),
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

  Future<void> _refresh() => _watch.pollNow(overrideDevice: _multi ? null : widget.devices.single);

  void _message(String text) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _open(HostedSession item, {String initialEffort = ''}) async {
    final host = item.host;
    final session = item.session;
    if (!_current(host)) return;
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
        if (s.canCreateHere) choices[s.workdir] = s.displayProjectName;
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

  Future<void> _create([CatalogProject? project]) async {
    final origin = project?.scope ?? _scope;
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
                      for (final host in widget.devices)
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
    if (!mounted || target == null || !_current(target) || !_ready(target) || !_creating.add(target.id)) {
      return;
    }
    try {
      final providers = _watch.healthOf(target.id)?.providers ?? const <AgentProviderInfo>[];
      if (providers.isEmpty) {
        _message(S.t('当前没有可用智能体，请刷新主机。', 'No agents available. Refresh the host.'));
        return;
      }
      final choices = _choices(target);
      final input = await showModalBottomSheet<CreateSessionInput>(
        context: context,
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
      if (!_ready(target) ||
          (project != null && input.workdir != project.dir) ||
          (choices.any((c) => c.workdir == input.workdir) &&
              !_choices(target).any((c) => c.workdir == input.workdir))) {
        _message(S.t('主机或项目权限已变化，请刷新后重试。', 'Host or access changed. Refresh to retry.'));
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
        _creating.remove(target.id);
        await _open(HostedSession(target, session), initialEffort: input.reasoningEffort);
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
    final action = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            ListTile(title: Text(item.host.name), subtitle: Text(item.session.workdir)),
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
              title: Text(
                prefs.isSessionPinned(id) ? S.t('取消置顶', 'Unpin') : S.t('置顶会话', 'Pin session'),
              ),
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
    if (!_current(item.host)) return;
    if (action == 'pin') await prefs.togglePinSession(id);
    if (action == 'hide') await prefs.hideSession(id);
    if (action == 'watch') {
      await prefs.toggleWatchSession(id);
      if (_current(item.host)) {
        await DirectBridgeClient(item.host)
            .putWorkspaceSync({'watchedSessions': prefs.watchedSessions.toList()});
      }
    }
  }

  Future<void> _pin(CatalogProject project) async {
    final prefs = project.rows.first.item.prefs;
    final pin = await showModalBottomSheet<bool>(
      context: context,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            ListTile(title: Text(project.name), subtitle: Text(project.dir)),
            ListTile(
              leading: const Icon(Icons.push_pin_outlined),
              title: Text(project.pinned ? S.t('取消置顶', 'Unpin project') : S.t('置顶项目', 'Pin project')),
              onTap: () => Navigator.pop(ctx, true),
            ),
          ],
        ),
      ),
    );
    if (pin != true || !_current(project.host)) return;
    final id = project.pinned
        ? [
            project.pinId,
            project.dir,
            if (!project.showPath) project.name,
          ].firstWhere(prefs.isProjectPinned, orElse: () => project.pinId)
        : project.pinId;
    await prefs.togglePinProject(id);
  }

  String _status(RemoteDevice host) {
    final health = _watch.healthOf(host.id);
    if (health?.failure != null) return health!.failure!.label;
    if (_watch.catalogStale(host.id)) return BridgeFailure.catalog.label;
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

  Future<void> _chooseScope(WorkspaceCatalog catalog) async {
    final choices = <WorkspaceScope?, int>{null: catalog.recent.length};
    for (final s in catalog.sections) {
      choices[s.scope] = s.projects.fold<int>(0, (sum, p) => sum + p.rows.length);
    }
    if (_scope != null) choices.putIfAbsent(_scope, () => 0);
    final result = await showModalBottomSheet<({WorkspaceScope? scope, ProjectSort sort})>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * .8),
          child: ListView(
            shrinkWrap: true,
            children: [
              ListTile(title: Text(S.t('智能体与来源', 'Agent and source'))),
              for (final entry in choices.entries)
                ListTile(
                  selected: _scope == entry.key,
                  title: Text(entry.key == null ? S.t('全部来源', 'All sources') : scopeLabel(entry.key!)),
                  trailing: Text('${entry.value}'),
                  onTap: () => Navigator.pop(ctx, (scope: entry.key, sort: _sort)),
                ),
              const Divider(),
              ListTile(title: Text(S.t('项目排序', 'Project order'))),
              for (final order in ProjectSort.values)
                ListTile(
                  title: Text(_sortLabel(order)),
                  trailing: order == _sort ? const Icon(Icons.check) : null,
                  onTap: () => Navigator.pop(ctx, (scope: _scope, sort: order)),
                ),
            ],
          ),
        ),
      ),
    );
    if (result == null || !mounted) return;
    setState(() {
      _scope = result.scope;
      if (_sort != result.sort) {
        _sort = result.sort;
        _catalog = null;
      }
    });
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('workspace_sort', result.sort.name);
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
                    fontSize: selected ? 22 : 16,
                    letterSpacing: -.4,
                    color: selected ? p.textPrimary : p.textSecondary,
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
    final label = _scope == null ? S.t('筛选', 'Filter') : scopeLabel(_scope!);
    final large = MediaQuery.textScalerOf(context).scale(14) > 18;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 0, 14, 6),
      child: Row(
        children: [
          Expanded(
            child: SingleChildScrollView(scrollDirection: Axis.horizontal, child: tabs),
          ),
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * .34),
            child: TextButton(
              key: const ValueKey('workspace_scope'),
              onPressed: () => _chooseScope(catalog),
              style: TextButton.styleFrom(
                foregroundColor: p.textSecondary,
                minimumSize: const Size(48, 48),
                padding: const EdgeInsets.symmetric(horizontal: 4),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(label, maxLines: large ? 2 : 1, overflow: TextOverflow.ellipsis),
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
      titleSpacing: widget.embedded ? 16 : 0,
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
                  PopupMenuItem(value: 'refresh', child: Text(S.t('刷新', 'Refresh'))),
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

  Widget _item(Object row, Map<Object, bool> expansion) {
    if (row is CatalogSection) {
      final scope = row.scope;
      final open = expansion[scope] ?? true;
      return ProviderHeading(
        key: ValueKey(scope),
        provider: scope.provider,
        origin: originName(scope.origin),
        count: row.projects.fold<int>(0, (n, project) => n + project.rows.length),
        expanded: open,
        onToggle: () => setState(() => expansion[scope] = !open),
      );
    }
    if (row is ProjectHeader) {
      final project = row.project;
      final detail = [
        if (_multi) project.host.name,
        if (project.showPath && project.dir.isNotEmpty) project.dir,
      ];
      return ProjectHeading(
        key: ValueKey(project.id),
        name: project.name,
        source: originName(project.scope.origin),
        detail: detail.isEmpty ? null : detail.join(' · '),
        count: row.matches,
        expanded: row.expanded,
        pinned: project.pinned,
        running: project.rows.any((r) => r.running),
        onToggle: () => setState(() => expansion[project.id] = !row.expanded),
        onLongPress: project.ungrouped ? null : () => _pin(project),
        onCreate: row.expanded && project.canCreate && _ready(project.host)
            ? () => _create(project)
            : null,
      );
    }
    final r = row as CatalogRow;
    if (_view == WorkspaceView.running && _search.text.trim().isEmpty) {
      return RunningDeck(
        key: ValueKey(r.id),
        rows: [r],
        multiHost: _multi,
        mint: r.scope.origin == 'desktop',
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
      isPinned: r.pinned,
      isWatched: r.watched,
      showProvider: !projectView && _scope == null && _catalog!.multipleProviders,
      showOrigin: !projectView && _scope == null,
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
      child: _buildPage(context),
    );
  }

  Widget _buildPage(BuildContext context) {
    final catalog = _catalog ??= _buildCatalog();
    final q = _search.text.trim();
    final items = catalog.visible(
      view: _view,
      scope: _scope,
      query: q,
      expanded: _expanded,
      searchExpansion: _searchExpanded,
      initiallyExpandFirst: catalog.sections.length == 1,
    );
    final home = _view == WorkspaceView.recent && q.isEmpty;
    final live = home
        ? items.whereType<CatalogRow>().where((row) => row.running).toList()
        : <CatalogRow>[];
    if (live.isNotEmpty) items.removeWhere((row) => row is CatalogRow && row.running);
    final folders = _view == WorkspaceView.projects && q.isEmpty && catalog.sections.length > 1;
    final expansion = q.isEmpty ? _expanded : _searchExpanded;
    final loading = widget.devices.any((d) => d.hasE2ee && _watch.syncing(d.id));
    final bottom = widget.embedded ? context.dockInset : 20.0;
    final key = (_scopeKey, _view, _scope, q.isNotEmpty);
    return Scaffold(
      backgroundColor: context.palette.canvas,
      appBar: _header(),
      body: Column(
        children: [
          _toolbar(catalog),
          Expanded(
            child: RefreshIndicator(
              onRefresh: _refresh,
              child: ListenableBuilder(
                listenable: DockAlertCenter.instance,
                builder: (ctx, _) => CustomScrollView(
                  key: PageStorageKey(key),
                  physics: const AlwaysScrollableScrollPhysics(),
                  keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                  slivers: [
                    for (final host in widget.devices)
                      SliverToBoxAdapter(
                        child: ApprovalBanner(
                          key: ValueKey(host.id),
                          deviceId: host.id,
                          showHost: _multi,
                        ),
                      ),
                    if (folders)
                      SliverToBoxAdapter(
                        child: SourceStrip(
                          sections: catalog.sections,
                          selected: _scope,
                          onSelect: (s) => setState(() => _scope = s),
                        ),
                      ),
                    if (live.isNotEmpty)
                      SliverToBoxAdapter(
                        child: RunningDeck(
                          key: ValueKey((_scopeKey, _scope)),
                          rows: live,
                          multiHost: _multi,
                          failure: (id) => _watch.healthOf(id)?.failure?.label,
                          onOpen: _open,
                          onActions: _actions,
                        ),
                      ),
                    if (home && items.isNotEmpty)
                      SliverToBoxAdapter(
                        child: CatalogLabel(label: S.t('历史会话', 'History'), count: items.length),
                      ),
                    if (items.isEmpty && live.isEmpty)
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
                          final child = _item(items[i], expansion);
                          if (_view != WorkspaceView.projects) return child;
                          if (items[i] is CatalogSection) return child;
                          final inside = items[i] is CatalogRow;
                          final first =
                              items[i] is ProjectHeader && (items[i] as ProjectHeader).expanded;
                          final last = i + 1 == items.length || items[i + 1] is! CatalogRow;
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
        ],
      ),
    );
  }
}
