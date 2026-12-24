import 'package:material_ui/material_ui.dart';
import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../models/bridge_models.dart';
import '../services/dock_alert_center.dart';
import 'motion_widgets.dart';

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

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final running = session.running || isStreaming;
    final unreadDone = !running && DockAlertCenter.instance.isSessionUnread(session.id, deviceId: deviceId);
    final subtitleParts = <String>[
      ?hostLabel,
      if (session.accessLabel.isNotEmpty) session.accessLabel,
      if (showProject && session.projectName.isNotEmpty) session.projectName,
      if (!showProject && session.model.isNotEmpty) session.model,
    ];
    final provColor = providerAccentColor(session.providerId, p);

    return Material(
      color: selected ? p.brandStart.withValues(alpha: 0.11) : Colors.transparent,
      borderRadius: BorderRadius.circular(9),
      child: InkWell(
        borderRadius: BorderRadius.circular(9),
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 10 : 14,
            vertical: compact ? 8.5 : 10,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  if (isPinned) ...[
                    Padding(
                      padding: const EdgeInsets.only(right: 5),
                      child: Icon(Icons.push_pin_rounded, size: 12, color: p.textSecondary),
                    ),
                  ],
                  if (isWatched) ...[
                    const Padding(
                      padding: EdgeInsets.only(right: 5),
                      child: Icon(
                        Icons.notifications_active_rounded,
                        size: 13,
                        color: Color(0xFFF59E0B),
                      ),
                    ),
                  ],
                  Expanded(
                    child: Text(
                      session.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: selected ? p.brandStart : p.textPrimary,
                        fontSize: compact ? 13 : 13.5,
                        fontWeight: (selected || unreadDone) ? FontWeight.w600 : FontWeight.w400,
                        height: 1.3,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (running)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(
                        color: p.onlineGreen.withValues(alpha: 0.13),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(right: 3),
                            child: PulsingDot(color: p.onlineGreen, size: 5.5),
                          ),
                          Text(
                            S.t('运行中', 'Running'),
                            style: TextStyle(
                              color: p.onlineGreen,
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    )
                  else if (unreadDone)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(
                        color: p.brandStart.withValues(alpha: 0.13),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 6,
                            height: 6,
                            margin: const EdgeInsets.only(right: 5),
                            decoration: BoxDecoration(
                              color: p.brandStart,
                              shape: BoxShape.circle,
                            ),
                          ),
                          Text(
                            DockAlertCenter.instance.unreadOutcome(deviceId, session.id)?.badge ?? S.t('刚完成', 'Done'),
                            style: TextStyle(
                              color: p.brandStart,
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    )
                  else
                    Text(
                      formatRelativeTime(session.updatedAt),
                      style: TextStyle(
                        color: p.textSecondary,
                        fontSize: 11,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 3),
              Row(
                children: [
                  if (showProvider) ...[
                    Container(
                      width: 6,
                      height: 6,
                      margin: const EdgeInsets.only(right: 5),
                      decoration: BoxDecoration(
                        color: provColor,
                        shape: BoxShape.circle,
                      ),
                    ),
                    Text(
                      providerShortLabel(session.providerId),
                      style: TextStyle(
                        color: provColor,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        height: 1.25,
                      ),
                    ),
                    if (subtitleParts.isNotEmpty)
                      Text(
                        ' · ',
                        style: TextStyle(
                          color: p.textSecondary.withValues(alpha: 0.7),
                          fontSize: 11.5,
                          height: 1.25,
                        ),
                      ),
                  ],
                  Expanded(
                    child: Text(
                      subtitleParts.join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: p.textSecondary.withValues(alpha: 0.85),
                        fontSize: 11.5,
                        height: 1.25,
                      ),
                    ),
                  ),
                  if (session.artifactCount > 0) ...[
                    const SizedBox(width: 6),
                    Icon(Icons.attach_file_rounded, size: 11.5, color: p.textSecondary),
                    Text(
                      '${session.artifactCount}',
                      style: TextStyle(color: p.textSecondary, fontSize: 10.5),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
