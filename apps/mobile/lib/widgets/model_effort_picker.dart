import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../app_theme.dart';
import '../models/bridge_models.dart';

String effortShortLabel(String level) {
  switch (level.toLowerCase()) {
    case 'low':
      return '低';
    case 'medium':
      return '中';
    case 'high':
      return '高';
    case 'xhigh':
      return '极高';
    case 'max':
      return '极限';
    default:
      return '默认';
  }
}

String effortDescription(String level) {
  switch (level.toLowerCase()) {
    case 'low':
      return '响应最快，适合简单问答与小改动';
    case 'medium':
      return '速度与推理深度均衡，适合日常开发';
    case 'high':
      return '更深层推理，适合复杂功能与多文件重构';
    case 'xhigh':
      return '极高深度推理，适合疑难排查与架构设计';
    case 'max':
      return '最高算力档位，耗时较长';
    default:
      return '使用智能体默认推理策略';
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
                '选择模型',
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
                  ? '支持推理：${m.reasoningLevels.map(effortShortLabel).join(' / ')}'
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
                '推理强度',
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
