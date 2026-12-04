import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../models/bridge_models.dart';
import '../services/session_stream_manager.dart';
import '../services/workspace_prefs.dart';
import 'session_row_tile.dart';

class SessionSwitcherDrawer extends StatefulWidget {
  const SessionSwitcherDrawer({
    super.key,
    required this.currentSession,
    required this.allSessions,
    required this.onSelect,
    this.onCreateInProject,
  });

  final AgentSession currentSession;
  final List<AgentSession> allSessions;
  final ValueChanged<AgentSession> onSelect;
  final VoidCallback? onCreateInProject;

  @override
  State<SessionSwitcherDrawer> createState() => _SessionSwitcherDrawerState();
}

class _SessionSwitcherDrawerState extends State<SessionSwitcherDrawer> {
  bool _onlyCurrentProject = true;
  late String? _providerFilter = widget.currentSession.providerId;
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
          listenable: Listenable.merge([SessionStreamManager.instance, WorkspacePrefs.instance]),
          builder: (context, _) {
            final streamingIds = SessionStreamManager.instance.streamingSessionIds;
            final prefs = WorkspacePrefs.instance;
            final q = _query.trim().toLowerCase();
            final scoped = widget.allSessions.where((s) {
              if (prefs.isSessionHidden(s.id) && s.id != widget.currentSession.id) {
                return false;
              }
              if (_onlyCurrentProject &&
                  s.projectName != widget.currentSession.projectName) {
                return false;
              }
              return true;
            }).toList();
            final list = scoped.where((s) {
              if (_providerFilter != null && s.providerId != _providerFilter) {
                return false;
              }
              if (q.isEmpty) return true;
              return s.title.toLowerCase().contains(q) ||
                  s.projectName.toLowerCase().contains(q) ||
                  s.providerId.toLowerCase().contains(q) ||
                  providerShortLabel(s.providerId).toLowerCase().contains(q);
            }).toList()
              ..sort((a, b) {
                final ap = prefs.isSessionPinned(a.id) ? 1 : 0;
                final bp = prefs.isSessionPinned(b.id) ? 1 : 0;
                if (ap != bp) return bp - ap;
                return b.updatedAt.compareTo(a.updatedAt);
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
                              ? widget.currentSession.projectName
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
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: Container(
                    height: 32,
                    padding: const EdgeInsets.all(2.5),
                    decoration: BoxDecoration(
                      color: p.surfaceElevated,
                      borderRadius: BorderRadius.circular(9),
                    ),
                    child: Row(
                      children: [
                        _tab(p, true, S.t('当前项目', 'Current Project')),
                        _tab(p, false, S.t('全部 (${widget.allSessions.length})', 'All (${widget.allSessions.length})')),
                      ],
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
                  child: Container(
                    height: 36,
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
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
                  child: SizedBox(
                    height: 30,
                    child: _buildProviderChips(p, scoped),
                  ),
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
                              session: s,
                              selected: s.id == widget.currentSession.id,
                              showProject: !_onlyCurrentProject,
                              showProvider: _providerFilter == null,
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

  Widget _buildProviderChips(AppPalette p, List<AgentSession> scoped) {
    final counts = <String, int>{};
    for (final s in scoped) {
      counts[s.providerId] = (counts[s.providerId] ?? 0) + 1;
    }
    final agents = <(String?, String)>[
      (null, S.t('全部', 'All')),
      ('antigravity', 'Antigravity'),
      ('codex', 'Codex'),
      ('dsh', 'DeepSeek'),
      ('workbuddy', 'WorkBuddy'),
      ('claude', 'Claude'),
    ];
    final knownIds = {for (final a in agents) if (a.$1 != null) a.$1!};
    for (final pid in counts.keys) {
      if (knownIds.add(pid)) {
        agents.add((pid, providerShortLabel(pid)));
      }
    }
    return ListView.separated(
      scrollDirection: Axis.horizontal,
      itemCount: agents.length,
      separatorBuilder: (_, _) => const SizedBox(width: 6),
      itemBuilder: (_, i) {
        final (id, label) = agents[i];
        final active = _providerFilter == id;
        final cnt = id == null ? scoped.length : (counts[id] ?? 0);
        final text = Text(
          cnt > 0 ? '$label $cnt' : label,
          style: const TextStyle(fontSize: 11.5),
        );
        return active
            ? ShadButton(
                size: ShadButtonSize.sm,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                onPressed: () => setState(() => _providerFilter = id),
                child: text,
              )
            : ShadButton.outline(
                size: ShadButtonSize.sm,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                onPressed: () => setState(() => _providerFilter = id),
                child: text,
              );
      },
    );
  }

  Widget _tab(AppPalette p, bool isProj, String label) {
    final active = _onlyCurrentProject == isProj;
    return Expanded(
      child: GestureDetector(
        onTap: () => setState(() => _onlyCurrentProject = isProj),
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
              fontSize: 12,
              fontWeight: active ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
        ),
      ),
    );
  }
}
