import 'dart:ui';
import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../app_theme.dart';
import '../l10n/app_strings.dart';

enum DockBadgeTone { none, active, info, warning }

class DockTabItem {
  const DockTabItem({
    required this.label,
    required this.icon,
    required this.activeIcon,
    this.badgeCount = 0,
    this.badgeDot = false,
    this.badgeTone = DockBadgeTone.info,
  });

  final String label;
  final IconData icon;
  final IconData activeIcon;
  final int badgeCount;
  final bool badgeDot;
  final DockBadgeTone badgeTone;
}

class FloatingDockBar extends StatelessWidget {
  const FloatingDockBar({
    super.key,
    required this.currentIndex,
    required this.items,
    required this.onSelect,
    required this.onScanTap,
  });

  final int currentIndex;
  final List<DockTabItem> items;
  final ValueChanged<int> onSelect;
  final VoidCallback onScanTap;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final pillBg = isDark
        ? const Color(0xE6181A20)
        : const Color(0xF0FFFFFF);
    final pillBorder = isDark
        ? Colors.white.withValues(alpha: 0.12)
        : Colors.black.withValues(alpha: 0.08);
    final shadowColor = Colors.black.withValues(alpha: isDark ? 0.45 : 0.14);

    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        child: Row(
          children: [
            _ScanOrbButton(
              bg: pillBg,
              border: pillBorder,
              shadow: shadowColor,
              accent: p.brandStart,
              onTap: onScanTap,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Container(
                height: 60,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(32),
                  boxShadow: [
                    BoxShadow(
                      color: shadowColor,
                      blurRadius: 22,
                      offset: const Offset(0, 8),
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(32),
                  child: BackdropFilter(
                    filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      decoration: BoxDecoration(
                        color: pillBg,
                        borderRadius: BorderRadius.circular(32),
                        border: Border.all(color: pillBorder),
                      ),
                      child: Stack(
                        children: [
                          if (items.isNotEmpty)
                            Positioned.fill(
                              child: AnimatedAlign(
                                duration: const Duration(milliseconds: 240),
                                curve: Curves.easeOutCubic,
                                alignment: Alignment(
                                  items.length <= 1
                                      ? 0.0
                                      : -1.0 + (2.0 * currentIndex / (items.length - 1)),
                                  0.0,
                                ),
                                child: FractionallySizedBox(
                                  widthFactor: 1 / items.length,
                                  heightFactor: 1.0,
                                  child: Container(
                                    margin: const EdgeInsets.symmetric(vertical: 5, horizontal: 2),
                                    decoration: BoxDecoration(
                                      color: isDark
                                          ? Colors.white.withValues(alpha: 0.12)
                                          : Colors.black.withValues(alpha: 0.08),
                                      borderRadius: BorderRadius.circular(24),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          Row(
                            children: [
                              for (var i = 0; i < items.length; i++)
                                Expanded(
                                  child: _DockTabButton(
                                    item: items[i],
                                    selected: i == currentIndex,
                                    onTap: () => onSelect(i),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ScanOrbButton extends StatelessWidget {
  const _ScanOrbButton({
    required this.bg,
    required this.border,
    required this.shadow,
    required this.accent,
    required this.onTap,
  });

  final Color bg;
  final Color border;
  final Color shadow;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 58,
      height: 58,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        boxShadow: [
          BoxShadow(color: shadow, blurRadius: 20, offset: const Offset(0, 8)),
        ],
      ),
      child: ClipOval(
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
          child: Material(
            color: bg,
            child: InkWell(
              onTap: onTap,
              customBorder: const CircleBorder(),
              child: Container(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: border),
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(LucideIcons.scanLine, size: 20, color: accent),
                    const SizedBox(height: 1),
                    Text(
                      S.t('扫码', 'Scan'),
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                        color: accent,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DockTabButton extends StatelessWidget {
  const _DockTabButton({
    required this.item,
    required this.selected,
    required this.onTap,
  });

  final DockTabItem item;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final color = selected ? p.textPrimary : p.textSecondary;
    return InkWell(
      borderRadius: BorderRadius.circular(24),
      onTap: onTap,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 5, horizontal: 2),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                AnimatedScale(
                  scale: selected ? 1.07 : 1.0,
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOutCubic,
                  child: Icon(selected ? item.activeIcon : item.icon, size: 21, color: color),
                ),
                if (item.badgeCount > 0)
                  Positioned(
                    right: -9,
                    top: -4,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 4.5, vertical: 1),
                      decoration: BoxDecoration(
                        color: _badgeColor(p, item.badgeTone),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: isDark ? const Color(0xFF181A20) : Colors.white,
                          width: 1.2,
                        ),
                      ),
                      child: Text(
                        item.badgeCount > 99 ? '99+' : '${item.badgeCount}',
                        style: const TextStyle(color: Colors.white, fontSize: 9, fontWeight: FontWeight.w700),
                      ),
                    ),
                  )
                else if (item.badgeDot && item.badgeTone != DockBadgeTone.none)
                  Positioned(
                    right: -3,
                    top: -2,
                    child: Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        color: _badgeColor(p, item.badgeTone),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: isDark ? const Color(0xFF181A20) : Colors.white,
                          width: 1.4,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 2),
            Text(
              item.label,
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: color,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Color _badgeColor(AppPalette p, DockBadgeTone tone) {
    switch (tone) {
      case DockBadgeTone.active:
        return p.onlineGreen;
      case DockBadgeTone.warning:
        return const Color(0xFFF59E0B);
      case DockBadgeTone.info:
      case DockBadgeTone.none:
        return p.brandStart;
    }
  }
}
