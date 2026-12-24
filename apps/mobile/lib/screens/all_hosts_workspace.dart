import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../models/bridge_models.dart';
import '../models/remote_device.dart';
import '../services/direct_bridge_client.dart';
import '../services/dock_alert_center.dart';
import '../services/session_stream_manager.dart';
import '../services/session_watch_service.dart';
import '../services/workspace_prefs.dart';
import '../widgets/approval_banner.dart';
import '../widgets/motion_widgets.dart';
import '../widgets/provider_filter_dropdown.dart';
import '../widgets/session_row_tile.dart';
import 'chat_screen.dart';

class HostedSession {
  const HostedSession(this.host, this.session);
  final RemoteDevice host;
  final AgentSession session;

  // Only match clones across machines when the bridge identified the same origin.
  Object get project => session.projectKey.isNotEmpty
      ? session.projectKey
      : (host.id, session.workdir.isEmpty ? session.projectName : session.workdir);
  HostWorkspacePrefs get prefs => WorkspacePrefs.instance.forDevice(host.id);
  bool matches(String query) =>
      query.isEmpty ||
      [
        host.name,
        session.projectName,
        session.workdir,
        session.title,
        session.model,
        session.providerId,
        providerShortLabel(session.providerId),
      ].any((v) => v.toLowerCase().contains(query));
}

class AllHostsWorkspace extends StatefulWidget {
  const AllHostsWorkspace({super.key, required this.devices});
  final List<RemoteDevice> devices;
  @override
  State<AllHostsWorkspace> createState() => _AllHostsWorkspaceState();
}

class _AllHostsWorkspaceState extends State<AllHostsWorkspace> {
  final _watch = SessionWatchService.instance;
  final _search = TextEditingController();
  String? _provider;
  bool _projects = false;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _open(HostedSession item) async {
    if (!item.session.canView) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(AgentSession.accessHint)));
      return;
    }
    final id = item.host.id;
    final health = _watch.healthOf(id);
    final providers = health?.providers ?? const <AgentProviderInfo>[];
    await Navigator.of(context).push(
      buildSlidePageRoute(
        ChatScreen(
          client: DirectBridgeClient(item.host),
          session: item.session,
          availableModels: providers
              .where((p) => p.id == item.session.providerId)
              .expand((p) => p.models)
              .toList(),
          allSessions: _watch.sessionsOf(id) ?? const [],
          providers: providers,
          defaultWorkdir: health?.defaultWorkdir ?? item.session.workdir,
        ),
      ),
    );
    if (mounted) await _watch.pollNow(overrideDevice: item.host);
  }

  Future<void> _actions(HostedSession item) async {
    final id = item.session.id;
    final prefs = item.prefs;
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(title: Text(item.host.name), subtitle: Text(item.session.workdir)),
            ListTile(
              leading: const Icon(Icons.star_outline),
              title: Text(
                prefs.isSessionWatched(id)
                    ? S.t('取消重点提醒', 'Stop watching')
                    : S.t('重点提醒', 'Watch session'),
              ),
              onTap: () => Navigator.pop(ctx, 'watch'),
            ),
            ListTile(
              leading: const Icon(Icons.push_pin_outlined),
              title: Text(
                prefs.isSessionPinned(id) ? S.t('取消置顶', 'Unpin') : S.t('置顶会话', 'Pin session'),
              ),
              onTap: () => Navigator.pop(ctx, 'pin'),
            ),
          ],
        ),
      ),
    );
    if (!mounted ||
        !widget.devices.any((d) => d.id == item.host.id && d.sharedKey == item.host.sharedKey)) {
      return;
    }
    if (action == 'pin') await prefs.togglePinSession(id);
    if (action == 'watch') {
      await prefs.toggleWatchSession(id);
      await DirectBridgeClient(item.host)
          .putWorkspaceSync({'watchedSessions': prefs.watchedSessions.toList()});
    }
  }

  Widget _row(HostedSession item) {
    final d = item.host;
    final s = item.session;
    final health = _watch.healthOf(d.id);
    final offline = health?.reachable == false;
    return SessionRowTile(
      key: ValueKey((d.id, s.id)),
      session: s,
      deviceId: d.id,
      hostLabel: offline ? '${d.name} · ${health?.failure?.label ?? S.t("离线", "Offline")}' : d.name,
      isStreaming: !offline && (SessionStreamManager.forDevice(d.id).isStreaming(s.id) ||
          _watch.isRemoteRunning(s.id, deviceId: d.id)),
      isPinned: item.prefs.isSessionPinned(s.id),
      isWatched: item.prefs.isSessionWatched(s.id),
      onTap: () => _open(item),
      onLongPress: () => _actions(item),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final devices = widget.devices;
    return ListenableBuilder(
      listenable: Listenable.merge([_watch, WorkspacePrefs.instance, DockAlertCenter.instance]),
      builder: (context, _) {
        final query = _search.text.trim().toLowerCase();
        final online = devices.where((d) => _watch.healthOf(d.id)?.reachable == true).length;
        final loading = devices.where((d) => _watch.syncing(d.id)).length;
        final unavailable = _watch.commonFailure(devices.map((d) => d.id));
        final progress = loading > 0
            ? S.t('正在同步 · ${devices.length - loading}/${devices.length} 台', 'Syncing · ${devices.length - loading}/${devices.length} PCs')
            : unavailable?.label;
        final counts = <String, int>{};
        final running = <HostedSession>[];
        final recent = <HostedSession>[];
        final projects = <Object, List<HostedSession>>{};
        for (final host in devices) {
          final streams = SessionStreamManager.forDevice(host.id);
          final prefs = WorkspacePrefs.instance.forDevice(host.id);
          for (final s in _watch.sessionsOf(host.id) ?? const <AgentSession>[]) {
            if (prefs.isSessionHidden(s.id)) continue;
            counts.update(s.providerId, (v) => v + 1, ifAbsent: () => 1);
            if (_provider != null && _provider != s.providerId) continue;
            final item = HostedSession(host, s);
            if (!item.matches(query)) continue;
            if (_watch.healthOf(host.id)?.reachable != false &&
                (_watch.isRemoteRunning(s.id, deviceId: host.id) || streams.isStreaming(s.id))) {
              running.add(item);
            } else {
              recent.add(item);
            }
          }
        }
        int sort(HostedSession a, HostedSession b) {
          final ap = a.prefs.isSessionPinned(a.session.id);
          final bp = b.prefs.isSessionPinned(b.session.id);
          if (ap != bp) return ap ? -1 : 1;
          return b.session.updatedAt.compareTo(a.session.updatedAt);
        }

        running.sort(sort);
        recent.sort(sort);
        if (_projects) {
          for (final item in [...running, ...recent]) {
            projects.putIfAbsent(item.project, () => []).add(item);
          }
        }
        final entries = projects.entries.toList();
        Widget heading(String title) => Padding(
          padding: const EdgeInsets.fromLTRB(10, 14, 10, 6),
          child: Text(
            title,
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: p.textPrimary),
          ),
        );
        return RefreshIndicator(
          onRefresh: () => _watch.pollNow(),
          child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                sliver: SliverList.list(
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            progress ?? S.t(
                              '$online/${devices.length} 台在线 · ${running.length} 运行中',
                              '$online/${devices.length} online · ${running.length} running',
                            ),
                            style: TextStyle(color: p.textSecondary, fontSize: 13),
                          ),
                        ),
                        TextButton.icon(
                          onPressed: () => setState(() => _projects = !_projects),
                          icon: Icon(_projects ? Icons.history : Icons.folder_outlined, size: 17),
                          label: Text(_projects ? S.t('最近', 'Recent') : S.t('按项目', 'Projects')),
                        ),
                      ],
                    ),
                    ShadInput(
                      controller: _search,
                      placeholder: Text(S.t('搜索主机、项目或会话', 'Search hosts, projects or chats')),
                      onChanged: (_) => setState(() {}),
                    ),
                    const SizedBox(height: 8),
                    ProviderFilterDropdown(
                      selectedId: _provider,
                      options: [
                        ProviderFilterOption(
                          id: null,
                          label: S.t('全部应用', 'All apps'),
                          count: counts.values.fold(0, (a, b) => a + b),
                        ),
                        for (final e in counts.entries)
                          ProviderFilterOption(
                            id: e.key,
                            label: providerShortLabel(e.key),
                            count: e.value,
                          ),
                      ],
                      onChanged: (v) => setState(() => _provider = v),
                    ),
                    for (final d in devices)
                      ApprovalBanner(key: ValueKey(d.id), deviceId: d.id, showHost: true),
                    if (running.isEmpty && recent.isEmpty && progress == null)
                      heading(S.t('暂无匹配的会话', 'No matching sessions')),
                    if (!_projects && running.isNotEmpty) heading(S.t('运行中', 'Running')),
                  ],
                ),
              ),
              if (_projects)
                SliverList.builder(
                  itemCount: entries.length,
                  itemBuilder: (ctx, i) {
                    final group = entries[i];
                    final first = group.value.first;
                    final hosts = group.value.map((item) => item.host.name).toSet();
                    return ExpansionTile(
                      key: PageStorageKey((group.key, query.isNotEmpty)),
                      initiallyExpanded: query.isNotEmpty || i == 0,
                      leading: Icon(Icons.folder_outlined, color: p.textSecondary),
                      title: Text('${first.session.displayProjectName} (${group.value.length})'),
                      subtitle: Text(
                        hosts.length == 1
                            ? '${hosts.first} · ${first.session.workdir}'
                            : hosts.join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      children: group.value.map(_row).toList(),
                    );
                  },
                )
              else ...[
                SliverList.builder(
                  itemCount: running.length,
                  itemBuilder: (_, i) => _row(running[i]),
                ),
                if (recent.isNotEmpty)
                  SliverToBoxAdapter(child: heading(S.t('最近会话', 'Recent chats'))),
                SliverList.builder(
                  itemCount: recent.length,
                  itemBuilder: (_, i) => _row(recent[i]),
                ),
              ],
              const SliverToBoxAdapter(child: SizedBox(height: 110)),
            ],
          ),
        );
      },
    );
  }
}
