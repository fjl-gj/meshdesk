import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../models/bridge_models.dart';
import '../services/app_preferences.dart';
import '../services/approval_center.dart';

class ApprovalBanner extends StatelessWidget {
  const ApprovalBanner({
    super.key,
    this.sessionId,
    this.remoteSessionId,
  });

  /// Optional session ID (and remoteSessionId) to filter; when null shows all pending items.
  final String? sessionId;
  final String? remoteSessionId;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return ListenableBuilder(
      listenable: ApprovalCenter.instance,
      builder: (context, _) {
        final all = ApprovalCenter.instance.items;
        final rid = remoteSessionId ?? '';
        final visible = sessionId == null
            ? all
            : all
                .where((e) =>
                    e.sessionId == sessionId ||
                    (rid.isNotEmpty && e.sessionId == rid) ||
                    e.sessionId.isEmpty)
                .toList();
        if (visible.isEmpty) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
          child: Column(
            children: [
              for (final item in visible.take(2)) _ApprovalCard(item: item, p: p),
            ],
          ),
        );
      },
    );
  }
}

class _ApprovalCard extends StatelessWidget {
  const _ApprovalCard({required this.item, required this.p});

  final PendingApproval item;
  final AppPalette p;

  @override
  Widget build(BuildContext context) {
    final busy = ApprovalCenter.instance.isBusy(item.id);
    final accent = item.isCritical ? p.danger : const Color(0xFFD97706);

    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.09),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: accent.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(LucideIcons.shieldAlert, size: 16, color: accent),
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                decoration: BoxDecoration(
                  color: accent,
                  borderRadius: BorderRadius.circular(5),
                ),
                child: Text(
                  item.isCritical ? S.t('极危操作', 'CRITICAL') : S.t('高风险', 'HIGH RISK'),
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  item.reason.isNotEmpty ? item.reason : item.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: p.textPrimary,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          if (item.command.isNotEmpty) ...[
            const SizedBox(height: 6),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              decoration: BoxDecoration(
                color: p.surface.withValues(alpha: 0.85),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: p.border),
              ),
              child: Text(
                item.command,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: 'JetBrainsMono',
                  fontSize: 11.5,
                  color: p.textPrimary,
                ),
              ),
            ),
          ],
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: busy
                      ? null
                      : () {
                          AppPreferences.instance.hapticLight();
                          ApprovalCenter.instance.decide(item.id, approve: false);
                        },
                  child: Text(S.t('拒绝', 'Reject')),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: FilledButton(
                  style: FilledButton.styleFrom(backgroundColor: accent),
                  onPressed: busy
                      ? null
                      : () {
                          AppPreferences.instance.hapticMedium();
                          ApprovalCenter.instance.decide(item.id, approve: true);
                        },
                  child: Text(busy ? S.t('处理中...', 'Working...') : S.t('允许执行', 'Approve')),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
