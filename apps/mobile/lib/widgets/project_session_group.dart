import 'package:material_ui/material_ui.dart';

import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../models/bridge_models.dart';
import 'session_row_tile.dart';

bool isUngroupedProjectName(String name) {
  final n = name.trim().toLowerCase();
  return n.isEmpty || n == '未分组' || n == '默认工作区' || n == 'ungrouped';
}

class ProjectSessionGroup extends StatefulWidget {
  const ProjectSessionGroup({
    super.key,
    this.deviceId,
    required this.projectName,
    required this.sessions,
    required this.onOpenSession,
    this.onCreateInProject,
    this.onLongPressProject,
    this.onLongPressSession,
    this.isPinned = false,
    this.pinnedSessionIds = const {},
    this.watchedSessionIds = const {},
    this.streamingIds = const {},
    this.initiallyExpanded = false,
    this.showProviderBadge = true,
    this.showDivider = true,
  });

  final String projectName;
  final String? deviceId;
  final List<AgentSession> sessions;
  final ValueChanged<AgentSession> onOpenSession;
  final VoidCallback? onCreateInProject;
  final VoidCallback? onLongPressProject;
  final ValueChanged<AgentSession>? onLongPressSession;
  final bool isPinned;
  final Set<String> pinnedSessionIds;
  final Set<String> watchedSessionIds;
  final Set<String> streamingIds;
  final bool initiallyExpanded;
  final bool showProviderBadge;
  final bool showDivider;

  @override
  State<ProjectSessionGroup> createState() => _ProjectSessionGroupState();
}

class _ProjectSessionGroupState extends State<ProjectSessionGroup> {
  late bool _expanded = widget.initiallyExpanded;

  @override
  Widget build(BuildContext context) {
    final rows = widget.sessions;
    final canCreate =
        rows.isNotEmpty && rows.every((s) => s.canCreateHere && s.workdir == rows.first.workdir);
    return Column(
      children: [
        ProjectHeading(
          name: widget.projectName,
          count: rows.length,
          expanded: _expanded,
          pinned: widget.isPinned,
          running: rows.any((s) => s.running || widget.streamingIds.contains(s.id)),
          onToggle: () => setState(() => _expanded = !_expanded),
          onLongPress: widget.onLongPressProject,
          onCreate: canCreate && !isUngroupedProjectName(widget.projectName)
              ? widget.onCreateInProject
              : null,
        ),
        if (_expanded)
          for (final s in rows)
            SessionRowTile(
              session: s,
              deviceId: widget.deviceId,
              showProject: false,
              showProvider: widget.showProviderBadge,
              compact: true,
              isStreaming: widget.streamingIds.contains(s.id),
              isPinned: widget.pinnedSessionIds.contains(s.id),
              isWatched: widget.watchedSessionIds.contains(s.id),
              onTap: () => widget.onOpenSession(s),
              onLongPress: () => widget.onLongPressSession?.call(s),
            ),
      ],
    );
  }
}

class ProjectHeading extends StatelessWidget {
  const ProjectHeading({
    super.key,
    required this.name,
    required this.count,
    required this.expanded,
    required this.pinned,
    required this.running,
    required this.onToggle,
    this.onLongPress,
    this.onCreate,
    this.detail,
  });

  final String name;
  final int count;
  final bool expanded;
  final bool pinned;
  final bool running;
  final String? detail;
  final VoidCallback onToggle;
  final VoidCallback? onLongPress;
  final VoidCallback? onCreate;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final large = MediaQuery.textScalerOf(context).scale(13) > 16;
    final activity = Text(S.t('运行中', 'Running'), style: TextStyle(color: p.onlineGreen, fontSize: 12));
    final total = Text('$count', style: TextStyle(color: p.textSecondary, fontSize: 13));
    return Row(
      children: [
        Expanded(
          child: Semantics(
            expanded: expanded,
            button: true,
            child: InkWell(
              onTap: onToggle,
              onLongPress: onLongPress,
              child: Container(
                constraints: const BoxConstraints(minHeight: AppLayout.target),
                padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
                child: Row(
                  children: [
                    Icon(
                      pinned
                          ? Icons.push_pin_outlined
                          : expanded
                          ? Icons.folder_open_rounded
                          : Icons.folder_outlined,
                      size: 18,
                      color: pinned ? p.brandStart : p.textSecondary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14.5,
                              height: 1.4,
                              color: p.textPrimary,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          if (detail != null)
                            Text(
                              detail!,
                              maxLines: expanded ? null : 1,
                              overflow: expanded ? TextOverflow.visible : TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 12, height: 1.45, color: p.textSecondary),
                            ),
                          if (large)
                            Wrap(spacing: 8, children: [if (!expanded && running) activity, total]),
                        ],
                      ),
                    ),
                    const SizedBox(width: 6),
                    if (!large && !expanded && running) ...[activity, const SizedBox(width: 6)],
                    if (!large) total,
                    Icon(
                      expanded ? Icons.keyboard_arrow_down : Icons.keyboard_arrow_right,
                      size: 20,
                      color: p.textSecondary,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (onCreate != null)
          IconButton(
            icon: Icon(Icons.add, color: p.textSecondary, size: 20),
            tooltip: S.t('在此项目新建会话', 'New session in project'),
            onPressed: onCreate,
          ),
      ],
    );
  }
}
