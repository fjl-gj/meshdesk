import 'package:material_ui/material_ui.dart';

import '../app_theme.dart';

Widget preferenceRow(
  AppPalette p, {
  required IconData icon,
  required String title,
  required String subtitle,
  String? badge,
  Color? badgeColor,
  String? trailingText,
  required VoidCallback onTap,
}) {
  final value = badge ?? trailingText;
  final row = InkWell(
    borderRadius: BorderRadius.circular(AppLayout.inputRadius),
    onTap: onTap,
    child: ConstrainedBox(
      constraints: const BoxConstraints(minHeight: AppLayout.target),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            Icon(icon, size: 18, color: p.textSecondary),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: AppLayout.item),
                  if (value == null)
                    Text(subtitle, style: AppLayout.detail.copyWith(color: p.textSecondary)),
                ],
              ),
            ),
            if (value != null) ...[
              const SizedBox(width: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 96),
                child: Text(
                  value,
                  textAlign: TextAlign.end,
                  style: AppLayout.detail.copyWith(color: badgeColor ?? p.textSecondary),
                ),
              ),
            ],
            const SizedBox(width: 4),
            Icon(Icons.chevron_right, size: 18, color: p.textSecondary),
          ],
        ),
      ),
    ),
  );
  return value == null ? row : Tooltip(message: subtitle, child: row);
}

Widget preferenceChoice<T>(
  AppPalette p, {
  required IconData icon,
  required String title,
  required T value,
  required List<(T, String)> options,
  required ValueChanged<T> onSelect,
}) => Wrap(
  alignment: WrapAlignment.spaceBetween,
  crossAxisAlignment: WrapCrossAlignment.center,
  spacing: 8,
  children: [
    Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 18, color: p.textSecondary),
          const SizedBox(width: 10),
          Flexible(child: Text(title, style: AppLayout.item)),
        ],
      ),
    ),
    Wrap(
      children: [
        for (final opt in options)
          Semantics(
            selected: value == opt.$1,
            child: TextButton(
              style: TextButton.styleFrom(
                minimumSize: const Size.square(AppLayout.target),
                padding: const EdgeInsets.symmetric(horizontal: 8),
                foregroundColor: value == opt.$1 ? p.textPrimary : p.textSecondary,
              ),
              onPressed: () => onSelect(opt.$1),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  border: Border(
                    bottom: BorderSide(
                      width: 2,
                      color: value == opt.$1 ? p.brandStart : Colors.transparent,
                    ),
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Text(opt.$2, style: AppLayout.section),
                ),
              ),
            ),
          ),
      ],
    ),
  ],
);
