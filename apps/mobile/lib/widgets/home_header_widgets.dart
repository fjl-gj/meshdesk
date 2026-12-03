import 'package:material_ui/material_ui.dart';
import '../app_theme.dart';
import '../l10n/app_strings.dart';
import 'gradient_button.dart';

class HostSectionTabs extends StatelessWidget {
  const HostSectionTabs({
    super.key,
    required this.index,
    required this.bridgeCount,
    required this.officialCount,
    required this.onChanged,
  });

  final int index;
  final int bridgeCount;
  final int officialCount;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: p.border),
      ),
      child: Row(
        children: [
          _tab(context, S.t('自建主机', 'Self-Hosted'), bridgeCount, 0),
          _tab(context, S.t('官方远控', 'Official'), officialCount, 1),
        ],
      ),
    );
  }

  Widget _tab(BuildContext context, String label, int count, int tabIndex) {
    final p = context.palette;
    final active = index == tabIndex;
    return Expanded(
      child: GestureDetector(
        onTap: () => onChanged(tabIndex),
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(vertical: 8),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active ? p.surfaceElevated : Colors.transparent,
            borderRadius: BorderRadius.circular(9),
            border: active ? Border.all(color: p.border) : null,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: TextStyle(
                  color: active ? p.textPrimary : p.textSecondary,
                  fontSize: 13,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
              if (count > 0) ...[
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                  decoration: BoxDecoration(
                    color: active
                        ? p.textPrimary.withValues(alpha: 0.12)
                        : p.surfaceElevated,
                    borderRadius: BorderRadius.circular(99),
                  ),
                  child: Text(
                    '$count',
                    style: TextStyle(
                      color: active ? p.textPrimary : p.textSecondary,
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      fontFamily: AppTheme.monoFamily,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class FloatingActionDock extends StatelessWidget {
  const FloatingActionDock({
    super.key,
    required this.onScan,
    required this.onManualAdd,
  });

  final VoidCallback onScan;
  final VoidCallback onManualAdd;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Container(
      padding: const EdgeInsets.all(6),
      decoration: BoxDecoration(
        color: p.surface.withValues(alpha: 0.96),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: p.border),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.28),
            blurRadius: 20,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          GradientActionButton(
            label: '扫码连接',
            icon: Icons.qr_code_scanner_rounded,
            height: 44,
            radius: 14,
            onTap: onScan,
          ),
          const SizedBox(width: 6),
          InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: onManualAdd,
            child: Container(
              height: 44,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              decoration: BoxDecoration(
                color: p.surfaceElevated,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Row(
                children: [
                  Icon(Icons.add_link_rounded, size: 18, color: p.textPrimary),
                  const SizedBox(width: 6),
                  Text(
                    '手动',
                    style: TextStyle(
                      color: p.textPrimary,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
