import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../services/app_updater.dart';
import '../services/device_repository.dart';
import '../services/voice_service.dart';
import '../widgets/update_check_card.dart';
import 'voice_settings_screen.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key, required this.repo, this.embedded = false});
  final DeviceRepository repo;
  final bool embedded;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final voice = VoiceService.instance;
    return ListenableBuilder(
      listenable: Listenable.merge([repo, AppStrings.instance, voice]),
      builder: (context, _) => Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: !embedded,
          title: Text(embedded ? S.t('我的', 'Me') : S.t('设置', 'Settings')),
        ),
        body: ListView(
          padding: EdgeInsets.fromLTRB(16, 10, 16, embedded ? 108 : 28),
          children: [
            _buildBrandHeader(p),
            const SizedBox(height: 18),
            _sectionLabel(p, S.t('通用偏好', 'PREFERENCES')),
            const SizedBox(height: 8),
            ShadCard(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              radius: BorderRadius.circular(16),
              child: Column(
                children: [
                  _segmentRow(
                    p,
                    icon: LucideIcons.palette,
                    title: S.t('外观主题', 'Theme'),
                    segments: [
                      _seg(S.t('深色', 'Dark'), repo.themeMode == ThemeMode.dark,
                          () => repo.setThemeMode(ThemeMode.dark), p),
                      _seg(S.t('浅色', 'Light'), repo.themeMode == ThemeMode.light,
                          () => repo.setThemeMode(ThemeMode.light), p),
                      _seg(S.t('系统', 'Auto'), repo.themeMode == ThemeMode.system,
                          () => repo.setThemeMode(ThemeMode.system), p),
                    ],
                  ),
                  Divider(height: 22, color: p.border.withValues(alpha: 0.7)),
                  _segmentRow(
                    p,
                    icon: LucideIcons.languages,
                    title: S.t('显示语言', 'Language'),
                    segments: [
                      _seg(S.t('系统', 'Auto'), AppStrings.instance.language == AppLanguage.system,
                          () => AppStrings.instance.setLanguage(AppLanguage.system), p),
                      _seg('中文', AppStrings.instance.language == AppLanguage.zh,
                          () => AppStrings.instance.setLanguage(AppLanguage.zh), p),
                      _seg('EN', AppStrings.instance.language == AppLanguage.en,
                          () => AppStrings.instance.setLanguage(AppLanguage.en), p),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 18),
            _sectionLabel(p, S.t('语音与交互', 'VOICE & INTERACTION')),
            const SizedBox(height: 8),
            _buildVoiceGroup(context, p, voice),
            const SizedBox(height: 18),
            _sectionLabel(p, S.t('应用更新', 'SYSTEM & UPDATES')),
            const SizedBox(height: 8),
            const UpdateCheckCard(),
            const SizedBox(height: 16),
            _buildAboutFooter(p),
          ],
        ),
      ),
    );
  }

  Widget _buildBrandHeader(AppPalette p) {
    final hostCount = repo.devices.length;
    return ShadCard(
      padding: const EdgeInsets.all(16),
      radius: BorderRadius.circular(18),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: Image.asset(
              'assets/images/meshdesk_logo.png',
              width: 52,
              height: 52,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => Container(
                width: 52,
                height: 52,
                color: p.surfaceElevated,
                alignment: Alignment.center,
                child: Text(
                  'M',
                  style: TextStyle(
                    color: p.textPrimary,
                    fontSize: 24,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      'MeshDesk',
                      style: TextStyle(
                        color: p.textPrimary,
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(
                        color: p.surfaceElevated,
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: p.border),
                      ),
                      child: Text(
                        'v${AppUpdater.currentVersion}',
                        style: TextStyle(
                          color: p.textSecondary,
                          fontSize: 10.5,
                          fontFamily: AppTheme.monoFamily,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  S.t(
                    '零知识端到端加密 · 已绑定 $hostCount 台主机',
                    'Zero-Knowledge E2EE · $hostCount host(s)',
                  ),
                  style: TextStyle(color: p.textSecondary, fontSize: 12),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildVoiceGroup(BuildContext context, AppPalette p, VoiceService voice) {
    final ttsHint = voice.ttsHeadsetOnly
        ? S.t('仅佩戴耳机 / 蓝牙时播报', 'Headset / Bluetooth only')
        : S.t('耳机与外放均播报', 'Speaker & headset');
    return ShadCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      radius: BorderRadius.circular(16),
      child: Column(
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const VoiceSettingsScreen()),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Row(
                children: [
                  Icon(LucideIcons.mic, size: 17, color: p.textPrimary),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          S.t('语音识别配置 (STT / API Key)', 'Speech Recognition (STT)'),
                          style: TextStyle(
                            color: p.textPrimary,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          voice.model,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: p.textSecondary,
                            fontSize: 11.5,
                            fontFamily: AppTheme.monoFamily,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: (voice.isConfigured ? p.onlineGreen : p.textSecondary)
                          .withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      voice.isConfigured
                          ? S.t('已就绪', 'Ready')
                          : S.t('去配置', 'Setup'),
                      style: TextStyle(
                        color: voice.isConfigured ? p.onlineGreen : p.textSecondary,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Icon(Icons.chevron_right_rounded, size: 18, color: p.textSecondary),
                ],
              ),
            ),
          ),
          Divider(height: 1, color: p.border.withValues(alpha: 0.7)),
          _quickToggle(
            p,
            icon: Icons.send_rounded,
            title: S.t('松手自动发送', 'Auto-send after voice'),
            subtitle: S.t('关闭则先填入输入框校对', 'Off: fill input box first'),
            value: voice.autoSend,
            onChanged: (v) => voice.saveConfig(autoSend: v),
          ),
          Divider(height: 1, color: p.border.withValues(alpha: 0.7)),
          _quickToggle(
            p,
            icon: Icons.volume_up_rounded,
            title: S.t('回复完成语音播报', 'Speak finished replies'),
            subtitle: ttsHint,
            value: voice.ttsEnabled,
            onChanged: (v) => voice.saveConfig(ttsEnabled: v),
          ),
        ],
      ),
    );
  }

  Widget _quickToggle(
    AppPalette p, {
    required IconData icon,
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Icon(icon, size: 17, color: p.textSecondary),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: TextStyle(color: p.textPrimary, fontSize: 13.5, fontWeight: FontWeight.w500)),
                const SizedBox(height: 1),
                Text(subtitle, style: TextStyle(color: p.textSecondary, fontSize: 11.5)),
              ],
            ),
          ),
          Switch.adaptive(value: value, onChanged: onChanged),
        ],
      ),
    );
  }

  Widget _sectionLabel(AppPalette p, String text) {
    return Padding(
      padding: const EdgeInsets.only(left: 4),
      child: Text(
        text,
        style: TextStyle(
          color: p.textSecondary,
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.6,
        ),
      ),
    );
  }

  Widget _segmentRow(
    AppPalette p, {
    required IconData icon,
    required String title,
    required List<Widget> segments,
  }) {
    return Row(
      children: [
        Icon(icon, size: 17, color: p.textPrimary),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            title,
            style: TextStyle(
              color: p.textPrimary,
              fontSize: 13.5,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
        Container(
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            color: p.bg,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: p.border),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: segments),
        ),
      ],
    );
  }

  Widget _seg(String label, bool active, VoidCallback onTap, AppPalette p) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: active ? p.textPrimary : Colors.transparent,
          borderRadius: BorderRadius.circular(7),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: active ? p.bg : p.textSecondary,
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }

  Widget _buildAboutFooter(AppPalette p) {
    return Column(
      children: [
        Text(
          'MeshDesk · github.com/fjl-gj/meshdesk',
          style: TextStyle(
            color: p.textSecondary.withValues(alpha: 0.78),
            fontSize: 11.5,
            fontFamily: AppTheme.monoFamily,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          S.t('交流反馈 · 微信：VDAITOP', 'Contact · WeChat: VDAITOP'),
          style: TextStyle(
            color: p.textSecondary.withValues(alpha: 0.62),
            fontSize: 11,
          ),
        ),
      ],
    );
  }
}
