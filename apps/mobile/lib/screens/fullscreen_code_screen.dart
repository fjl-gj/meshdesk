import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../widgets/git_diff_viewer.dart';

class FullscreenCodeScreen extends StatefulWidget {
  const FullscreenCodeScreen({
    super.key,
    required this.title,
    required this.content,
    this.isDiff = false,
    this.truncated = false,
    this.onQuoteToChat,
  });

  final String title;
  final String content;
  final bool isDiff;
  final bool truncated;
  final ValueChanged<String>? onQuoteToChat;

  @override
  State<FullscreenCodeScreen> createState() => _FullscreenCodeScreenState();
}

class _FullscreenCodeScreenState extends State<FullscreenCodeScreen> {
  bool _landscape = false;
  double _fontSize = 12.5;

  @override
  void dispose() {
    if (_landscape) {
      SystemChrome.setPreferredOrientations(const []);
    }
    super.dispose();
  }

  Future<void> _toggleLandscape() async {
    HapticFeedback.selectionClick();
    final next = !_landscape;
    setState(() => _landscape = next);
    await SystemChrome.setPreferredOrientations(
      next
          ? const [
              DeviceOrientation.landscapeLeft,
              DeviceOrientation.landscapeRight,
            ]
          : const [],
    );
  }

  Future<void> _copyAll() async {
    await Clipboard.setData(ClipboardData(text: widget.content));
    HapticFeedback.selectionClick();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        duration: const Duration(milliseconds: 1400),
        content: Text(S.t('已复制全部内容', 'Copied to clipboard')),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Scaffold(
      backgroundColor: p.bg,
      appBar: AppBar(
        titleSpacing: 0,
        title: Text(
          widget.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 13.5,
            fontFamily: AppTheme.monoFamily,
            fontWeight: FontWeight.w600,
          ),
        ),
        actions: [
          if (!widget.isDiff) ...[
            IconButton(
              tooltip: S.t('缩小字号', 'Decrease font'),
              onPressed: () => setState(() => _fontSize = (_fontSize - 1).clamp(10.0, 20.0)),
              icon: const Icon(LucideIcons.minus, size: 17),
            ),
            IconButton(
              tooltip: S.t('放大字号', 'Increase font'),
              onPressed: () => setState(() => _fontSize = (_fontSize + 1).clamp(10.0, 20.0)),
              icon: const Icon(LucideIcons.plus, size: 17),
            ),
          ],
          IconButton(
            tooltip: _landscape ? S.t('恢复竖屏', 'Portrait') : S.t('切换横屏', 'Landscape'),
            onPressed: _toggleLandscape,
            icon: Icon(
              _landscape ? LucideIcons.smartphone : LucideIcons.screenShare,
              size: 18,
              color: _landscape ? p.brandStart : null,
            ),
          ),
          IconButton(
            tooltip: S.t('复制', 'Copy'),
            onPressed: _copyAll,
            icon: const Icon(LucideIcons.copy, size: 17),
          ),
          if (widget.onQuoteToChat != null)
            IconButton(
              tooltip: S.t('引用到对话提问', 'Quote to chat'),
              onPressed: () {
                HapticFeedback.selectionClick();
                widget.onQuoteToChat!(widget.content);
                Navigator.of(context).pop();
              },
              icon: Icon(LucideIcons.messageSquareQuote, size: 18, color: p.brandStart),
            ),
        ],
      ),
      body: SafeArea(
        child: widget.isDiff
            ? SingleChildScrollView(
                padding: const EdgeInsets.all(10),
                child: GitDiffViewer(diff: widget.content, truncated: widget.truncated),
              )
            : _buildNumberedCode(p),
      ),
    );
  }

  Widget _buildNumberedCode(AppPalette p) {
    final lines = widget.content.split('\n');
    final gutterW = lines.length >= 1000 ? 44.0 : (lines.length >= 100 ? 36.0 : 28.0);
    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (var i = 0; i < lines.length; i++)
                  SizedBox(
                    width: gutterW,
                    child: Text(
                      '${i + 1}',
                      textAlign: TextAlign.right,
                      style: TextStyle(
                        color: p.textSecondary.withValues(alpha: 0.55),
                        fontFamily: AppTheme.monoFamily,
                        fontSize: _fontSize,
                        height: 1.48,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(width: 12),
            SelectableText(
              widget.content,
              style: TextStyle(
                color: p.textPrimary,
                fontFamily: AppTheme.monoFamily,
                fontFamilyFallback: AppTheme.fontFallback,
                fontSize: _fontSize,
                height: 1.48,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
