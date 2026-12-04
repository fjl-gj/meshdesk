import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../models/bridge_models.dart';
import '../services/app_preferences.dart';
import '../services/native_bridge.dart';
import '../services/voice_service.dart';
import 'code_block_builder.dart';

class ChatBubble extends StatelessWidget {
  const ChatBubble({
    super.key,
    required this.message,
    this.isStreaming = false,
    this.onQuote,
    this.onRetry,
  });

  final ChatMessage message;
  final bool isStreaming;
  final ValueChanged<String>? onQuote;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final isUser = message.role == 'user';
    final isError = message.role == 'error';
    final display = isStreaming && message.content.isEmpty
        ? S.t('思考中...', 'Thinking...')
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
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SelectableText(
                      display,
                      style: TextStyle(
                        color: isUser ? userFg : p.danger,
                        fontSize: 13.5,
                        height: 1.5,
                      ),
                    ),
                    if (isError && onRetry != null) ...[
                      const SizedBox(height: 8),
                      _QuickActionChip(
                        icon: LucideIcons.rotateCcw,
                        label: S.t('重试', 'Retry'),
                        color: p.danger,
                        onTap: () {
                          AppPreferences.instance.hapticSelection();
                          onRetry!();
                        },
                      ),
                    ],
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    MarkdownBody(
                      data: display,
                      selectable: true,
                      builders: {'pre': CodeBlockBuilder(p, onQuote: onQuote)},
                      styleSheet: buildAppMarkdownStyle(p),
                    ),
                    if (!isStreaming && message.content.trim().isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _QuickActionChip(
                            icon: LucideIcons.copy,
                            label: S.t('复制', 'Copy'),
                            color: p.textSecondary,
                            onTap: () => _copyAll(context),
                          ),
                          const SizedBox(width: 10),
                          ListenableBuilder(
                            listenable: VoiceService.instance,
                            builder: (_, _) {
                              final speaking = VoiceService.instance.speakingMessageId == message.id;
                              return _QuickActionChip(
                                icon: speaking ? LucideIcons.square : LucideIcons.volume2,
                                label: speaking ? S.t('停止', 'Stop') : S.t('朗读', 'Speak'),
                                color: speaking ? p.brandStart : p.textSecondary,
                                onTap: () => _speakMessage(context),
                              );
                            },
                          ),
                          if (onQuote != null) ...[
                            const SizedBox(width: 10),
                            _QuickActionChip(
                              icon: LucideIcons.quote,
                              label: S.t('引用', 'Quote'),
                              color: p.textSecondary,
                              onTap: _quoteText,
                            ),
                          ],
                        ],
                      ),
                    ],
                  ],
                ),
        ),
      ),
    );
  }

  Future<void> _speakMessage(BuildContext context) async {
    AppPreferences.instance.hapticSelection();
    final res = await VoiceService.instance.toggleSpeakMessage(
      message.id,
      message.content,
      maxChars: 260,
    );
    if (res == null || !context.mounted) return;
    if (!res.ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(res.error.isNotEmpty
              ? res.error
              : S.t('语音播报失败，请检查系统文字转语音设置', 'TTS playback failed')),
          action: SnackBarAction(
            label: S.t('去设置', 'Settings'),
            onPressed: () => NativeBridge.openTtsSettings(),
          ),
        ),
      );
    } else if (res.muted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(S.t('当前手机媒体音量为 0，请调大音量', 'Media volume is 0'))),
      );
    }
  }

  Future<void> _copyAll(BuildContext context) async {
    AppPreferences.instance.hapticSelection();
    await Clipboard.setData(ClipboardData(text: message.content));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(S.t('已复制消息内容', 'Copied to clipboard'))),
    );
  }

  void _quoteText() {
    HapticFeedback.selectionClick();
    final snippet = message.content.trim().split('\n').take(3).join('\n');
    onQuote?.call('> $snippet\n\n');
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

class _QuickActionChip extends StatelessWidget {
  const _QuickActionChip({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 12.5, color: color),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                color: color,
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
              ),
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
