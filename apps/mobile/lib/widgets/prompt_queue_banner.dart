import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../services/session_stream_manager.dart';

class PromptQueueBanner extends StatefulWidget {
  const PromptQueueBanner({
    super.key,
    required this.queue,
    required this.dispatchBlocked,
    this.canControl = true,
    this.compactWhileTyping = false,
    required this.onRemove,
    required this.onClear,
    required this.onResumeSend,
  });

  final List<QueuedPrompt> queue;
  final bool dispatchBlocked;
  final bool canControl;
  final bool compactWhileTyping;
  final ValueChanged<String> onRemove;
  final VoidCallback onClear;
  final VoidCallback onResumeSend;

  @override
  State<PromptQueueBanner> createState() => _PromptQueueBannerState();
}

class _PromptQueueBannerState extends State<PromptQueueBanner> {
  bool _expanded = false;

  Future<void> _confirmClear() async {
    final clear = widget.onClear;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(S.t('移除排队任务？', 'Remove queued tasks?')),
        content: Text(
          S.t(
            '只移除此刻可操作的任务。未发送的图片也会移除。',
            'Remove the listed tasks you can manage, including any unsent photos.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(S.t('取消', 'Cancel')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(S.t('移除', 'Remove')),
          ),
        ],
      ),
    );
    if (accepted == true && mounted) clear();
  }

  @override
  Widget build(BuildContext context) {
    final queue = widget.queue;
    if (queue.isEmpty) return const SizedBox.shrink();
    final next = queue.where((q) => !q.id.startsWith('srv:') || !q.interrupted).firstOrNull;
    final p = context.palette;
    final expanded = _expanded && !widget.compactWhileTyping;
    final showClear = queue.any((q) => q.canRemove);
    final interrupted = queue.where((q) => q.interrupted).length;
    final label = S.t('队列 ${queue.length}', 'Queued ${queue.length}');
    final resume =
        !widget.dispatchBlocked &&
        next != null &&
        (!next.id.startsWith('srv:') || (widget.canControl && next.canRemove));
    return Material(
      color: p.surfaceElevated,
      borderRadius: BorderRadius.circular(12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: InkWell(
                  key: const Key('queue-toggle'),
                  borderRadius: BorderRadius.circular(12),
                  onTap: () {
                    if (widget.compactWhileTyping) {
                      FocusScope.of(context).unfocus();
                      setState(() => _expanded = true);
                    } else {
                      setState(() => _expanded = !_expanded);
                    }
                  },
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 48),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Row(
                        children: [
                          Icon(LucideIcons.listOrdered, size: 16, color: p.textSecondary),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              interrupted == 0
                                  ? label
                                  : S.t(
                                      '$label · $interrupted 条需核对',
                                      '$label · Check $interrupted',
                                    ),
                              style: TextStyle(fontSize: 13, color: p.textPrimary),
                            ),
                          ),
                          Icon(
                            expanded ? Icons.expand_less : Icons.expand_more,
                            size: 18,
                            color: p.textSecondary,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              if (resume)
                TextButton(
                  onPressed: widget.onResumeSend,
                  child: Text(next.interrupted ? S.t('手动重试', 'Retry') : S.t('立即发送', 'Send now')),
                ),
            ],
          ),
          if (expanded) ...[
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: (MediaQuery.sizeOf(context).height * .22).clamp(96, 220).toDouble(),
              ),
              child: ListView.builder(
                shrinkWrap: true,
                primary: false,
                itemCount: queue.length + (showClear ? 1 : 0),
                itemBuilder: (_, index) {
                  if (index == queue.length) {
                    // The bulk action belongs at the end of the scrollable list.
                    return Align(
                      alignment: Alignment.centerRight,
                      child: TextButton(
                        onPressed: _confirmClear,
                        child: Text(widget.canControl ? S.t('清空', 'Clear') : S.t('清除我的', 'Clear mine')),
                      ),
                    );
                  }
                  final item = queue[index];
                  return ListTile(
                    key: ValueKey(item.id),
                    contentPadding: const EdgeInsets.only(left: 12, right: 4),
                    title: Text(
                      item.preview,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 14, color: p.textPrimary),
                    ),
                    subtitle: item.interrupted
                        ? Text(
                            item.wasRunning
                                ? S.t('运行中断，请先核对结果', 'Interrupted. Check the result first.')
                                : S.t('未发送', 'Unsent'),
                            style: TextStyle(color: p.danger, fontSize: 13),
                          )
                        : null,
                    trailing: item.canRemove
                        ? IconButton(
                            tooltip: S.t('移除', 'Remove'),
                            icon: const Icon(Icons.close_rounded, size: 18),
                            onPressed: () => widget.onRemove(item.id),
                          )
                        : null,
                  );
                },
              ),
            ),
          ],
        ],
      ),
    );
  }
}
