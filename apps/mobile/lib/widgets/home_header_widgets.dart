import 'package:material_ui/material_ui.dart';
import '../app_theme.dart';
import '../models/remote_device.dart';
import 'gradient_button.dart';

class ConsoleHeroBanner extends StatelessWidget {
  const ConsoleHeroBanner({
    super.key,
    required this.totalCount,
    required this.officialCount,
    required this.directCount,
    required this.onOpenDashboard,
  });

  final int totalCount;
  final int officialCount;
  final int directCount;
  final VoidCallback onOpenDashboard;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            p.brandStart.withValues(alpha: 0.16),
            p.brandEnd.withValues(alpha: 0.05),
            p.surface,
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: p.brandStart.withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '已绑定 $totalCount 台主机',
                  style: TextStyle(
                    color: p.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '官方隧道 $officialCount · E2EE Bridge $directCount',
                  style: TextStyle(color: p.textSecondary, fontSize: 12),
                ),
              ],
            ),
          ),
          InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: onOpenDashboard,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: p.surfaceElevated,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: p.border),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.public_rounded, size: 15, color: p.brandStart),
                  const SizedBox(width: 6),
                  Text(
                    '总控台',
                    style: TextStyle(
                      color: p.textPrimary,
                      fontSize: 12,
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

class ModeFilterBar extends StatelessWidget {
  const ModeFilterBar({
    super.key,
    required this.selected,
    required this.onChanged,
  });

  final ConnectionMode? selected;
  final ValueChanged<ConnectionMode?> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: p.border),
      ),
      child: Row(
        children: [
          _tab(context, '全部', null),
          _tab(context, '官方隧道', ConnectionMode.officialTunnel),
          _tab(context, 'E2EE Bridge', ConnectionMode.directBridge),
        ],
      ),
    );
  }

  Widget _tab(BuildContext context, String label, ConnectionMode? mode) {
    final p = context.palette;
    final active = selected == mode;
    return Expanded(
      child: GestureDetector(
        onTap: () => onChanged(mode),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.symmetric(vertical: 9),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active ? p.surfaceElevated : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
            border: active ? Border.all(color: p.border) : null,
          ),
          child: Text(
            label,
            style: TextStyle(
              color: active ? p.textPrimary : p.textSecondary,
              fontSize: 13,
              fontWeight: active ? FontWeight.w700 : FontWeight.w500,
            ),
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
