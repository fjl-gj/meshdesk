import 'package:material_ui/material_ui.dart';
import '../app_theme.dart';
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
  String _query = '';
  late final Set<String> _expandedProviders = {widget.currentSession.providerId};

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
            final list = widget.allSessions.where((s) {
              if (prefs.isSessionHidden(s.id) && s.id != widget.currentSession.id) {
                return false;
              }
              if (_onlyCurrentProject &&
                  s.projectName != widget.currentSession.projectName) {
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
                              : '全部最近会话',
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
                          tooltip: '在此项目新建对话',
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
                        _tab(p, true, '当前项目'),
                        _tab(p, false, '全部 (${widget.allSessions.length})'),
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
                        hintText: '搜索会话...',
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
                Divider(height: 1, color: p.border.withValues(alpha: 0.6)),
                Expanded(
                  child: list.isEmpty
                      ? Center(
                          child: Text(
                            '无匹配会话',
                            style: TextStyle(color: p.textSecondary, fontSize: 13),
                          ),
                        )
                      : _onlyCurrentProject && q.isEmpty
                          ? _buildGroupedDrawerList(p, list, streamingIds)
                          : ListView.builder(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                              itemCount: list.length,
                              itemBuilder: (_, i) {
                                final s = list[i];
                                return SessionRowTile(
                                  session: s,
                                  selected: s.id == widget.currentSession.id,
                                  showProject: !_onlyCurrentProject,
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

  Widget _buildGroupedDrawerList(
    AppPalette p,
    List<AgentSession> list,
    Set<String> streamingIds,
  ) {
    final byProv = <String, List<AgentSession>>{};
    for (final s in list) {
      byProv.putIfAbsent(s.providerId, () => []).add(s);
    }
    final groups = byProv.entries.toList()
      ..sort((a, b) => b.value.first.updatedAt.compareTo(a.value.first.updatedAt));
    return ListView(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
      children: [
        for (final g in groups) ...[
          _drawerProviderHeader(p, g.key, g.value),
          if (_expandedProviders.contains(g.key))
            Padding(
              padding: const EdgeInsets.only(left: 8, bottom: 6),
              child: Column(
                children: [
                  for (final s in g.value)
                    SessionRowTile(
                      session: s,
                      selected: s.id == widget.currentSession.id,
                      showProject: false,
                      showProvider: false,
                      compact: true,
                      isStreaming: streamingIds.contains(s.id),
                      onTap: () {
                        Navigator.of(context).pop();
                        widget.onSelect(s);
                      },
                    ),
                ],
              ),
            ),
        ],
      ],
    );
  }

  Widget _drawerProviderHeader(
    AppPalette p,
    String providerId,
    List<AgentSession> items,
  ) {
    final open = _expandedProviders.contains(providerId);
    final accent = providerAccentColor(providerId, p);
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () => setState(() {
        if (open) {
          _expandedProviders.remove(providerId);
        } else {
          _expandedProviders.add(providerId);
        }
      }),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 7, 6, 4),
        child: Row(
          children: [
            Icon(
              open
                  ? Icons.keyboard_arrow_down_rounded
                  : Icons.keyboard_arrow_right_rounded,
              size: 16,
              color: p.textSecondary,
            ),
            const SizedBox(width: 3),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(color: accent, shape: BoxShape.circle),
                  ),
                  const SizedBox(width: 5),
                  Text(
                    providerShortLabel(providerId),
                    style: TextStyle(
                      color: accent,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            Text(
              '${items.length}',
              style: TextStyle(
                color: p.textSecondary,
                fontSize: 11,
                fontFamily: AppTheme.monoFamily,
              ),
            ),
          ],
        ),
      ),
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
