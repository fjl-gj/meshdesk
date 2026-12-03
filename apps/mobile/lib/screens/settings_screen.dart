import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../services/device_repository.dart';
import '../widgets/update_check_card.dart';
import '../widgets/voice_settings_card.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key, required this.repo, this.embedded = false});
  final DeviceRepository repo;
  final bool embedded;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return ListenableBuilder(
      listenable: Listenable.merge([repo, AppStrings.instance]),
      builder: (context, _) => Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: !embedded,
          title: Text(embedded ? S.t('我的', 'Me') : S.t('设置', 'Settings')),
        ),
        body: ListView(
          padding: EdgeInsets.fromLTRB(16, 12, 16, embedded ? 108 : 24),
          children: [
            ShadCard(
              padding: const EdgeInsets.all(16),
              radius: BorderRadius.circular(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(LucideIcons.palette, size: 17, color: p.textPrimary),
                      const SizedBox(width: 9),
                      Text(
                        S.t('外观主题', 'Appearance'),
                        style: TextStyle(
                          color: p.textPrimary,
                          fontSize: 14.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      _themeBtn(context, S.t('深色', 'Dark'), ThemeMode.dark),
                      const SizedBox(width: 8),
                      _themeBtn(context, S.t('浅色', 'Light'), ThemeMode.light),
                      const SizedBox(width: 8),
                      _themeBtn(context, S.t('跟随系统', 'System'), ThemeMode.system),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            ShadCard(
              padding: const EdgeInsets.all(16),
              radius: BorderRadius.circular(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(LucideIcons.languages, size: 17, color: p.textPrimary),
                      const SizedBox(width: 9),
                      Text(
                        S.t('显示语言', 'Language'),
                        style: TextStyle(
                          color: p.textPrimary,
                          fontSize: 14.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      _langBtn(S.t('跟随系统', 'System'), AppLanguage.system),
                      const SizedBox(width: 8),
                      _langBtn('简体中文', AppLanguage.zh),
                      const SizedBox(width: 8),
                      _langBtn('English', AppLanguage.en),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            const VoiceSettingsCard(),
            const SizedBox(height: 12),
            const UpdateCheckCard(),
            const SizedBox(height: 16),
            Center(
              child: Text(
                'MeshDesk · Zero-Knowledge E2EE Control Plane',
                style: TextStyle(
                  color: p.textSecondary.withValues(alpha: 0.7),
                  fontSize: 11.5,
                  fontFamily: AppTheme.monoFamily,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _langBtn(String label, AppLanguage lang) {
    final active = AppStrings.instance.language == lang;
    return Expanded(
      child: active
          ? ShadButton(
              size: ShadButtonSize.sm,
              onPressed: () => AppStrings.instance.setLanguage(lang),
              child: Text(label, style: const TextStyle(fontSize: 12.5)),
            )
          : ShadButton.outline(
              size: ShadButtonSize.sm,
              onPressed: () => AppStrings.instance.setLanguage(lang),
              child: Text(label, style: const TextStyle(fontSize: 12.5)),
            ),
    );
  }

  Widget _themeBtn(BuildContext context, String label, ThemeMode mode) {
    final active = repo.themeMode == mode;
    return Expanded(
      child: active
          ? ShadButton(
              size: ShadButtonSize.sm,
              onPressed: () => repo.setThemeMode(mode),
              child: Text(label, style: const TextStyle(fontSize: 12.5)),
            )
          : ShadButton.outline(
              size: ShadButtonSize.sm,
              onPressed: () => repo.setThemeMode(mode),
              child: Text(label, style: const TextStyle(fontSize: 12.5)),
            ),
    );
  }
}
