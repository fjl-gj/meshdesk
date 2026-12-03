import 'package:material_ui/material_ui.dart';
import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../models/bridge_models.dart';
import 'session_row_tile.dart';

class ProjectSessionGroup extends StatefulWidget {
  const ProjectSessionGroup({
    super.key,
    required this.projectName,
    required this.sessions,
    required this.onOpenSession,
    this.onCreateInProject,
    this.onLongPressProject,
    this.onLongPressSession,
    this.isPinned = false,
    this.pinnedSessionIds = const {},
    this.streamingIds = const {},
    this.initiallyExpanded = false,
  });

  final String projectName;
  final List<AgentSession> sessions;
  final ValueChanged<AgentSession> onOpenSession;
  final VoidCallback? onCreateInProject;
  final VoidCallback? onLongPressProject;
  final ValueChanged<AgentSession>? onLongPressSession;
  final bool isPinned;
  final Set<String> pinnedSessionIds;
  final Set<String> streamingIds;
  final bool initiallyExpanded;

  @override
  State<ProjectSessionGroup> createState() => _ProjectSessionGroupState();
}

class _ProjectSessionGroupState extends State<ProjectSessionGroup> {
  late bool _expanded = widget.initiallyExpanded;
  final Set<String> _expandedProviders = {};
  bool _providersInited = false;

  List<MapEntry<String, List<AgentSession>>> _groupedByProvider() {
    final byProvider = <String, List<AgentSession>>{};
    for (final s in widget.sessions) {
      byProvider.putIfAbsent(s.providerId, () => []).add(s);
    }
    final groups = byProvider.entries.toList()
      ..sort((a, b) {
        final aRun = a.value.any((s) => s.running || widget.streamingIds.contains(s.id)) ? 1 : 0;
        final bRun = b.value.any((s) => s.running || widget.streamingIds.contains(s.id)) ? 1 : 0;
        if (aRun != bRun) return bRun - aRun;
        return b.value.first.updatedAt.compareTo(a.value.first.updatedAt);
      });
    return groups;
  }

  void _ensureProviderInit(List<MapEntry<String, List<AgentSession>>> groups) {
    if (_providersInited) return;
    _providersInited = true;
    if (groups.length == 1) {
      _expandedProviders.add(groups.first.key);
    } else {
      for (final g in groups) {
        if (g.value.any((s) => s.running || widget.streamingIds.contains(s.id))) {
          _expandedProviders.add(g.key);
        }
      }
    }
  }

  @override
  void didUpdateWidget(covariant ProjectSessionGroup oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initiallyExpanded && !oldWidget.initiallyExpanded) {
      _expanded = true;
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final groups = _groupedByProvider();
    _ensureProviderInit(groups);
    final providerSummary = groups.map((g) => providerShortLabel(g.key)).join(' · ');
    final latest = widget.sessions.isNotEmpty ? widget.sessions.first.updatedAt : null;
    final hasRunning = widget.sessions.any(
      (s) => s.running || widget.streamingIds.contains(s.id),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () => setState(() => _expanded = !_expanded),
          onLongPress: widget.onLongPressProject,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 11, 6, 9),
            child: Row(
              children: [
                Icon(
                  _expanded
                      ? Icons.keyboard_arrow_down_rounded
                      : Icons.keyboard_arrow_right_rounded,
                  size: 18,
                  color: p.textSecondary,
                ),
                const SizedBox(width: 4),
                Icon(
                  widget.isPinned
                      ? Icons.push_pin_rounded
                      : (_expanded ? Icons.folder_open_rounded : Icons.folder_outlined),
                  size: widget.isPinned ? 16 : 18,
                  color: (hasRunning || widget.isPinned) ? p.brandStart : p.textSecondary,
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              widget.projectName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: p.textPrimary,
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                                height: 1.2,
                              ),
                            ),
                          ),
                          if (hasRunning) ...[
                            const SizedBox(width: 7),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                              decoration: BoxDecoration(
                                color: p.onlineGreen.withValues(alpha: 0.13),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    width: 5.5,
                                    height: 5.5,
                                    margin: const EdgeInsets.only(right: 4),
                                    decoration: BoxDecoration(
                                      color: p.onlineGreen,
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                  Text(
                                    S.t('运行中', 'Running'),
                                    style: TextStyle(
                                      color: p.onlineGreen,
                                      fontSize: 10,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        S.t(
                          '${providerSummary.isNotEmpty ? '$providerSummary · ' : ''}${widget.sessions.length} 条会话${latest != null ? ' · ${formatRelativeTime(latest)}' : ''}',
                          '${providerSummary.isNotEmpty ? '$providerSummary · ' : ''}${widget.sessions.length} sessions${latest != null ? ' · ${formatRelativeTime(latest)}' : ''}',
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: p.textSecondary, fontSize: 11),
                      ),
                    ],
                  ),
                ),
                if (widget.onCreateInProject != null)
                  IconButton(
                    tooltip: S.t('在此项目新建会话', 'New session in project'),
                    visualDensity: VisualDensity.compact,
                    icon: Icon(Icons.add_rounded, size: 19, color: p.textSecondary),
                    onPressed: widget.onCreateInProject,
                  ),
              ],
            ),
          ),
        ),
        if (_expanded)
          Container(
            margin: const EdgeInsets.fromLTRB(22, 0, 8, 8),
            padding: const EdgeInsets.only(left: 10),
            decoration: BoxDecoration(
              border: Border(
                left: BorderSide(
                  color: p.border.withValues(alpha: 0.9),
                  width: 1.5,
                ),
              ),
            ),
            child: _buildSubHierarchy(p, groups),
          ),
        Divider(height: 1, indent: 12, endIndent: 12, color: p.border.withValues(alpha: 0.45)),
      ],
    );
  }

  Widget _buildSubHierarchy(
    AppPalette p,
    List<MapEntry<String, List<AgentSession>>> groups,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final g in groups) ...[
          _buildProviderSubHeader(p, g.key, g.value),
          if (_expandedProviders.contains(g.key))
            Padding(
              padding: const EdgeInsets.only(left: 10, bottom: 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [for (final s in g.value) _buildTile(s)],
              ),
            ),
        ],
      ],
    );
  }

  Widget _buildProviderSubHeader(
    AppPalette p,
    String providerId,
    List<AgentSession> list,
  ) {
    final open = _expandedProviders.contains(providerId);
    final hasRunning = list.any(
      (s) => s.running || widget.streamingIds.contains(s.id),
    );
    final accent = providerAccentColor(providerId, p);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () => setState(() {
          if (open) {
            _expandedProviders.remove(providerId);
          } else {
            _expandedProviders.add(providerId);
          }
        }),
        child: Container(
          padding: const EdgeInsets.fromLTRB(8, 6, 10, 6),
          decoration: BoxDecoration(
            color: p.surfaceElevated.withValues(alpha: open ? 0.95 : 0.65),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: open ? accent.withValues(alpha: 0.32) : p.border.withValues(alpha: 0.65),
            ),
          ),
          child: Row(
            children: [
              Icon(
                open
                    ? Icons.keyboard_arrow_down_rounded
                    : Icons.keyboard_arrow_right_rounded,
                size: 16,
                color: p.textSecondary,
              ),
              const SizedBox(width: 4),
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(color: accent, shape: BoxShape.circle),
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  providerShortLabel(providerId),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: p.textPrimary,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (hasRunning) ...[
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                  margin: const EdgeInsets.only(right: 6),
                  decoration: BoxDecoration(
                    color: p.onlineGreen.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    S.t('运行中', 'Live'),
                    style: TextStyle(
                      color: p.onlineGreen,
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  color: p.bg,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: p.border.withValues(alpha: 0.7)),
                ),
                child: Text(
                  '${list.length}',
                  style: TextStyle(
                    color: p.textSecondary,
                    fontSize: 11,
                    fontFamily: AppTheme.monoFamily,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTile(AgentSession s) => SessionRowTile(
        session: s,
        showProject: false,
        compact: true,
        isStreaming: widget.streamingIds.contains(s.id),
        isPinned: widget.pinnedSessionIds.contains(s.id),
        onTap: () => widget.onOpenSession(s),
        onLongPress: widget.onLongPressSession == null
            ? null
            : () => widget.onLongPressSession!(s),
      );
}
