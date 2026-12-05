import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../services/app_preferences.dart';
import '../services/session_stream_manager.dart';
import 'motion_widgets.dart';

class ToolTraceCard extends StatefulWidget {
  const ToolTraceCard({
    super.key,
    required this.steps,
    this.thought = '',
    this.running = false,
  });

  final List<ToolTraceStep> steps;
  final String thought;
  final bool running;

  @override
  State<ToolTraceCard> createState() => _ToolTraceCardState();
}

class _ToolTraceCardState extends State<ToolTraceCard> {
  bool _expanded = false;

  IconData _iconForTool(String name) {
    final lower = name.toLowerCase();
    if (lower.contains('cmd') ||
        lower.contains('shell') ||
        lower.contains('exec') ||
        lower.contains('bash') ||
        lower.contains('command') ||
        lower.contains('terminal')) {
      return LucideIcons.terminal;
    }
    if (lower.contains('edit') ||
        lower.contains('write') ||
        lower.contains('patch') ||
        lower.contains('replace')) {
      return LucideIcons.filePenLine;
    }
    if (lower.contains('read') ||
        lower.contains('view') ||
        lower.contains('file') ||
        lower.contains('cat')) {
      return LucideIcons.fileCode2;
    }
    if (lower.contains('search') ||
        lower.contains('grep') ||
        lower.contains('find') ||
        lower.contains('glob')) {
      return LucideIcons.search;
    }
    return LucideIcons.wrench;
  }

  String _summaryText() {
    final hasThought = widget.thought.trim().isNotEmpty;
    final n = widget.steps.length;
    if (widget.running) {
      if (n > 0) {
        final last = widget.steps.last.toolName;
        return hasThought
            ? S.t('思考中 · 正在执行 $last（$n 步）', 'Thinking · Running $last ($n)')
            : S.t('正在执行 $last（已 $n 步）', 'Running $last ($n steps)');
      }
      return S.t('正在深度思考推理...', 'Thinking & reasoning...');
    }
    if (hasThought && n > 0) {
      return S.t('已思考推理 · $n 步工具调用', 'Reasoned · $n tool calls');
    }
    if (hasThought) {
      return S.t('已思考推理（点击展开）', 'Thought process (tap to expand)');
    }
    return S.t('已执行 $n 步工具调用', '$n tool calls completed');
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final hasThought = widget.thought.trim().isNotEmpty;
    final summary = _summaryText();

    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Container(
        decoration: BoxDecoration(
          color: p.surfaceElevated.withValues(alpha: 0.72),
          borderRadius: BorderRadius.circular(11),
          border: Border.all(
            color: widget.running
                ? p.brandStart.withValues(alpha: 0.45)
                : p.border.withValues(alpha: 0.7),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            InkWell(
              borderRadius: BorderRadius.circular(11),
              onTap: () => setState(() => _expanded = !_expanded),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7.5),
                child: Row(
                  children: [
                    if (widget.running)
                      PulsingDot(color: p.brandStart, size: 6)
                    else
                      Icon(
                        hasThought && widget.steps.isEmpty
                            ? LucideIcons.brain
                            : LucideIcons.terminal,
                        size: 14,
                        color: p.textSecondary,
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
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    AnimatedRotation(
                      turns: _expanded ? 0.5 : 0.0,
                      duration: const Duration(milliseconds: 200),
                      curve: Curves.easeOutCubic,
                      child: Icon(
                        Icons.keyboard_arrow_down_rounded,
                        size: 16,
                        color: p.textSecondary,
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
                  ? _buildExpandedBody(p, hasThought)
                  : const SizedBox.shrink(),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildExpandedBody(AppPalette p, bool hasThought) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Divider(height: 1, color: p.border.withValues(alpha: 0.6)),
        Padding(
          padding: const EdgeInsets.fromLTRB(11, 8, 11, 9),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (hasThought) _buildThoughtBlock(p),
              if (hasThought && widget.steps.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 7),
                  child: Divider(height: 1, color: p.border.withValues(alpha: 0.5)),
                ),
              for (var i = 0; i < widget.steps.length; i++) _buildStepRow(p, i),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildThoughtBlock(AppPalette p) {
    final text = widget.thought.trim();
    return Container(
      padding: const EdgeInsets.fromLTRB(9, 7, 9, 8),
      decoration: BoxDecoration(
        color: p.surface.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: p.border.withValues(alpha: 0.55)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(LucideIcons.sparkles, size: 12, color: p.brandStart),
              const SizedBox(width: 5),
              Text(
                S.t('思考过程', 'Reasoning'),
                style: TextStyle(
                  color: p.textSecondary,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: () {
                  AppPreferences.instance.hapticLight();
                  Clipboard.setData(ClipboardData(text: text));
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                  child: Icon(LucideIcons.copy, size: 12, color: p.textSecondary),
                ),
              ),
            ],
          ),
          const SizedBox(height: 5),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 160),
            child: SingleChildScrollView(
              child: SelectableText(
                text,
                style: TextStyle(
                  color: p.textSecondary,
                  fontSize: 11.5,
                  height: 1.45,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStepRow(AppPalette p, int i) {
    final step = widget.steps[i];
    final full = step.detail.isNotEmpty
        ? '${step.toolName}: ${step.detail}'
        : step.toolName;
    return Padding(
      padding: EdgeInsets.only(bottom: i == widget.steps.length - 1 ? 0 : 6),
      child: InkWell(
        borderRadius: BorderRadius.circular(6),
        onLongPress: () {
          AppPreferences.instance.hapticLight();
          Clipboard.setData(ClipboardData(text: full));
        },
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Icon(_iconForTool(step.toolName), size: 12.5, color: p.brandStart),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                full,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: p.textPrimary.withValues(alpha: 0.88),
                  fontSize: 11.5,
                  fontFamily: AppTheme.monoFamily,
                  fontFamilyFallback: AppTheme.fontFallback,
                  height: 1.38,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
