import 'package:material_ui/material_ui.dart';

import '../app_theme.dart';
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
  State<ProviderWorkspaceSection> createState() => _ProviderWorkspaceSectionState();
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
  Widget build(BuildContext context) => Column(
    children: [
      ProviderHeading(
        provider: widget.providerId,
        count: widget.projects.fold(0, (n, p) => n + p.value.length),
        expanded: _expanded,
        onToggle: () => setState(() => _expanded = !_expanded),
      ),
      if (_expanded)
        for (final p in widget.projects)
          ProjectSessionGroup(
            key: ValueKey((widget.deviceId, widget.providerId, p.key)),
            deviceId: widget.deviceId,
            projectName: p.key,
            sessions: p.value,
            isPinned: widget.pinnedProjectNames.contains(p.key),
            pinnedSessionIds: widget.pinnedSessionIds,
            watchedSessionIds: widget.watchedSessionIds,
            streamingIds: widget.streamingIds,
            showProviderBadge: false,
            initiallyExpanded: widget.expandAllProjects || p == widget.projects.first,
            onOpenSession: widget.onOpenSession,
            onLongPressProject: () => widget.onLongPressProject(p.key),
            onLongPressSession: widget.onLongPressSession,
            onCreateInProject: widget.onCreateInProject == null
                ? null
                : () => widget.onCreateInProject!(p.key, p.value.first.workdir),
          ),
    ],
  );
}

class ProviderHeading extends StatelessWidget {
  const ProviderHeading({
    super.key,
    required this.provider,
    required this.count,
    required this.expanded,
    required this.onToggle,
    this.origin,
  });
  final String provider;
  final String? origin;
  final bool expanded;
  final int count;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Semantics(
      expanded: expanded,
      button: true,
      child: InkWell(
        onTap: onToggle,
        child: Container(
          constraints: const BoxConstraints(minHeight: AppLayout.target),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          decoration: BoxDecoration(color: p.canvas),
          child: Row(
            children: [
              AgentBrandLogo(providerId: provider, size: 22),
              const SizedBox(width: 8),
              Expanded(
                child: Wrap(
                  spacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      providerShortLabel(provider),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: p.textPrimary),
                    ),
                    if (origin != null)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: origin == 'CLI' ? p.lavender : p.mint,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          origin!,
                          style: TextStyle(
                            color: origin == 'CLI' ? p.brandStart : p.onlineGreen,
                            fontSize: 12,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Text('$count', style: TextStyle(color: p.textSecondary, fontSize: 13)),
              Icon(expanded ? Icons.expand_less : Icons.expand_more, size: 20, color: p.textSecondary),
            ],
          ),
        ),
      ),
    );
  }
}
