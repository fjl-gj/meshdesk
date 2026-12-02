import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:material_ui/material_ui.dart';
import '../app_theme.dart';
import '../models/bridge_models.dart';
import 'code_block_builder.dart';

class ChatBubble extends StatelessWidget {
  const ChatBubble({
    super.key,
    required this.message,
    this.isStreaming = false,
    this.onQuote,
  });

  final ChatMessage message;
  final bool isStreaming;
  final ValueChanged<String>? onQuote;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final isUser = message.role == 'user';
    final isError = message.role == 'error';
    final display = isStreaming && message.content.isEmpty
        ? '思考中...'
        : isStreaming
            ? '${message.content} ▍'
            : message.content;

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final userBg = isDark ? const Color(0xFFFAFAFA) : const Color(0xFF18181B);
    final userFg = isDark ? const Color(0xFF09090B) : const Color(0xFFFAFAFA);

    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: GestureDetector(
        onLongPress: () => _showActions(context, p),
        child: Container(
          constraints: BoxConstraints(
            maxWidth: MediaQuery.of(context).size.width * (isUser ? 0.82 : 0.94),
          ),
          margin: const EdgeInsets.only(bottom: 11),
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
          decoration: BoxDecoration(
            color: isUser
                ? userBg
                : isError
                    ? p.danger.withValues(alpha: 0.12)
                    : p.surface,
            borderRadius: BorderRadius.only(
              topLeft: const Radius.circular(14),
              topRight: const Radius.circular(14),
              bottomLeft: Radius.circular(isUser ? 14 : 4),
              bottomRight: Radius.circular(isUser ? 4 : 14),
            ),
            border: isUser
                ? null
                : Border.all(
                    color: isError ? p.danger.withValues(alpha: 0.45) : p.border,
                  ),
          ),
          child: isUser || isError
              ? SelectableText(
                  display,
                  style: TextStyle(
                    color: isUser ? userFg : p.danger,
                    fontSize: 13.5,
                    height: 1.5,
                  ),
                )
              : MarkdownBody(
                  data: display,
                  selectable: true,
                  builders: {'pre': CodeBlockBuilder(p)},
                  styleSheet: buildAppMarkdownStyle(p),
                ),
        ),
      ),
    );
  }

  void _showActions(BuildContext context, AppPalette p) {
    HapticFeedback.selectionClick();
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: p.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: Icon(Icons.copy_rounded, color: p.textPrimary),
              title: Text('复制全文', style: TextStyle(color: p.textPrimary)),
              onTap: () async {
                Navigator.pop(ctx);
                await Clipboard.setData(ClipboardData(text: message.content));
                if (!context.mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('已复制消息内容')),
                );
              },
            ),
            if (onQuote != null && message.content.trim().isNotEmpty)
              ListTile(
                leading: Icon(Icons.format_quote_rounded, color: p.brandStart),
                title: Text('引用追问', style: TextStyle(color: p.textPrimary)),
                onTap: () {
                  Navigator.pop(ctx);
                  final snippet = message.content.trim().split('\n').take(3).join('\n');
                  onQuote!('> $snippet\n\n');
                },
              ),
          ],
        ),
      ),
    );
  }
}

MarkdownStyleSheet buildAppMarkdownStyle(AppPalette p) {
  return MarkdownStyleSheet(
    p: TextStyle(color: p.textPrimary, fontSize: 14, height: 1.55),
    h1: TextStyle(color: p.textPrimary, fontSize: 18, fontWeight: FontWeight.w800),
    h2: TextStyle(color: p.textPrimary, fontSize: 16, fontWeight: FontWeight.w700),
    h3: TextStyle(color: p.textPrimary, fontSize: 15, fontWeight: FontWeight.w700),
    strong: TextStyle(color: p.textPrimary, fontWeight: FontWeight.w700),
    listBullet: TextStyle(color: p.brandStart, fontSize: 14),
    blockquote: TextStyle(color: p.textSecondary, fontSize: 13),
    blockquoteDecoration: BoxDecoration(
      color: p.surfaceElevated,
      borderRadius: BorderRadius.circular(8),
      border: Border(left: BorderSide(color: p.brandStart, width: 3)),
    ),
    code: TextStyle(
      color: p.textPrimary,
      backgroundColor: p.surfaceElevated,
      fontFamily: AppTheme.monoFamily,
      fontFamilyFallback: AppTheme.fontFallback,
      fontSize: 12,
    ),
    codeblockDecoration: BoxDecoration(
      color: p.bg,
      borderRadius: BorderRadius.circular(10),
      border: Border.all(color: p.border),
    ),
    codeblockPadding: const EdgeInsets.all(12),
  );
}
