import 'package:material_ui/material_ui.dart';
import '../app_theme.dart';
import '../services/session_stream_manager.dart';

class ToolTraceCard extends StatefulWidget {
  const ToolTraceCard({
    super.key,
    required this.steps,
    this.running = false,
  });

  final List<ToolTraceStep> steps;
  final bool running;

  @override
  State<ToolTraceCard> createState() => _ToolTraceCardState();
}

class _ToolTraceCardState extends State<ToolTraceCard> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final last = widget.steps.last;
    final summary = widget.running
        ? '正在执行 ${last.toolName}（已 ${widget.steps.length} 步）'
        : '已执行 ${widget.steps.length} 步工具调用';

    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Container(
        decoration: BoxDecoration(
          color: p.surfaceElevated.withValues(alpha: 0.7),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: p.border.withValues(alpha: 0.7)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: () => setState(() => _expanded = !_expanded),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
                child: Row(
                  children: [
                    Icon(
                      Icons.terminal_rounded,
                      size: 14,
                      color: widget.running ? p.brandStart : p.textSecondary,
                    ),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Text(
                        summary,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: widget.running ? p.brandStart : p.textSecondary,
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                    Icon(
                      _expanded
                          ? Icons.keyboard_arrow_up_rounded
                          : Icons.keyboard_arrow_down_rounded,
                      size: 16,
                      color: p.textSecondary,
                    ),
                  ],
                ),
              ),
            ),
            if (_expanded) ...[
              Divider(height: 1, color: p.border.withValues(alpha: 0.6)),
              Padding(
                padding: const EdgeInsets.fromLTRB(11, 7, 11, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (var i = 0; i < widget.steps.length; i++)
                      Padding(
                        padding: EdgeInsets.only(bottom: i == widget.steps.length - 1 ? 0 : 5),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${i + 1}. ',
                              style: TextStyle(
                                color: p.textSecondary,
                                fontSize: 11.5,
                                fontFamily: AppTheme.monoFamily,
                                fontFamilyFallback: AppTheme.fontFallback,
                              ),
                            ),
                            Expanded(
                              child: Text(
                                widget.steps[i].detail.isNotEmpty
                                    ? '${widget.steps[i].toolName}: ${widget.steps[i].detail}'
                                    : widget.steps[i].toolName,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: p.textPrimary.withValues(alpha: 0.85),
                                  fontSize: 11.5,
                                  fontFamily: AppTheme.monoFamily,
                                  fontFamilyFallback: AppTheme.fontFallback,
                                  height: 1.35,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
