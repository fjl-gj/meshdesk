import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../services/session_stream_manager.dart';

class PromptQueueBanner extends StatelessWidget {
  const PromptQueueBanner({
    super.key,
    required this.queue,
    required this.streaming,
    this.canControl = true,
    required this.onRemove,
    required this.onClear,
    required this.onResumeSend,
  });

  final List<QueuedPrompt> queue;
  final bool streaming;
  final bool canControl;
  final ValueChanged<String> onRemove;
  final VoidCallback onClear;
  final VoidCallback onResumeSend;

  @override
  Widget build(BuildContext context) {
    if (queue.isEmpty) return const SizedBox.shrink();
    final next = queue.where((q) => !q.id.startsWith('srv:') || !q.interrupted).firstOrNull;
    final p = context.palette;
    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.fromLTRB(10, 8, 8, 8),
      decoration: BoxDecoration(
        color: p.surfaceElevated,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: p.brandStart.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(LucideIcons.listOrdered, size: 13.5, color: p.brandStart),
              const SizedBox(width: 6),
              Text(
                S.t(
                  '待发送队列 (${queue.length})',
                  'Queued (${queue.length})',
                ),
                style: TextStyle(
                  color: p.brandStart,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              if (!streaming && next != null && (!next.id.startsWith('srv:') || canControl))
                InkWell(
                  borderRadius: BorderRadius.circular(6),
                  onTap: onResumeSend,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    child: Text(
                      next.interrupted ? S.t('手动重试', 'Retry') : S.t('立即发送', 'Send now'),
                      style: TextStyle(
                        color: p.brandStart,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              if (queue.any((q) => q.canRemove)) InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: onClear,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  child: Text(
                    canControl ? S.t('清空', 'Clear') : S.t('清除我的', 'Clear mine'),
                    style: TextStyle(color: p.textSecondary, fontSize: 11.5),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 5),
          for (var i = 0; i < queue.length; i++)
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Row(
                children: [
                  Text(
                    '${i + 1}.',
                    style: TextStyle(
                      color: p.textSecondary,
                      fontSize: 11.5,
                      fontFamily: AppTheme.monoFamily,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      queue[i].interrupted
                          ? '${queue[i].wasRunning ? S.t("已中断，请核对", "Interrupted, check first") : S.t("未发送", "Unsent")} · ${queue[i].preview}'
                          : queue[i].preview,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: p.textPrimary, fontSize: 12),
                    ),
                  ),
                  if (queue[i].canRemove) InkWell(
                    borderRadius: BorderRadius.circular(999),
                    onTap: () => onRemove(queue[i].id),
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Icon(Icons.close_rounded, size: 15, color: p.textSecondary),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
