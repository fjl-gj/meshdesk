import 'package:material_ui/material_ui.dart';
import '../app_theme.dart';
import '../models/bridge_models.dart';

String formatRelativeTime(DateTime t) {
  final diff = DateTime.now().difference(t);
  if (diff.inSeconds < 60) return '刚刚';
  if (diff.inMinutes < 60) return '${diff.inMinutes}分钟前';
  if (diff.inHours < 24) return '${diff.inHours}小时前';
  if (diff.inDays == 1) return '昨天';
  if (diff.inDays < 7) return '${diff.inDays}天前';
  return '${t.month}-${t.day}';
}

String providerShortLabel(String id) {
  switch (id) {
    case 'antigravity':
      return 'Antigravity';
    case 'codex':
      return 'Codex';
    case 'claude':
      return 'Claude';
    case 'dsh':
      return 'DeepSeek';
    default:
      return id;
  }
}

class SessionRowTile extends StatelessWidget {
  const SessionRowTile({
    super.key,
    required this.session,
    required this.onTap,
    this.onLongPress,
    this.isStreaming = false,
    this.isPinned = false,
    this.selected = false,
    this.showProject = true,
    this.indent = 0,
  });

  final AgentSession session;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final bool isStreaming;
  final bool isPinned;
  final bool selected;
  final bool showProject;
  final double indent;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final running = session.running || isStreaming;
    final subtitleParts = <String>[
      if (showProject && session.projectName.isNotEmpty) session.projectName,
      providerShortLabel(session.providerId),
      if (!showProject && session.model.isNotEmpty) session.model,
    ];

    return Material(
      color: selected ? p.brandStart.withValues(alpha: 0.11) : Colors.transparent,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          padding: EdgeInsets.fromLTRB(14 + indent, 11, 14, 11),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  if (running) ...[
                    Container(
                      width: 7,
                      height: 7,
                      margin: const EdgeInsets.only(right: 8),
                      decoration: BoxDecoration(
                        color: p.brandStart,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ] else if (isPinned) ...[
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: Icon(Icons.push_pin_rounded, size: 13, color: p.textSecondary),
                    ),
                  ],
                  Expanded(
                    child: Text(
                      session.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: selected ? p.brandStart : p.textPrimary,
                        fontSize: 14.5,
                        fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                        height: 1.25,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    running ? '运行中' : formatRelativeTime(session.updatedAt),
                    style: TextStyle(
                      color: running ? p.brandStart : p.textSecondary,
                      fontSize: 11.5,
                      fontWeight: running ? FontWeight.w600 : FontWeight.w400,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      subtitleParts.join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: p.textSecondary, fontSize: 12),
                    ),
                  ),
                  if (session.artifactCount > 0) ...[
                    const SizedBox(width: 8),
                    Icon(Icons.attach_file_rounded, size: 12, color: p.textSecondary),
                    Text(
                      '${session.artifactCount}',
                      style: TextStyle(color: p.textSecondary, fontSize: 11),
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
