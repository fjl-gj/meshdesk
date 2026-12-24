import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../models/bridge_models.dart';
import 'motion_widgets.dart';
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

  List<String> _distinctProviders() {
    final seen = <String>{};
    final out = <String>[];
    for (final s in widget.sessions) {
      if (seen.add(s.providerId)) out.add(s.providerId);
    }
    return out;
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
    final providerIds = _distinctProviders();
    final providerSummary = widget.showProviderBadge
        ? providerIds.map(providerCompactTag).join(' / ')
        : '';
    final latest = widget.sessions.isNotEmpty ? widget.sessions.first.updatedAt : null;
    final hasRunning = widget.sessions.any(
      (s) => s.running || widget.streamingIds.contains(s.id),
    );
    final ungrouped = isUngroupedProjectName(widget.projectName);
    if (ungrouped) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Divider(
            height: 1,
            indent: 14,
            endIndent: 14,
            color: p.border.withValues(alpha: 0.55),
          ),
          InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => setState(() => _expanded = !_expanded),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 10, 9),
              child: Row(
                children: [
                  Text(
                    S.t('未分组', 'Ungrouped'),
                    style: TextStyle(
                      color: p.textSecondary.withValues(alpha: 0.85),
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    '${widget.sessions.length}',
                    style: TextStyle(
                      color: p.textSecondary.withValues(alpha: 0.7),
                      fontSize: 11.5,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  if (hasRunning && !_expanded) ...[
                    const SizedBox(width: 7),
                    PulsingDot(color: p.onlineGreen, size: 6),
                  ],
                  const Spacer(),
                  AnimatedRotation(
                    turns: _expanded ? 0.25 : 0.0,
                    duration: const Duration(milliseconds: 200),
                    curve: Curves.easeOutCubic,
                    child: Icon(
                      LucideIcons.chevronRight,
                      size: 15,
                      color: p.textSecondary.withValues(alpha: 0.72),
                    ),
                  ),
                ],
              ),
            ),
          ),
          AnimatedSize(
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: _expanded
                ? Padding(
                    padding: const EdgeInsets.fromLTRB(6, 0, 6, 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (var i = 0; i < widget.sessions.length; i++) ...[
                          SessionRowTile(
                        deviceId: widget.deviceId,
                            session: widget.sessions[i],
                            showProject: false,
                            showProvider: widget.showProviderBadge,
                            compact: true,
                            isStreaming: widget.streamingIds.contains(widget.sessions[i].id),
                            isPinned: widget.pinnedSessionIds.contains(widget.sessions[i].id),
                            isWatched: widget.watchedSessionIds.contains(widget.sessions[i].id),
                            onTap: () => widget.onOpenSession(widget.sessions[i]),
                            onLongPress: widget.onLongPressSession == null
                                ? null
                                : () => widget.onLongPressSession!(widget.sessions[i]),
                          ),
                          if (i < widget.sessions.length - 1)
                            Divider(
                              height: 1,
                              indent: 12,
                              endIndent: 12,
                              color: p.border.withValues(alpha: 0.35),
                            ),
                        ],
                      ],
                    ),
                  )
                : const SizedBox.shrink(),
          ),
        ],
      );
    }
    final iconBg = hasRunning
        ? p.onlineGreen.withValues(alpha: 0.12)
        : (widget.isPinned
            ? p.brandStart.withValues(alpha: 0.12)
            : p.surfaceElevated);
    final iconColor = hasRunning
        ? p.onlineGreen
        : (widget.isPinned
            ? p.brandStart
            : (ungrouped ? p.textSecondary.withValues(alpha: 0.78) : p.textSecondary));
    final leadingIcon = widget.isPinned
        ? Icons.push_pin_rounded
        : (ungrouped
            ? LucideIcons.inbox
            : (_expanded ? LucideIcons.folderOpen : LucideIcons.folder));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => setState(() => _expanded = !_expanded),
          onLongPress: widget.onLongPressProject,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 11, 8, 11),
            child: Row(
              children: [
                Container(
                  width: 34,
                  height: 34,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: iconBg,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(leadingIcon, size: 17, color: iconColor),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              ungrouped
                                  ? S.t('未分组 · 非项目会话', 'Ungrouped · Standalone')
                                  : widget.projectName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: ungrouped ? p.textSecondary : p.textPrimary,
                                fontSize: 14.5,
                                fontWeight: FontWeight.w600,
                                height: 1.25,
                              ),
                            ),
                          ),
                          if (hasRunning && !_expanded) ...[
                            const SizedBox(width: 7),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6.5, vertical: 2),
                              decoration: BoxDecoration(
                                color: p.onlineGreen.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Padding(
                                    padding: const EdgeInsets.only(right: 2),
                                    child: PulsingDot(color: p.onlineGreen, size: 5),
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
                      const SizedBox(height: 2.5),
                      Text(
                        S.t(
                          '${providerSummary.isNotEmpty ? '$providerSummary · ' : ''}${widget.sessions.length} 条会话${latest != null ? ' · ${formatRelativeTime(latest)}' : ''}',
                          '${providerSummary.isNotEmpty ? '$providerSummary · ' : ''}${widget.sessions.length} ${widget.sessions.length == 1 ? 'session' : 'sessions'}${latest != null ? ' · ${formatRelativeTime(latest)}' : ''}',
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: p.textSecondary.withValues(alpha: 0.82),
                          fontSize: 11.5,
                        ),
                      ),
                    ],
                  ),
                ),
                if (widget.onCreateInProject != null && !ungrouped &&
                    widget.sessions.isNotEmpty && widget.sessions.every(
                      (s) => s.canCreateHere && s.workdir == widget.sessions.first.workdir,
                    ))
                  IconButton(
                    tooltip: S.t('在此项目新建会话', 'New session in project'),
                    visualDensity: VisualDensity.compact,
                    icon: Icon(LucideIcons.plus, size: 17, color: p.textSecondary),
                    onPressed: widget.onCreateInProject,
                  ),
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: AnimatedRotation(
                    turns: _expanded ? 0.25 : 0.0,
                    duration: const Duration(milliseconds: 200),
                    curve: Curves.easeOutCubic,
                    child: Icon(
                      LucideIcons.chevronRight,
                      size: 16,
                      color: p.textSecondary.withValues(alpha: 0.72),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          child: _expanded
              ? Container(
                  margin: const EdgeInsets.fromLTRB(10, 0, 10, 10),
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                  decoration: BoxDecoration(
                    color: p.surfaceElevated.withValues(alpha: 0.52),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < widget.sessions.length; i++) ...[
                        SessionRowTile(
                          deviceId: widget.deviceId,
                          session: widget.sessions[i],
                          showProject: false,
                          showProvider: widget.showProviderBadge,
                          compact: true,
                          isStreaming: widget.streamingIds.contains(widget.sessions[i].id),
                          isPinned: widget.pinnedSessionIds.contains(widget.sessions[i].id),
                          isWatched: widget.watchedSessionIds.contains(widget.sessions[i].id),
                          onTap: () => widget.onOpenSession(widget.sessions[i]),
                          onLongPress: widget.onLongPressSession == null
                              ? null
                              : () => widget.onLongPressSession!(widget.sessions[i]),
                        ),
                        if (i < widget.sessions.length - 1)
                          Divider(
                            height: 1,
                            indent: 10,
                            endIndent: 10,
                            color: p.border.withValues(alpha: 0.35),
                          ),
                      ],
                    ],
                  ),
                )
              : const SizedBox.shrink(),
        ),
        if (widget.showDivider)
          Divider(
            height: 1,
            indent: 58,
            endIndent: 14,
            color: p.border.withValues(alpha: 0.45),
          ),
      ],
    );
  }
}
