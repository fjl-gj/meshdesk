import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../screens/fullscreen_code_screen.dart';

class CodeBlockBuilder extends MarkdownElementBuilder {
  CodeBlockBuilder(this.palette, {this.onQuote});
  final AppPalette palette;
  final ValueChanged<String>? onQuote;

  @override
  Widget? visitElementAfter(md.Element element, TextStyle? preferredStyle) {
    String lang = '';
    String code = element.textContent;
    if (element.children != null && element.children!.isNotEmpty) {
      final first = element.children!.first;
      if (first is md.Element && first.tag == 'code') {
        code = first.textContent;
        final cls = first.attributes['class'] ?? '';
        if (cls.startsWith('language-')) {
          lang = cls.substring('language-'.length);
        }
      }
    }
    code = code.replaceAll(RegExp(r'\n+$'), '');
    return _CopyableCodeCard(code: code, lang: lang, p: palette, onQuote: onQuote);
  }
}

class _CopyableCodeCard extends StatefulWidget {
  const _CopyableCodeCard({
    required this.code,
    required this.lang,
    required this.p,
    this.onQuote,
  });

  final String code;
  final String lang;
  final AppPalette p;
  final ValueChanged<String>? onQuote;

  @override
  State<_CopyableCodeCard> createState() => _CopyableCodeCardState();
}

class _CopyableCodeCardState extends State<_CopyableCodeCard> {
  bool _copied = false;

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.code));
    HapticFeedback.selectionClick();
    if (!mounted) return;
    setState(() => _copied = true);
    Future.delayed(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.p;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      decoration: BoxDecoration(
        color: p.bg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: p.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: p.surfaceElevated,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(9)),
              border: Border(bottom: BorderSide(color: p.border)),
            ),
            child: Row(
              children: [
                Text(
                  widget.lang.isEmpty ? 'code' : widget.lang,
                  style: TextStyle(
                    color: p.textSecondary,
                    fontSize: 11,
                    fontFamily: AppTheme.monoFamily,
                    fontFamilyFallback: AppTheme.fontFallback,
                  ),
                ),
                const Spacer(),
                InkWell(
                  onTap: () {
                    HapticFeedback.selectionClick();
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => FullscreenCodeScreen(
                          title: widget.lang.isEmpty ? 'code' : widget.lang,
                          content: widget.code,
                          onQuoteToChat: widget.onQuote == null
                              ? null
                              : (raw) {
                                  final snippet = raw.length > 420
                                      ? '${raw.substring(0, 420)}\n...'
                                      : raw;
                                  widget.onQuote!(
                                    '```${widget.lang}\n$snippet\n```\n',
                                  );
                                },
                        ),
                      ),
                    );
                  },
                  borderRadius: BorderRadius.circular(6),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(LucideIcons.maximize2, size: 12.5, color: p.textSecondary),
                        const SizedBox(width: 3),
                        Text(
                          S.t('全屏', 'Full'),
                          style: TextStyle(color: p.textSecondary, fontSize: 11),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                InkWell(
                  onTap: _copy,
                  borderRadius: BorderRadius.circular(6),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          _copied ? Icons.check_rounded : Icons.copy_rounded,
                          size: 13,
                          color: _copied ? p.onlineGreen : p.textSecondary,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          _copied ? '已复制' : '复制',
                          style: TextStyle(
                            color: _copied ? p.onlineGreen : p.textSecondary,
                            fontSize: 11,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.all(11),
            child: SelectableText(
              widget.code,
              style: TextStyle(
                color: p.textPrimary,
                fontFamily: AppTheme.monoFamily,
                fontFamilyFallback: AppTheme.fontFallback,
                fontSize: 12.5,
                height: 1.45,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
