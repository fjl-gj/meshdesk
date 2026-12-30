import 'package:material_ui/material_ui.dart';

import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../models/bridge_models.dart';
import '../models/remote_device.dart';
import '../services/workspace_identity.dart';
import '../services/session_stream_manager.dart';
import '../services/workspace_prefs.dart';
import 'provider_filter_dropdown.dart';
import 'session_row_tile.dart';

/// The route starts with a snapshot, then follows the host's authoritative
/// catalog. Only locally created rows and provisional titles can outlive a
/// normal refresh, never a change of project permissions.
class DrawerSessionCatalog {
  DrawerSessionCatalog(List<AgentSession> initial) : rows = List.of(initial);

  List<AgentSession> rows;
  final _created = <String, AgentSession>{};
  final _titles = <String, ({String original, String title})>{};

  void invalidate() {
    _created.clear();
    _titles.clear();
    rows = const [];
  }

  void hideProject(AgentSession session) {
    bool hidden(AgentSession s) =>
        s.id == session.id || (session.workdir.isNotEmpty && s.workdir == session.workdir);
    _created.removeWhere((_, s) => hidden(s));
    for (final row in rows.where(hidden)) {
      _titles.remove(row.id);
    }
    rows = rows.where((s) => !hidden(s)).toList();
  }

  void created(AgentSession session) {
    _created[session.id] = session;
    rows = [session, ...rows.where((s) => s.id != session.id)];
  }

  void renamed(String original, AgentSession updated) {
    _titles[updated.id] = (original: original, title: updated.title);
    if (_created.containsKey(updated.id)) _created[updated.id] = updated;
    rows = rows.map((s) => s.id == updated.id ? updated : s).toList();
  }

  void replace(List<AgentSession> catalog) {
    final ids = {for (final row in catalog) row.id};
    _created.removeWhere((id, _) => ids.contains(id));
    _titles.removeWhere((id, _) => !ids.contains(id) && !_created.containsKey(id));
    rows = [
      ..._created.values,
      for (final row in catalog)
        if (row.canView) _withTitle(row),
    ];
  }

  AgentSession _withTitle(AgentSession row) {
    final pending = _titles[row.id];
    if (pending == null) return row;
    if (pending.original != row.title) {
      _titles.remove(row.id);
      return row;
    }
    // Take permissions, origin and workdir exclusively from the latest row.
    return AgentSession.fromJson({...row.toSummaryJson(), 'title': pending.title});
  }
}

class SessionSwitcherDrawer extends StatefulWidget {
  const SessionSwitcherDrawer({
    super.key,
    required this.currentSession,
    this.currentUnavailable = false,
    this.deviceId,
    this.device,
    required this.allSessions,
    required this.onSelect,
    this.onCreateInProject,
  });

  final bool currentUnavailable;
  final String? deviceId;
  final RemoteDevice? device;
  final AgentSession currentSession;
  final List<AgentSession> allSessions;
  final ValueChanged<AgentSession> onSelect;
  final VoidCallback? onCreateInProject;

  @override
  State<SessionSwitcherDrawer> createState() => _SessionSwitcherDrawerState();
}

class _SessionSwitcherDrawerState extends State<SessionSwitcherDrawer> {
  late bool _onlyCurrentProject = !widget.currentUnavailable;
  String? _providerFilter;
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final width = (MediaQuery.of(context).size.width * 0.82).clamp(260.0, 340.0);
    return Drawer(
      width: width,
      backgroundColor: p.bg,
      child: SafeArea(
        child: ListenableBuilder(
          listenable: Listenable.merge([
            SessionStreamManager.forDevice(widget.deviceId),
            WorkspacePrefs.instance,
          ]),
          builder: (context, _) {
            final streamingIds = SessionStreamManager.forDevice(widget.deviceId)
                .streamingSessionIds;
            final prefs = WorkspacePrefs.instance.forDevice(widget.deviceId);
            final q = _query.trim().toLowerCase();
            final current = widget.currentSession;
            final available = <AgentSession>[
              if (!widget.currentUnavailable && current.canView) current,
              for (final s in widget.allSessions)
                if (s.id != current.id &&
                    s.canView &&
                    !prefs.isSessionHidden(s.id) &&
                    !(widget.currentUnavailable &&
                        current.workdir.isNotEmpty &&
                        s.workdir == current.workdir))
                  s,
            ];
            final scoped = available.where((s) {
              if (!_onlyCurrentProject || s.id == current.id) return true;
              return isProjectDirectory(current.workdir) &&
                  s.workdir == current.workdir &&
                  s.providerId == current.providerId &&
                  s.origin == current.origin &&
                  (s.origin.isNotEmpty || s.originForm == current.originForm);
            }).toList();
            final pinned = {
              for (final row in scoped)
                if (prefs.sessionPin(row, widget.device) != null) row.id,
            };
            final list =
                scoped.where((s) {
                  if (!_onlyCurrentProject &&
                      _providerFilter != null &&
                      s.providerId != _providerFilter) {
                    return false;
                  }
                  if (q.isEmpty) return true;
                  return s.title.toLowerCase().contains(q) ||
                      s.projectName.toLowerCase().contains(q) ||
                      s.workdir.toLowerCase().contains(q) ||
                      s.origin.contains(q) ||
                      s.providerId.toLowerCase().contains(q) ||
                      providerShortLabel(s.providerId).toLowerCase().contains(q);
                }).toList()..sort((a, b) {
                  final ap = pinned.contains(a.id) ? 1 : 0;
                  final bp = pinned.contains(b.id) ? 1 : 0;
                  if (ap != bp) return bp - ap;
                  if (_onlyCurrentProject && a.threadOrder != b.threadOrder) {
                    return (a.threadOrder ?? 0x7fffffff).compareTo(b.threadOrder ?? 0x7fffffff);
                  }
                  final date = b.updatedAt.compareTo(a.updatedAt);
                  return date != 0 ? date : a.id.compareTo(b.id);
                });

            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 10, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          _onlyCurrentProject
                              ? [
                                  current.displayProjectName,
                                  if (current.displayOriginLabel.isNotEmpty)
                                    current.displayOriginLabel,
                                ].join(' · ')
                              : S.t('全部最近会话', 'All Recent Sessions'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: p.textPrimary,
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      if (widget.onCreateInProject != null)
                        IconButton(
                          tooltip: S.t('在此项目新建对话', 'New Session in Project'),
                          icon: Icon(Icons.edit_square, size: 19, color: p.brandStart),
                          onPressed: () {
                            Navigator.of(context).pop();
                            widget.onCreateInProject!();
                          },
                        ),
                    ],
                  ),
                ),
                if (!widget.currentUnavailable)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 48),
                      padding: const EdgeInsets.all(2.5),
                      decoration: BoxDecoration(
                        color: p.surfaceElevated,
                        borderRadius: BorderRadius.circular(9),
                      ),
                      child: Row(
                        children: [
                          _tab(p, true, S.t('当前项目', 'Current Project')),
                          _tab(
                            p,
                            false,
                            S.t('全部 (${available.length})', 'All (${available.length})'),
                          ),
                        ],
                      ),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 48),
                    decoration: BoxDecoration(
                      color: p.surfaceElevated,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: TextField(
                      onChanged: (v) => setState(() => _query = v),
                      style: TextStyle(color: p.textPrimary, fontSize: 13),
                      decoration: InputDecoration(
                        hintText: S.t('搜索会话...', 'Search sessions...'),
                        hintStyle: TextStyle(color: p.textSecondary, fontSize: 12.5),
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        isDense: true,
                        prefixIcon: Icon(Icons.search_rounded, size: 17, color: p.textSecondary),
                        contentPadding: const EdgeInsets.symmetric(vertical: 8),
                      ),
                    ),
                  ),
                ),
                if (!_onlyCurrentProject)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
                    child: _buildProviderDropdown(scoped),
                  ),
                Divider(height: 1, color: p.border.withValues(alpha: 0.6)),
                Expanded(
                  child: list.isEmpty
                      ? Center(
                          child: Text(
                            S.t('无匹配会话', 'No matching sessions'),
                            style: TextStyle(color: p.textSecondary, fontSize: 13),
                          ),
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                          itemCount: list.length,
                          itemBuilder: (_, i) {
                            final s = list[i];
                            return SessionRowTile(
                              deviceId: widget.deviceId,
                              session: s,
                              selected: s.id == widget.currentSession.id,
                              isPinned: pinned.contains(s.id),
                              showProject: !_onlyCurrentProject,
                              showProvider: !_onlyCurrentProject && _providerFilter == null,
                              compact: true,
                              isStreaming: streamingIds.contains(s.id),
                              onTap: () {
                                Navigator.of(context).pop();
                                widget.onSelect(s);
                              },
                            );
                          },
                        ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildProviderDropdown(List<AgentSession> scoped) {
    final counts = <String, int>{};
    for (final s in scoped) {
      counts[s.providerId] = (counts[s.providerId] ?? 0) + 1;
    }
    final agents = <(String?, String)>[
      (null, S.t('全部应用', 'All Apps')),
      ('antigravity', 'Antigravity'),
      ('codex', 'Codex'),
      ('dsh', 'DeepSeek'),
      ('workbuddy', 'WorkBuddy'),
      ('claude', 'Claude'),
    ];
    final knownIds = {
      for (final a in agents)
        if (a.$1 != null) a.$1!,
    };
    for (final pid in counts.keys) {
      if (knownIds.add(pid)) {
        agents.add((pid, providerShortLabel(pid)));
      }
    }
    return ProviderFilterDropdown(
      selectedId: _providerFilter,
      height: 38,
      options: [
        for (final (id, label) in agents)
          ProviderFilterOption(
            id: id,
            label: label,
            count: id == null ? scoped.length : (counts[id] ?? 0),
          ),
      ],
      onChanged: (id) => setState(() => _providerFilter = id),
    );
  }

  Widget _tab(AppPalette p, bool isProj, String label) {
    final active = _onlyCurrentProject == isProj;
    return Expanded(
      child: GestureDetector(
        onTap: () => setState(() => _onlyCurrentProject = isProj),
        child: Container(
          alignment: Alignment.center,
          constraints: const BoxConstraints(minHeight: 44),
          decoration: BoxDecoration(
            color: active ? p.surface : Colors.transparent,
            borderRadius: BorderRadius.circular(7),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: active ? p.textPrimary : p.textSecondary,
              fontSize: 12,
              fontWeight: active ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
        ),
      ),
    );
  }
}
