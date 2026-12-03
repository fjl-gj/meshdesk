import 'package:material_ui/material_ui.dart';
import '../app_theme.dart';
import '../l10n/app_strings.dart';

class GitDiffViewer extends StatelessWidget {
  const GitDiffViewer({
    super.key,
    required this.diff,
    this.truncated = false,
  });

  final String diff;
  final bool truncated;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    if (diff.trim().isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(14),
        child: Text(
          S.t('无文本差异（可能是二进制或仅权限变更）', 'No textual diff (binary or mode-only change)'),
          style: TextStyle(color: p.textSecondary, fontSize: 12),
        ),
      );
    }

    final lines = diff.replaceAll('\r\n', '\n').split('\n');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (truncated)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            color: p.brandStart.withValues(alpha: 0.10),
            child: Text(
              S.t('内容较长，仅展示前 200 KB 差异', 'Diff truncated to first 200 KB'),
              style: TextStyle(color: p.brandStart, fontSize: 11.5),
            ),
          ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minWidth: MediaQuery.of(context).size.width - 28,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: SelectionArea(
                child: IntrinsicWidth(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final ln in lines) _buildLine(ln, p, isDark),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildLine(String line, AppPalette p, bool isDark) {
    Color? bg;
    Color fg = p.textPrimary;
    if (line.startsWith('+++') || line.startsWith('---') || line.startsWith('diff ')) {
      fg = p.textSecondary;
    } else if (line.startsWith('@@')) {
      bg = p.brandStart.withValues(alpha: isDark ? 0.16 : 0.10);
      fg = p.brandStart;
    } else if (line.startsWith('+')) {
      bg = p.onlineGreen.withValues(alpha: isDark ? 0.16 : 0.12);
      fg = isDark ? const Color(0xFF86EFAC) : const Color(0xFF15803D);
    } else if (line.startsWith('-')) {
      bg = p.danger.withValues(alpha: isDark ? 0.16 : 0.12);
      fg = isDark ? const Color(0xFFFCA5A5) : const Color(0xFFB91C1C);
    }
    return Container(
      color: bg,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 1.5),
      child: Text(
        line.isEmpty ? ' ' : line,
        style: TextStyle(
          fontFamily: 'JetBrainsMono',
          fontSize: 11.5,
          height: 1.4,
          color: fg,
        ),
      ),
    );
  }
}
