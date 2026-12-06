import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../models/bridge_models.dart';
import '../services/app_preferences.dart';
import '../services/local_preview_proxy.dart';
import '../services/native_bridge.dart';
import '../services/voice_service.dart';
import 'code_block_builder.dart';
import 'motion_widgets.dart';

class ChatBubble extends StatelessWidget {
  const ChatBubble({
    super.key,
    required this.message,
    this.isStreaming = false,
    this.onQuote,
    this.onRetry,
    this.onOpenLocalPreview,
  });

  final ChatMessage message;
  final bool isStreaming;
  final ValueChanged<String>? onQuote;
  final VoidCallback? onRetry;
  final ValueChanged<String>? onOpenLocalPreview;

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

    final Widget bodyContent = isUser || isError
        ? _buildPlainBody(context, p, display, isUser: isUser, isError: isError, userFg: userFg)
        : _buildAssistantBody(context, p, display);

    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * (isUser ? 0.84 : 0.94),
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
        child: bodyContent,
      ),
    );
  }

  Widget _buildPlainBody(
    BuildContext context,
    AppPalette p,
    String display, {
    required bool isUser,
    required bool isError,
    required Color userFg,
  }) {
    final textWidget = Text(
      display,
      style: TextStyle(
        color: isUser ? userFg : p.danger,
        fontSize: 13.5,
        height: 1.5,
      ),
    );
    final chipColor = isUser ? userFg.withValues(alpha: 0.68) : p.danger;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        isStreaming ? textWidget : SelectionArea(child: textWidget),
        if (!isStreaming && message.content.trim().isNotEmpty) ...[
          const SizedBox(height: 6),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _CopyActionChip(
                text: message.content,
                color: chipColor,
                doneColor: isUser ? userFg : p.onlineGreen,
              ),
              if (isError && onRetry != null) ...[
                const SizedBox(width: 10),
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
          ),
        ],
      ],
    );
  }

  Widget _buildAssistantBody(
    BuildContext context,
    AppPalette p,
    String display,
  ) {
    final isWaitingFirstToken = isStreaming && message.content.isEmpty;
    final usePlainText =
        (isStreaming && display.length > 12000) || display.length > 40000;
    final Widget content = isWaitingFirstToken
        ? Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ThinkingWaveDots(color: p.brandStart),
              const SizedBox(width: 9),
              Text(
                S.t('思考中...', 'Thinking...'),
                style: TextStyle(
                  color: p.textSecondary,
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          )
        : usePlainText
            ? Text(
                display,
                style: TextStyle(color: p.textPrimary, fontSize: 14, height: 1.55),
              )
            : MarkdownBody(
            data: display,
            selectable: false,
            softLineBreak: true,
            builders: {
              'pre': CodeBlockBuilder(
                p,
                onQuote: onQuote,
                insideSelectionArea: true,
              ),
            },
            imageBuilder: (uri, title, alt) => _buildSafeMarkdownImage(p, uri, alt),
            onTapLink: (text, href, _) => _handleLinkTap(context, href ?? text),
            styleSheet: buildAppMarkdownStyle(p),
          );

    final localTargets = (!isStreaming && onOpenLocalPreview != null)
        ? LocalhostPreviewTarget.extractFromText(message.content)
        : const <LocalhostPreviewTarget>[];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        isStreaming ? content : SelectionArea(child: content),
        if (!isStreaming && message.content.trim().isNotEmpty) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 10,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _CopyActionChip(
                text: message.content,
                color: p.textSecondary,
                doneColor: p.onlineGreen,
              ),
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
              if (onQuote != null)
                _QuickActionChip(
                  icon: LucideIcons.quote,
                  label: S.t('引用', 'Quote'),
                  color: p.textSecondary,
                  onTap: _quoteText,
                ),
              for (final lt in localTargets)
                _QuickActionChip(
                  icon: LucideIcons.globe,
                  label: S.t('预览 :${lt.port}', 'Preview :${lt.port}'),
                  color: p.brandStart,
                  onTap: () {
                    AppPreferences.instance.hapticLight();
                    onOpenLocalPreview!(lt.rawUrl);
                  },
                ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildSafeMarkdownImage(AppPalette p, Uri uri, String? alt) {
    final label = (alt != null && alt.trim().isNotEmpty) ? alt.trim() : uri.toString();
    final isHttp = uri.scheme == 'http' || uri.scheme == 'https';
    if (!isHttp) {
      return SelectionContainer.disabled(
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 4),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: p.surfaceElevated,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: p.border),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.image_outlined, size: 15, color: p.textSecondary),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: p.textSecondary, fontSize: 12),
                ),
              ),
            ],
          ),
        ),
      );
    }
    return SelectionContainer.disabled(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: Image.network(
          uri.toString(),
          fit: BoxFit.contain,
          errorBuilder: (_, _, _) => Text(
            '[$label]',
            style: TextStyle(color: p.textSecondary, fontSize: 12),
          ),
        ),
      ),
    );
  }

  Future<void> _handleLinkTap(BuildContext context, String raw) async {
    final link = raw.trim();
    if (link.isEmpty) return;
    if (onOpenLocalPreview != null && LocalhostPreviewTarget.tryParse(link) != null) {
      AppPreferences.instance.hapticLight();
      onOpenLocalPreview!(link);
      return;
    }
    AppPreferences.instance.hapticSelection();
    await Clipboard.setData(ClipboardData(text: link));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 2),
          content: Text(S.t('已复制链接：$link', 'Copied link: $link')),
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

  void _quoteText() {
    HapticFeedback.selectionClick();
    final snippet = message.content.trim().split('\n').take(3).join('\n');
    onQuote?.call('> $snippet\n\n');
  }
}

class _CopyActionChip extends StatefulWidget {
  const _CopyActionChip({
    required this.text,
    required this.color,
    required this.doneColor,
  });

  final String text;
  final Color color;
  final Color doneColor;

  @override
  State<_CopyActionChip> createState() => _CopyActionChipState();
}

class _CopyActionChipState extends State<_CopyActionChip> {
  bool _copied = false;

  Future<void> _onTap() async {
    AppPreferences.instance.hapticSelection();
    await Clipboard.setData(ClipboardData(text: widget.text));
    if (!mounted) return;
    setState(() => _copied = true);
    Future.delayed(const Duration(milliseconds: 1800), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final fg = _copied ? widget.doneColor : widget.color;
    return InkWell(
      onTap: _onTap,
      borderRadius: BorderRadius.circular(6),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 180),
          transitionBuilder: (child, anim) => FadeTransition(
            opacity: anim,
            child: ScaleTransition(
              scale: Tween<double>(begin: 0.9, end: 1.0).animate(anim),
              child: child,
            ),
          ),
          child: Row(
            key: ValueKey(_copied),
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                _copied ? Icons.check_rounded : LucideIcons.copy,
                size: 12.5,
                color: fg,
              ),
              const SizedBox(width: 4),
              Text(
                _copied ? S.t('已复制', 'Copied') : S.t('复制', 'Copy'),
                style: TextStyle(
                  color: fg,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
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

MarkdownStyleSheet? _darkMdStyle;
MarkdownStyleSheet? _lightMdStyle;

MarkdownStyleSheet buildAppMarkdownStyle(AppPalette p) {
  if (identical(p, AppPalette.dark) && _darkMdStyle != null) {
    return _darkMdStyle!;
  }
  if (identical(p, AppPalette.light) && _lightMdStyle != null) {
    return _lightMdStyle!;
  }
  final sheet = MarkdownStyleSheet(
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
    tableColumnWidth: const IntrinsicColumnWidth(),
    tableBorder: TableBorder.all(color: p.border, width: 0.8),
    tableCellsPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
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
  if (identical(p, AppPalette.dark)) {
    _darkMdStyle = sheet;
  } else if (identical(p, AppPalette.light)) {
    _lightMdStyle = sheet;
  }
  return sheet;
}
