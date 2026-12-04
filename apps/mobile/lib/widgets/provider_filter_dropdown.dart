import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../app_theme.dart';
import '../l10n/app_strings.dart';
import 'session_row_tile.dart';

class ProviderFilterOption {
  const ProviderFilterOption({
    required this.id,
    required this.label,
    required this.count,
    this.online = false,
  });

  final String? id;
  final String label;
  final int count;
  final bool online;
}

class ProviderFilterDropdown extends StatelessWidget {
  const ProviderFilterDropdown({
    super.key,
    required this.selectedId,
    required this.options,
    required this.onChanged,
    this.height = 44,
  });

  final String? selectedId;
  final List<ProviderFilterOption> options;
  final ValueChanged<String?> onChanged;
  final double height;

  ProviderFilterOption get _current {
    for (final o in options) {
      if (o.id == selectedId) return o;
    }
    return options.isNotEmpty
        ? options.first
        : ProviderFilterOption(id: null, label: S.t('全部应用', 'All Apps'), count: 0);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final cur = _current;
    final accent = cur.id == null ? p.brandStart : providerAccentColor(cur.id!, p);

    return Material(
      color: p.surface,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _openPicker(context),
        child: Container(
          height: height,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: p.border),
          ),
          child: Row(
            children: [
              Container(
                width: 26,
                height: 26,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: cur.id == null
                    ? Icon(LucideIcons.layoutGrid, size: 14, color: accent)
                    : Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(color: accent, shape: BoxShape.circle),
                      ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  cur.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: p.textPrimary,
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (cur.online) ...[
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(
                    color: p.onlineGreen.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    S.t('在线', 'Online'),
                    style: TextStyle(
                      color: p.onlineGreen,
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
              ],
              if (cur.count > 0) ...[
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
                  decoration: BoxDecoration(
                    color: p.surfaceElevated,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '${cur.count}',
                    style: TextStyle(
                      color: p.textSecondary,
                      fontSize: 12,
                      fontFamily: AppTheme.monoFamily,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
              ],
              Icon(LucideIcons.chevronDown, size: 18, color: p.textSecondary),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openPicker(BuildContext context) async {
    final p = context.palette;
    final picked = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: p.surface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 14),
                  decoration: BoxDecoration(
                    color: p.border,
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(left: 4, bottom: 10),
                child: Text(
                  S.t('选择智能体应用', 'Select Agent App'),
                  style: TextStyle(
                    color: p.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              for (final opt in options) _buildOptionTile(ctx, p, opt),
            ],
          ),
        ),
      ),
    );
    if (picked == null) return;
    onChanged(picked == '__all__' ? null : picked);
  }

  Widget _buildOptionTile(
    BuildContext ctx,
    AppPalette p,
    ProviderFilterOption opt,
  ) {
    final active = opt.id == selectedId;
    final accent = opt.id == null ? p.brandStart : providerAccentColor(opt.id!, p);
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: active ? accent.withValues(alpha: 0.10) : p.surfaceElevated.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(13),
        child: InkWell(
          borderRadius: BorderRadius.circular(13),
          onTap: () => Navigator.of(ctx).pop(opt.id ?? '__all__'),
          child: Container(
            height: 52,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(13),
              border: Border.all(
                color: active ? accent.withValues(alpha: 0.45) : Colors.transparent,
              ),
            ),
            child: Row(
              children: [
                Container(
                  width: 30,
                  height: 30,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: opt.id == null
                      ? Icon(LucideIcons.layoutGrid, size: 15, color: accent)
                      : Container(
                          width: 9,
                          height: 9,
                          decoration: BoxDecoration(color: accent, shape: BoxShape.circle),
                        ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    opt.label,
                    style: TextStyle(
                      color: p.textPrimary,
                      fontSize: 14.5,
                      fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                ),
                if (opt.online) ...[
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                    decoration: BoxDecoration(
                      color: p.onlineGreen.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      S.t('在线', 'Online'),
                      style: TextStyle(
                        color: p.onlineGreen,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
                Text(
                  '${opt.count}',
                  style: TextStyle(
                    color: p.textSecondary,
                    fontSize: 12.5,
                    fontFamily: AppTheme.monoFamily,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(width: 10),
                SizedBox(
                  width: 18,
                  child: active
                      ? Icon(LucideIcons.check, size: 17, color: accent)
                      : null,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
