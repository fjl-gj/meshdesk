import 'package:material_ui/material_ui.dart';
import '../app_theme.dart';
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
            padding: const EdgeInsets.fromLTRB(12, 12, 6, 12),
            child: Row(
              children: [
                Icon(
                  _expanded
                      ? Icons.keyboard_arrow_down_rounded
                      : Icons.keyboard_arrow_right_rounded,
                  size: 18,
                  color: p.textSecondary,
                ),
                const SizedBox(width: 6),
                Icon(
                  widget.isPinned
                      ? Icons.push_pin_rounded
                      : (_expanded ? Icons.folder_open_rounded : Icons.folder_outlined),
                  size: widget.isPinned ? 16 : 18,
                  color: (hasRunning || widget.isPinned) ? p.brandStart : p.textSecondary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.projectName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: p.textPrimary,
                          fontSize: 14.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${widget.sessions.length} 条会话${latest != null ? ' · ${formatRelativeTime(latest)}' : ''}',
                        style: TextStyle(color: p.textSecondary, fontSize: 11.5),
                      ),
                    ],
                  ),
                ),
                if (widget.onCreateInProject != null)
                  IconButton(
                    tooltip: '在此项目新建会话',
                    visualDensity: VisualDensity.compact,
                    icon: Icon(Icons.add_rounded, size: 20, color: p.textSecondary),
                    onPressed: widget.onCreateInProject,
                  ),
              ],
            ),
          ),
        ),
        if (_expanded)
          for (final s in widget.sessions)
            SessionRowTile(
              session: s,
              showProject: false,
              indent: 18,
              isStreaming: widget.streamingIds.contains(s.id),
              isPinned: widget.pinnedSessionIds.contains(s.id),
              onTap: () => widget.onOpenSession(s),
              onLongPress: widget.onLongPressSession == null
                  ? null
                  : () => widget.onLongPressSession!(s),
            ),
        Divider(height: 1, indent: 14, endIndent: 14, color: p.border.withValues(alpha: 0.55)),
      ],
    );
  }
}
