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
    final scanIndex = items.length ~/ 2;
    final slots = items.length + 1;
    final selectedSlot = currentIndex < scanIndex ? currentIndex : currentIndex + 1;
    final scan = DockTabItem(
      label: S.t('扫码', 'Scan'),
      icon: LucideIcons.scanLine,
      activeIcon: LucideIcons.scanLine,
    );
    return Material(
      color: p.canvas,
      child: SafeArea(
        top: false,
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: p.border)),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Stack(
              children: [
                if (items.isNotEmpty)
                  Positioned.fill(
                    child: AnimatedAlign(
                      duration: MediaQuery.disableAnimationsOf(context)
                          ? Duration.zero
                          : const Duration(milliseconds: 200),
                      curve: Curves.easeOutCubic,
                      alignment: AlignmentDirectional(-1 + 2 * selectedSlot / (slots - 1), -1),
                      child: FractionallySizedBox(
                        widthFactor: 1 / slots,
                        child: Align(
                          heightFactor: 1,
                          child: Container(
                            width: 26,
                            height: 2,
                            decoration: BoxDecoration(
                              color: p.brandStart,
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                Row(
                  children: [
                    for (var i = 0; i < slots; i++)
                      Expanded(
                        child: i == scanIndex
                            ? _DockTabButton(item: scan, scan: true, selected: false, onTap: onScanTap)
                            : _DockTabButton(
                                item: items[i < scanIndex ? i : i - 1],
                                selected: selectedSlot == i,
                                onTap: () => onSelect(i < scanIndex ? i : i - 1),
                              ),
                      ),
                  ],
                ),
              ],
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
    this.scan = false,
  });

  final DockTabItem item;
  final bool selected, scan;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final color = selected ? p.brandStart : p.textSecondary;
    return InkWell(
      borderRadius: BorderRadius.circular(24),
      onTap: onTap,
      child: Container(
        constraints: const BoxConstraints(minHeight: 72),
        padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 2),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                if (scan)
                  Container(
                    width: 42,
                    height: 42,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: p.textPrimary,
                      borderRadius: BorderRadius.circular(15),
                    ),
                    child: Icon(item.icon, color: p.canvas, size: 24),
                  )
                else
                  AnimatedScale(
                    scale: selected ? 1.07 : 1.0,
                    duration: MediaQuery.disableAnimationsOf(context)
                        ? Duration.zero
                        : const Duration(milliseconds: 180),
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
                        border: Border.all(color: p.canvas, width: 1.2),
                      ),
                      child: Text(
                        item.badgeCount > 99 ? '99+' : '${item.badgeCount}',
                        style: TextStyle(
                          color:
                              item.badgeTone == DockBadgeTone.warning ||
                                  (p.isDark && item.badgeTone == DockBadgeTone.active)
                              ? AppPalette.dark.bg
                              : Colors.white,
                          fontSize: 9,
                          fontWeight: FontWeight.w700,
                        ),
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
                        border: Border.all(color: p.canvas, width: 1.4),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 2),
            Text(
              item.label,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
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
        return p.solid;
    }
  }
}
