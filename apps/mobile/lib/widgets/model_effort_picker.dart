import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../models/bridge_models.dart';

String effortShortLabel(String level) {
  switch (level.toLowerCase()) {
    case 'off':
    case 'none':
      return S.t('关闭', 'Off');
    case 'low':
      return S.t('低', 'Low');
    case 'medium':
      return S.t('中', 'Medium');
    case 'high':
      return S.t('高', 'High');
    case 'xhigh':
      return S.t('极高', 'XHigh');
    case 'max':
      return S.t('极限', 'Max');
    default:
      return S.t('默认', 'Default');
  }
}

String effortDescription(String level) {
  switch (level.toLowerCase()) {
    case 'off':
    case 'none':
      return S.t('关闭深度思考，直出结果延迟最低', 'No reasoning chain, lowest latency');
    case 'low':
      return S.t('响应最快，适合简单问答与小改动', 'Fastest replies for quick Q&A and small edits');
    case 'medium':
      return S.t('速度与推理深度均衡，适合日常开发', 'Balanced speed and reasoning for daily coding');
    case 'high':
      return S.t('更深层推理，适合复杂功能与多文件重构', 'Deeper reasoning for complex multi-file changes');
    case 'xhigh':
      return S.t('极高深度推理，适合疑难排查与架构设计', 'Deepest analysis for tough debugging & architecture');
    case 'max':
      return S.t('最高算力档位，耗时较长', 'Maximum reasoning budget, slower response');
    default:
      return S.t('使用智能体默认推理策略', 'Use agent default reasoning level');
  }
}

Future<String?> showModelPickerSheet(
  BuildContext context, {
  required String providerId,
  required List<ModelOption> models,
  required String selectedModel,
}) {
  final p = context.palette;
  return showModalBottomSheet<String>(
    context: context,
    backgroundColor: p.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
        children: [
          Row(
            children: [
              Icon(LucideIcons.sparkles, size: 16, color: p.brandStart),
              const SizedBox(width: 8),
              Text(
                S.t('选择模型', 'Select Model'),
                style: TextStyle(
                  color: p.textPrimary,
                  fontSize: 15.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                providerId,
                style: TextStyle(color: p.textSecondary, fontSize: 12),
              ),
            ],
          ),
          const SizedBox(height: 10),
          for (final m in models)
            _PickerOptionTile(
              title: m.name,
              subtitle: m.reasoningLevels.isNotEmpty
                  ? S.t(
                      '支持推理：${m.reasoningLevels.map(effortShortLabel).join(' / ')}',
                      'Effort: ${m.reasoningLevels.map(effortShortLabel).join(' / ')}',
                    )
                  : m.id,
              selected: m.id == selectedModel,
              onTap: () => Navigator.of(ctx).pop(m.id),
            ),
        ],
      ),
    ),
  );
}

Future<String?> showEffortPickerSheet(
  BuildContext context, {
  required List<String> levels,
  required String selectedEffort,
}) {
  final p = context.palette;
  return showModalBottomSheet<String>(
    context: context,
    backgroundColor: p.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
        children: [
          Row(
            children: [
              Icon(LucideIcons.brain, size: 16, color: p.brandStart),
              const SizedBox(width: 8),
              Text(
                S.t('推理强度', 'Reasoning Effort'),
                style: TextStyle(
                  color: p.textPrimary,
                  fontSize: 15.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          for (final lv in levels)
            _PickerOptionTile(
              title: effortShortLabel(lv),
              subtitle: effortDescription(lv),
              selected: lv == selectedEffort,
              onTap: () => Navigator.of(ctx).pop(lv),
            ),
        ],
      ),
    ),
  );
}

class _PickerOptionTile extends StatelessWidget {
  const _PickerOptionTile({
    required this.title,
    required this.subtitle,
    required this.selected,
    required this.onTap,
  });

  final String title;
  final String subtitle;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      decoration: BoxDecoration(
        color: selected ? p.brandStart.withValues(alpha: 0.10) : p.surfaceElevated,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: selected ? p.brandStart.withValues(alpha: 0.55) : p.border,
        ),
      ),
      child: ListTile(
        dense: true,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        title: Text(
          title,
          style: TextStyle(
            color: p.textPrimary,
            fontSize: 14,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
        subtitle: Text(
          subtitle,
          style: TextStyle(color: p.textSecondary, fontSize: 11.5),
        ),
        trailing: selected
            ? Icon(LucideIcons.check, size: 18, color: p.brandStart)
            : null,
        onTap: onTap,
      ),
    );
  }
}
