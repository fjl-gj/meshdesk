import 'package:material_ui/material_ui.dart';

import '../app_theme.dart';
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
    this.showOrigin = true,
    this.runningOverride,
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
  final bool showOrigin;
  final bool? runningOverride;
  final String? projectLabel;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final running = runningOverride ?? (session.running || isStreaming);
    final alerts = DockAlertCenter.instance;
    final unread = !running && alerts.isSessionUnread(session.id, deviceId: deviceId);
    final meta = <String>[
      ?hostLabel,
      if (showProject) projectLabel ?? session.displayProjectName,
      if (session.accessLabel.isNotEmpty) session.accessLabel,
      if (showOrigin && session.displayOriginLabel.isNotEmpty) session.displayOriginLabel,
      if (!showProject && session.model.isNotEmpty) session.model,
    ];
    final state = running
        ? S.t('运行中', 'Running')
        : unread
        ? alerts.unreadOutcome(deviceId, session.id)?.badge ?? S.t('刚完成', 'Done')
        : formatRelativeTime(session.updatedAt);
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
        style: secondary.copyWith(
          color: running
              ? p.onlineGreen
              : unread
              ? p.brandStart
              : p.textSecondary,
        ),
      ),
    ];
    final provider = Text(
      providerShortLabel(session.providerId),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: secondary.copyWith(color: providerAccentColor(session.providerId, p)),
    );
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
