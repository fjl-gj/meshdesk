import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../services/app_preferences.dart';
import 'agent_brand_logo.dart';
import 'session_row_tile.dart';

class ChatEmptyStarter extends StatelessWidget {
  const ChatEmptyStarter({
    super.key,
    required this.providerId,
    required this.projectName,
    this.modelName = '',
    required this.onPickPrompt,
  });

  final String providerId;
  final String projectName;
  final String modelName;
  final ValueChanged<String> onPickPrompt;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final starters = <(IconData, String, String)>[
      (
        LucideIcons.folderTree,
        S.t('梳理项目架构', 'Map architecture'),
        S.t('请帮我快速梳理当前项目的目录结构、核心模块和入口文件。', 'Give me a concise map of this project structure, core modules, and entry points.'),
      ),
      (
        LucideIcons.gitBranch,
        S.t('检查当前 Git 变更', 'Review Git diff'),
        S.t('请检查当前工作区的 Git 状态与未提交改动，指出潜在风险。', 'Inspect current git status and uncommitted changes, flagging any risks.'),
      ),
      (
        LucideIcons.sparkles,
        S.t('总结最近改动', 'Summarize recent work'),
        S.t('请结合最近提交记录总结近期核心改动和待办事项。', 'Summarize recent commits, key changes, and next steps.'),
      ),
    ];

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 340),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AgentBrandLogo(providerId: providerId, size: 48),
              const SizedBox(height: 14),
              Text(
                projectName.isNotEmpty ? projectName : S.t('开始新对话', 'Start a conversation'),
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: p.textPrimary,
                  fontSize: 16.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 5),
              Text(
                '${providerShortLabel(providerId)}${modelName.isNotEmpty ? ' · $modelName' : ''}',
                textAlign: TextAlign.center,
                style: TextStyle(color: p.textSecondary, fontSize: 12.5),
              ),
              const SizedBox(height: 20),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  for (final (icon, label, prompt) in starters)
                    Material(
                      color: p.surface,
                      borderRadius: BorderRadius.circular(12),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () {
                          AppPreferences.instance.hapticLight();
                          onPickPrompt(prompt);
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: p.border),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(icon, size: 13.5, color: p.brandStart),
                              const SizedBox(width: 6),
                              Flexible(
                                child: Text(
                                  label,
                                  style: TextStyle(
                                    color: p.textPrimary,
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
