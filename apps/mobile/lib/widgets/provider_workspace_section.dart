import 'package:material_ui/material_ui.dart';
import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../models/bridge_models.dart';
import 'agent_brand_logo.dart';
import 'project_session_group.dart';
import 'session_row_tile.dart';

class ProviderWorkspaceSection extends StatefulWidget {
  const ProviderWorkspaceSection({
    super.key,
    this.deviceId,
    required this.providerId,
    required this.projects,
    required this.pinnedProjectNames,
    required this.pinnedSessionIds,
    this.watchedSessionIds = const {},
    required this.streamingIds,
    required this.onOpenSession,
    required this.onLongPressProject,
    required this.onLongPressSession,
    this.onCreateInProject,
    this.expandAllProjects = false,
    this.initiallyExpanded = true,
  });

  final String providerId;
  final String? deviceId;
  final List<MapEntry<String, List<AgentSession>>> projects;
  final Set<String> pinnedProjectNames;
  final Set<String> pinnedSessionIds;
  final Set<String> watchedSessionIds;
  final Set<String> streamingIds;
  final ValueChanged<AgentSession> onOpenSession;
  final ValueChanged<String> onLongPressProject;
  final ValueChanged<AgentSession> onLongPressSession;
  final void Function(String projectName, String workdir)? onCreateInProject;
  final bool expandAllProjects;
  final bool initiallyExpanded;

  @override
  State<ProviderWorkspaceSection> createState() =>
      _ProviderWorkspaceSectionState();
}

class _ProviderWorkspaceSectionState extends State<ProviderWorkspaceSection> {
  late bool _expanded = widget.initiallyExpanded;

  @override
  void didUpdateWidget(covariant ProviderWorkspaceSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.expandAllProjects && !oldWidget.expandAllProjects) {
      _expanded = true;
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final accent = providerAccentColor(widget.providerId, p);
    var totalSessions = 0;
    var hasRunning = false;
    for (final entry in widget.projects) {
      totalSessions += entry.value.length;
      if (!hasRunning &&
          entry.value.any(
            (s) => s.running || widget.streamingIds.contains(s.id),
          )) {
        hasRunning = true;
      }
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildHeader(p, accent, totalSessions, hasRunning),
          if (_expanded)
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
                  for (var i = 0; i < widget.projects.length; i++)
                    ProjectSessionGroup(
                      deviceId: widget.deviceId,
                      key: ValueKey(
                        'prov_${widget.providerId}_proj_${widget.projects[i].key}',
                      ),
                      projectName: widget.projects[i].key,
                      sessions: widget.projects[i].value,
                      isPinned: widget.pinnedProjectNames
                          .contains(widget.projects[i].key),
                      pinnedSessionIds: widget.pinnedSessionIds,
                      watchedSessionIds: widget.watchedSessionIds,
                      streamingIds: widget.streamingIds,
                      showProviderBadge: false,
                      showDivider: i < widget.projects.length - 1,
                      initiallyExpanded: widget.expandAllProjects || i == 0,
                      onOpenSession: widget.onOpenSession,
                      onLongPressProject: () =>
                          widget.onLongPressProject(widget.projects[i].key),
                      onLongPressSession: widget.onLongPressSession,
                      onCreateInProject: widget.onCreateInProject == null
                          ? null
                          : () => widget.onCreateInProject!(
                                widget.projects[i].key,
                                widget.projects[i].value.first.workdir,
                              ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildHeader(
    AppPalette p,
    Color accent,
    int totalSessions,
    bool hasRunning,
  ) {
    final projWord = widget.projects.length == 1 ? 'project' : 'projects';
    final sessWord = totalSessions == 1 ? 'session' : 'sessions';
    final summary = S.t(
      '${widget.projects.length} 个项目 · $totalSessions 条会话',
      '${widget.projects.length} $projWord · $totalSessions $sessWord',
    );
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: () => setState(() => _expanded = !_expanded),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(6, 4, 6, 8),
        child: Row(
          children: [
            AgentBrandLogo(providerId: widget.providerId, size: 22),
            const SizedBox(width: 8),
            Text(
              providerShortLabel(widget.providerId),
              style: TextStyle(
                color: p.textPrimary,
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.1,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                summary,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: p.textSecondary.withValues(alpha: 0.85),
                  fontSize: 11.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            if (hasRunning && !_expanded) ...[
              Container(
                width: 6.5,
                height: 6.5,
                margin: const EdgeInsets.only(right: 6),
                decoration: BoxDecoration(
                  color: p.onlineGreen,
                  shape: BoxShape.circle,
                ),
              ),
            ],
            Icon(
              _expanded
                  ? Icons.keyboard_arrow_down_rounded
                  : Icons.keyboard_arrow_right_rounded,
              size: 18,
              color: p.textSecondary,
            ),
          ],
        ),
      ),
    );
  }
}
