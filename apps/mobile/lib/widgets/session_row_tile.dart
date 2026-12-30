import 'package:material_ui/material_ui.dart';

import '../app_theme.dart';
import 'mesh_visuals.dart';
import 'agent_brand_logo.dart';
import '../l10n/app_strings.dart';
import '../models/bridge_models.dart';
import '../services/dock_alert_center.dart';

String formatRelativeTime(DateTime t) {
  final diff = DateTime.now().difference(t);
  if (diff.inSeconds < 60) return S.t('刚刚', 'Just now');
  if (diff.inMinutes < 60) return S.t('${diff.inMinutes}分钟前', '${diff.inMinutes}m ago');
  if (diff.inHours < 24) return S.t('${diff.inHours}小时前', '${diff.inHours}h ago');
  if (diff.inDays == 1) return S.t('昨天', 'Yesterday');
  if (diff.inDays < 7) return S.t('${diff.inDays}天前', '${diff.inDays}d ago');
  return '${t.month}-${t.day}';
}

String providerShortLabel(String id) {
  switch (id) {
    case 'antigravity':
      return 'Antigravity';
    case 'chatgpt':
      return 'ChatGPT';
    case 'codex':
      return 'Codex';
    case 'gemini':
      return 'Gemini';
    case 'claude':
      return 'Claude';
    case 'dsh':
      return 'DeepSeek';
    case 'workbuddy':
      return 'WorkBuddy';
    case 'opencode':
      return 'OpenCode';
    default:
      return id;
  }
}

String providerCompactTag(String id) {
  switch (id) {
    case 'antigravity':
      return 'AGY';
    case 'chatgpt':
      return 'ChatGPT';
    case 'codex':
      return 'Codex';
    case 'gemini':
      return 'Gemini';
    case 'claude':
      return 'Claude';
    case 'dsh':
      return 'DeepSeek';
    case 'workbuddy':
      return 'WorkBuddy';
    case 'opencode':
      return 'OpenCode';
    default:
      return id;
  }
}

Color providerAccentColor(String id, AppPalette p) {
  switch (id) {
    case 'antigravity':
      return p.brandStart;
    case 'chatgpt':
      return p.isDark ? const Color(0xFF71DAC1) : const Color(0xFF08725E);
    case 'codex':
      return p.directAccent;
    case 'claude':
      return const Color(0xFFD97706);
    case 'gemini':
      return const Color(0xFF8B5CF6);
    case 'dsh':
      return const Color(0xFF06B6D4);
    case 'workbuddy':
      return const Color(0xFF7C3AED);
    case 'opencode':
      return const Color(0xFF6366F1);
    default:
      return p.textSecondary;
  }
}

/// Reserve the trailing source and access label together. Only the variable
/// project/host path should give up space when names are long.
class _WorkspaceSubtitle extends StatelessWidget {
  const _WorkspaceSubtitle({
    required this.project,
    required this.host,
    required this.source,
    required this.access,
    required this.style,
  });

  final String project, source, access;
  final String? host;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final location = [project, ?host].where((s) => s.isNotEmpty).join(' · ');
    final detail = [source, access].where((s) => s.isNotEmpty).join(' · ');
    final label = Text(location, maxLines: 1, overflow: TextOverflow.ellipsis, style: style);
    if (detail.isEmpty) return label;
    return LayoutBuilder(
      builder: (context, box) {
        final stacked = box.maxWidth < MediaQuery.textScalerOf(context).scale(12) * 21;
        if (stacked) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              label,
              Text(detail, style: style),
            ],
          );
        }
        return Row(
          children: [
            Expanded(child: label),
            const SizedBox(width: 8),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: box.maxWidth * .52),
              child: Text(detail, maxLines: 1, overflow: TextOverflow.ellipsis, style: style),
            ),
          ],
        );
      },
    );
  }
}

class SessionRowTile extends StatelessWidget {
  const SessionRowTile({
    super.key,
    required this.session,
    this.deviceId,
    this.hostLabel,
    required this.onTap,
    this.onLongPress,
    this.isStreaming = false,
    this.isPinned = false,
    this.isWatched = false,
    this.selected = false,
    this.showProject = true,
    this.showProvider = true,
    this.compact = false,
    this.workspace = false,
    this.showOrigin = true,
    this.runningOverride,
    this.statusLabel,
    this.projectLabel,
  });

  final AgentSession session;
  final String? deviceId;
  final String? hostLabel;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final bool isStreaming;
  final bool isPinned;
  final bool isWatched;
  final bool selected;
  final bool showProject;
  final bool showProvider;
  final bool compact;
  final bool workspace;
  final bool showOrigin;
  final bool? runningOverride;
  final String? statusLabel;
  final String? projectLabel;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final running = runningOverride ?? (session.running || isStreaming);
    final alerts = DockAlertCenter.instance;
    final unread = !running && alerts.isSessionUnread(session.id, deviceId: deviceId);
    final meta = <String>[
      if (workspace && !showProject && showProvider) providerShortLabel(session.providerId),
      ?hostLabel,
      if (showProject) projectLabel ?? session.displayProjectName,
      if (session.accessLabel.isNotEmpty) session.accessLabel,
      if (showOrigin && workspace && !showProject)
        switch (session.origin) {
          'cli' => 'CLI',
          'desktop' => S.t('桌面端', 'Desktop'),
          _ => S.t('来源未知', 'Unknown'),
        }
      else if (showOrigin && session.displayOriginLabel.isNotEmpty)
        session.displayOriginLabel,
      if (!showProject && session.model.isNotEmpty) session.model,
    ];
    final state = statusLabel ?? (running
        ? S.t('运行中', 'Running')
        : unread
        ? alerts.unreadOutcome(deviceId, session.id)?.badge ?? S.t('刚完成', 'Done')
        : formatRelativeTime(session.updatedAt));
    final statusColor = statusLabel != null
        ? p.brandStart
        : running ? p.onlineGreen : unread ? p.brandStart : p.textSecondary;
    final secondary = TextStyle(color: p.textSecondary, fontSize: 13, height: 1.45);
    final large = MediaQuery.textScalerOf(context).scale(13) > 16;
    final badges = <Widget>[
      if (isPinned)
        Icon(
          Icons.push_pin_rounded,
          size: 14,
          color: p.textSecondary,
          semanticLabel: S.t('已置顶', 'Pinned'),
        ),
      if (isWatched)
        Icon(
          Icons.notifications_active_rounded,
          size: 14,
          color: p.textSecondary,
          semanticLabel: S.t('重点提醒', 'Watched'),
        ),
      if (session.artifactCount > 0) ...[
        Icon(Icons.attach_file_rounded, size: 14, color: p.textSecondary),
        Text('${session.artifactCount}', style: secondary),
      ],
      const SizedBox(width: 8),
      Text(
        state,
        style: secondary.copyWith(color: statusColor),
      ),
    ];
    final provider = Text(
      providerShortLabel(session.providerId),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: secondary.copyWith(color: providerAccentColor(session.providerId, p)),
    );
    if (workspace) {
      final roomy = !large && MediaQuery.sizeOf(context).width >= 350;
      final simple = roomy && !isPinned && !isWatched && session.artifactCount == 0;
      final title = Text(
        session.title,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: showProject ? 15.3 : 14,
          height: 1.43,
          color: p.textPrimary,
          fontWeight: unread ? FontWeight.w700 : FontWeight.w500,
        ),
      );
      return InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Container(
          constraints: BoxConstraints(minHeight: showProject ? 66 : 48),
          padding: EdgeInsets.symmetric(horizontal: showProject ? 18 : 10, vertical: showProject ? 9 : 7),
          child: Row(
            children: [
              if (roomy && showProject) ...[const ProjectFolderIcon(), const SizedBox(width: 12)],
              if (!showProject && showProvider && !large) ...[
                AgentBrandLogo(providerId: session.providerId, size: 22),
                const SizedBox(width: 10),
              ] else if (!showProject && roomy) ...[
                Container(
                  height: 32,
                  width: 14,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    border: Border(left: BorderSide(color: p.border)),
                  ),
                  child: Divider(color: p.border),
                ),
                Icon(Icons.chat_bubble_outline_rounded, color: p.textSecondary, size: 15),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: Container(
                  decoration: showProject
                      ? BoxDecoration(
                          border: Border(bottom: BorderSide(color: p.border, width: .6)),
                        )
                      : null,
                  padding: EdgeInsets.only(bottom: showProject ? 8 : 0),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (simple)
                        Row(
                          children: [
                            Expanded(child: title),
                            const SizedBox(width: 6),
                            ConstrainedBox(
                              constraints: BoxConstraints(
                                maxWidth: MediaQuery.sizeOf(context).width * .32,
                              ),
                              child: Text(
                                state,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: statusColor,
                                ),
                              ),
                            ),
                          ],
                        )
                      else
                        title,
                      if (showProject)
                        Padding(
                          padding: const EdgeInsets.only(top: 3),
                          child: _WorkspaceSubtitle(
                            project: projectLabel ?? session.displayProjectName,
                            host: hostLabel,
                            source: [
                              if (showProvider) providerCompactTag(session.providerId),
                              if (showOrigin && session.displayOriginLabel.isNotEmpty)
                                session.displayOriginLabel,
                            ].join(' '),
                            access: session.accessLabel,
                            style: secondary.copyWith(fontSize: 12),
                          ),
                        )
                      else if (meta.isNotEmpty || showProvider)
                        Padding(
                          padding: const EdgeInsets.only(top: 3),
                          child: Text(
                            [
                              ...meta,
                            ].join(' · '),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: secondary.copyWith(fontSize: 12),
                          ),
                        ),
                      if (!simple)
                        Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: badges),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }
    return Material(
      color: selected ? p.brandStart.withValues(alpha: .08) : Colors.transparent,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: compact ? 12 : 16, vertical: 11),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                session.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: selected ? p.brandStart : p.textPrimary,
                  fontSize: 15.5,
                  fontWeight: unread || selected ? FontWeight.w600 : FontWeight.w500,
                  height: 1.43,
                ),
              ),
              const SizedBox(height: 4),
              if (large || projectLabel != null) ...[
                if (meta.isNotEmpty)
                  Text(
                    meta.join(' · '),
                    style: secondary,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (showProvider) ...[provider, const SizedBox(width: 6)],
                    ...badges,
                  ],
                ),
              ] else
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        meta.join(' · '),
                        style: secondary,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (showProvider) ...[const SizedBox(width: 6), Flexible(child: provider)],
                    ...badges,
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}
