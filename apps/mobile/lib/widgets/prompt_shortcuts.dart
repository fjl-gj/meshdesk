import 'package:material_ui/material_ui.dart';

import 'package:shadcn_ui/shadcn_ui.dart' show LucideIcons;

import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../services/prompt_template_store.dart';

/// Only an explicit quote action folds text. Persisted, pasted and recovered
/// Markdown stays editable as-is. Storage and delivery always use [draftText].
class PromptController extends TextEditingController {
  String _quote = '';
  String get quote => _quote;
  String get draftText => _quote + text;

  void quoteReply(String prefix) {
    // Retain existing text if a second quote is requested.
    final body = draftText;
    _quote = prefix;
    _moveToEnd(body);
  }

  void removeQuote() {
    _quote = '';
    notifyListeners();
  }

  void restore(String raw) {
    _quote = '';
    _moveToEnd(raw);
  }

  void _moveToEnd(String body) {
    final next = TextEditingValue(
      text: body,
      selection: TextSelection.collapsed(offset: body.length),
    );
    if (next == value) {
      notifyListeners();
    } else {
      value = next;
    }
  }

  @override
  void clear() => restore('');
}

class ReplyPreview extends StatelessWidget {
  const ReplyPreview(this.controller, {super.key});
  final PromptController controller;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final quote = controller.quote;
        if (quote.isEmpty) return const SizedBox.shrink();
        return Row(
          children: [
            Expanded(
              child: TextButton(
                key: const ValueKey('edit_quote'),
                style: TextButton.styleFrom(
                  foregroundColor: p.brandStart,
                  backgroundColor: p.lavender,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                onPressed: () => controller.restore(controller.draftText),
                child: Row(
                  children: [
                    const Icon(Icons.format_quote_rounded, size: 18),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        quote.replaceFirst(RegExp(r'^> '), '').trim(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: p.textPrimary, fontSize: 13),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            IconButton(
              key: const ValueKey('remove_quote'),
              tooltip: S.t('取消引用', 'Remove quote'),
              onPressed: controller.removeQuote,
              icon: const Icon(Icons.close, size: 18),
            ),
          ],
        );
      },
    );
  }
}

/// These controls always insert into the editable draft. Only the full
/// template sheet handles a template's explicit auto-send preference.
class PromptShortcuts extends StatelessWidget {
  const PromptShortcuts({super.key, required this.onInsert});
  final ValueChanged<String> onInsert;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return ListenableBuilder(
      listenable: PromptTemplateStore.instance,
      builder: (context, _) {
        final items = PromptTemplateStore.instance.templates;
        final defaults = defaultPromptTemplates();
        final standard =
            items.length == defaults.length && items.indexed.every((e) => e.$2.id == defaults[e.$1].id);
        final visible = standard ? [items[0], items[2], items[3]] : items.take(3);
        if (items.isEmpty) return const SizedBox.shrink();
        return LayoutBuilder(
          builder: (context, box) {
            final roomy =
                box.maxWidth >= 350 && MediaQuery.textScalerOf(context).scale(13) <= 14 && !S.isEn;
            Widget button(PromptTemplate t) {
              final (icon, color) = switch (t.id) {
                'tpl_continue' => (Icons.play_arrow_rounded, p.brandStart),
                'tpl_tests' => (Icons.science_outlined, p.onlineGreen),
                'tpl_summary' => (Icons.description_outlined, p.blue),
                _ => (Icons.bolt_rounded, p.amber),
              };
              return TextButton(
                key: ValueKey(('insert_prompt', t.id)),
                style: TextButton.styleFrom(
                  backgroundColor: p.isDark ? p.surface : p.bg,
                  foregroundColor: p.textSecondary,
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 6),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                    side: BorderSide(color: p.border),
                  ),
                  minimumSize: const Size(48, 34),
                  tapTargetSize: MaterialTapTargetSize.padded,
                ),
                onPressed: () => onInsert(t.prompt),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon, color: color, size: 16),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        t.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        semanticsLabel: S.t('插入草稿 ${t.title}', 'Insert draft ${t.title}'),
                        style: TextStyle(
                          color: p.textSecondary,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
              );
            }

            final children = <Widget>[
              for (final (i, t) in visible.indexed) ...[
                if (i > 0) const SizedBox(width: 7),
                if (roomy)
                  Expanded(child: button(t))
                else
                  ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: box.maxWidth * .74),
                    child: button(t),
                  ),
              ],
            ];
            if (roomy) return Row(children: children);
            return SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(children: children),
            );
          },
        );
      },
    );
  }
}

class TemplateMenuButton extends StatelessWidget {
  const TemplateMenuButton({super.key, required this.compact, required this.onPressed});

  final bool compact;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final label = S.t('指令模板', 'Templates');
    final iconOnly =
        compact ||
        MediaQuery.textScalerOf(context).scale(13) > 16 ||
        MediaQuery.sizeOf(context).width < 340;
    final button = Tooltip(
      message: label,
      child: TextButton(
        key: const ValueKey('open_templates'),
        style: TextButton.styleFrom(
          foregroundColor: p.brandStart,
          minimumSize: const Size(48, 36),
          padding: const EdgeInsets.symmetric(horizontal: 9),
          backgroundColor: p.surfaceElevated,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
        onPressed: onPressed,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(LucideIcons.sparkles, size: 17),
            if (!iconOnly) ...[
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: p.textPrimary, fontSize: 12.5),
                ),
              ),
              const Icon(Icons.expand_more, size: 16),
            ],
          ],
        ),
      ),
    );
    // In compact mode the model picker owns the remaining toolbar width.
    return compact
        ? button
        : Expanded(
            child: Align(alignment: Alignment.centerLeft, child: button),
          );
  }
}

class PromptSurface extends StatelessWidget {
  const PromptSurface({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(24),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: p.isDark
              ? const [Color(0xff9681fb), Color(0xff463a70), Color(0xff37374c), Color(0xff4d9f9b)]
              : const [Color(0xffa187ff), Color(0xffcac2fb), Color(0xffd4dbff), Color(0xff82cacd)],
        ),
        boxShadow: [
          BoxShadow(
            color: p.brandStart.withValues(alpha: .07),
            blurRadius: 16,
            spreadRadius: 2,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.all(1.4),
        child: Material(
          color: p.surface,
          borderRadius: BorderRadius.circular(23),
          child: Padding(padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5), child: child),
        ),
      ),
    );
  }
}
