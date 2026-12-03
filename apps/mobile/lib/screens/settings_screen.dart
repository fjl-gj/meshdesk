import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../services/app_preferences.dart';
import '../services/app_updater.dart';
import '../services/device_repository.dart';
import '../services/relay_repository.dart';
import '../services/voice_service.dart';
import '../widgets/update_check_card.dart';
import 'system_config_screen.dart';
import 'voice_settings_screen.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({
    super.key,
    required this.repo,
    this.relayRepo,
    this.embedded = false,
  });

  final DeviceRepository repo;
  final RelayRepository? relayRepo;
  final bool embedded;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final voice = VoiceService.instance;
    final prefs = AppPreferences.instance;
    final listenables = <Listenable>[
      repo,
      ?relayRepo,
      AppStrings.instance,
      voice,
      prefs,
    ];
    return ListenableBuilder(
      listenable: Listenable.merge(listenables),
      builder: (context, _) => Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: !embedded,
          title: Text(embedded ? S.t('我的', 'Me') : S.t('设置', 'Settings')),
        ),
        body: ListView(
          padding: EdgeInsets.fromLTRB(16, 10, 16, embedded ? 108 : 28),
          children: [
            _buildBrandHeader(p, voice),
            const SizedBox(height: 18),
            _sectionLabel(p, S.t('通用与动线', 'GENERAL & NAVIGATION')),
            const SizedBox(height: 6),
            ShadCard(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              radius: BorderRadius.circular(16),
              child: Column(
                children: [
                  _segmentRow<ThemeMode>(
                    p,
                    icon: LucideIcons.palette,
                    title: S.t('外观主题', 'Theme'),
                    value: repo.themeMode,
                    options: [
                      (ThemeMode.dark, S.t('深色', 'Dark')),
                      (ThemeMode.light, S.t('浅色', 'Light')),
                      (ThemeMode.system, S.t('自动', 'Auto')),
                    ],
                    onSelect: repo.setThemeMode,
                  ),
                  Divider(height: 18, color: p.border),
                  _segmentRow<AppLanguage>(
                    p,
                    icon: LucideIcons.languages,
                    title: S.t('显示语言', 'Language'),
                    value: AppStrings.instance.language,
                    options: [
                      (AppLanguage.system, S.t('系统', 'Auto')),
                      (AppLanguage.zh, '中文'),
                      (AppLanguage.en, 'EN'),
                    ],
                    onSelect: AppStrings.instance.setLanguage,
                  ),
                  Divider(height: 18, color: p.border),
                  _segmentRow<StartTabPref>(
                    p,
                    icon: LucideIcons.compass,
                    title: S.t('启动默认页', 'Start Tab'),
                    value: prefs.startTab,
                    options: [
                      (StartTabPref.auto, S.t('智能', 'Auto')),
                      (StartTabPref.sessions, S.t('会话', 'Chat')),
                      (StartTabPref.hosts, S.t('主机', 'Hosts')),
                    ],
                    onSelect: (v) => prefs.update(startTab: v),
                  ),
                  Divider(height: 18, color: p.border),
                  _segmentRow<bool>(
                    p,
                    icon: LucideIcons.folderKanban,
                    title: S.t('会话默认视图', 'Session View'),
                    value: prefs.defaultProjectsView,
                    options: [
                      (true, S.t('项目', 'Projects')),
                      (false, S.t('最近', 'Recent')),
                    ],
                    onSelect: (v) => prefs.update(defaultProjectsView: v),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 18),
            _sectionLabel(p, S.t('对话与语音', 'CHAT & VOICE')),
            const SizedBox(height: 6),
            _buildChatVoiceGroup(context, p, voice, prefs),
            const SizedBox(height: 18),
            _sectionLabel(p, S.t('系统配置与更新', 'SYSTEM & UPDATES')),
            const SizedBox(height: 6),
            _buildSystemEntryCard(context, p, prefs),
            const SizedBox(height: 10),
            const UpdateCheckCard(),
            const SizedBox(height: 18),
            _buildFooter(p),
          ],
        ),
      ),
    );
  }

  Widget _sectionLabel(AppPalette p, String text) => Padding(
        padding: const EdgeInsets.only(left: 4),
        child: Text(
          text,
          style: TextStyle(
            color: p.textSecondary,
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.4,
          ),
        ),
      );

  Widget _buildBrandHeader(AppPalette p, VoiceService voice) {
    final hostCount = repo.devices.length;
    final relayCount = relayRepo?.relays.length ?? 0;
    return ShadCard(
      padding: const EdgeInsets.all(15),
      radius: BorderRadius.circular(18),
      child: Column(
        children: [
          Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Image.asset(
                  'assets/images/meshdesk_logo.png',
                  width: 48,
                  height: 48,
                  fit: BoxFit.cover,
                ),
              ),
              const SizedBox(width: 13),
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
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      S.t('端到端加密 AI 智能体移动控制面', 'Zero-Knowledge E2EE Control Plane'),
                      style: TextStyle(color: p.textSecondary, fontSize: 12),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              _statChip(p, S.t('已绑主机', 'Hosts'), '$hostCount'),
              const SizedBox(width: 8),
              _statChip(p, S.t('云端中继', 'Relays'), '$relayCount'),
              const SizedBox(width: 8),
              _statChip(
                p,
                S.t('语音引擎', 'Voice'),
                voice.isConfigured ? S.t('就绪', 'Ready') : S.t('未配', 'Off'),
                highlight: voice.isConfigured,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _statChip(AppPalette p, String label, String val, {bool highlight = false}) =>
      Expanded(
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 10),
          decoration: BoxDecoration(
            color: p.bg,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: p.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: TextStyle(color: p.textSecondary, fontSize: 10.5)),
              const SizedBox(height: 2),
              Text(
                val,
                style: TextStyle(
                  color: highlight ? p.onlineGreen : p.textPrimary,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                  fontFamily: AppTheme.monoFamily,
                ),
              ),
            ],
          ),
        ),
      );

  Widget _buildChatVoiceGroup(
    BuildContext context,
    AppPalette p,
    VoiceService voice,
    AppPreferences prefs,
  ) {
    final ready = voice.isConfigured;
    return ShadCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      radius: BorderRadius.circular(16),
      child: Column(
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const VoiceSettingsScreen()),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                children: [
                  Icon(LucideIcons.mic, size: 17, color: p.textPrimary),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          S.t('语音助手配置 (STT / Key)', 'Voice Assistant (STT)'),
                          style: TextStyle(color: p.textPrimary, fontSize: 14, fontWeight: FontWeight.w500),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'SenseVoiceSmall · ${S.t('本机直连 BYOK', 'Local BYOK')}',
                          style: TextStyle(color: p.textSecondary, fontSize: 11.5),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: (ready ? p.onlineGreen : p.brandStart).withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      ready ? S.t('已就绪', 'Ready') : S.t('去配置', 'Setup'),
                      style: TextStyle(
                        color: ready ? p.onlineGreen : p.brandStart,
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
          Divider(height: 1, color: p.border),
          _toggleRow(
            p,
            icon: LucideIcons.send,
            title: S.t('语音松手自动发送', 'Auto-send after voice'),
            subtitle: S.t('关闭则先填入输入框二次校对', 'Off: fill composer first'),
            value: voice.autoSend,
            onChanged: (v) => voice.saveConfig(autoSend: v),
          ),
          Divider(height: 1, color: p.border),
          _toggleRow(
            p,
            icon: LucideIcons.volume2,
            title: S.t('回复完成语音播报', 'Speak Completed Replies'),
            subtitle: voice.ttsHeadsetOnly
                ? S.t('仅佩戴耳机 / 蓝牙时播报', 'Headset / Bluetooth only')
                : S.t('全部音频输出均播报摘要', 'All audio outputs'),
            value: voice.ttsEnabled,
            onChanged: (v) => voice.saveConfig(ttsEnabled: v),
          ),
          Divider(height: 1, color: p.border),
          _toggleRow(
            p,
            icon: LucideIcons.bell,
            title: S.t('任务完成系统通知', 'Task Completion Alerts'),
            subtitle: S.t('切后台或长任务完成时弹出通知', 'Notify when background tasks finish'),
            value: prefs.taskNotificationsEnabled,
            onChanged: (v) => prefs.update(taskNotificationsEnabled: v),
          ),
        ],
      ),
    );
  }

  Widget _buildSystemEntryCard(
    BuildContext context,
    AppPalette p,
    AppPreferences prefs,
  ) =>
      ShadCard(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        radius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => const SystemConfigScreen()),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(
              children: [
                Icon(LucideIcons.slidersHorizontal, size: 17, color: p.textPrimary),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        S.t('系统配置与缓存维护', 'System, Sync & Storage'),
                        style: TextStyle(color: p.textPrimary, fontSize: 14, fontWeight: FontWeight.w500),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        S.t(
                          '刷新 ${prefs.syncIntervalSeconds}s · 首屏 ${prefs.initialMessageLimit} 条 · 缓存清理与诊断',
                          'Sync ${prefs.syncIntervalSeconds}s · Page ${prefs.initialMessageLimit} · Cache & Info',
                        ),
                        style: TextStyle(color: p.textSecondary, fontSize: 11.5),
                      ),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right_rounded, size: 18, color: p.textSecondary),
              ],
            ),
          ),
        ),
      );

  Widget _toggleRow(
    AppPalette p, {
    required IconData icon,
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) =>
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: [
            Icon(icon, size: 17, color: p.textPrimary),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: TextStyle(color: p.textPrimary, fontSize: 14, fontWeight: FontWeight.w500)),
                  const SizedBox(height: 2),
                  Text(subtitle, style: TextStyle(color: p.textSecondary, fontSize: 11.5)),
                ],
              ),
            ),
            ShadSwitch(value: value, onChanged: onChanged),
          ],
        ),
      );

  Widget _segmentRow<T>(
    AppPalette p, {
    required IconData icon,
    required String title,
    required T value,
    required List<(T, String)> options,
    required ValueChanged<T> onSelect,
  }) =>
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            Icon(icon, size: 17, color: p.textPrimary),
            const SizedBox(width: 10),
            Expanded(
              child: Text(title, style: TextStyle(color: p.textPrimary, fontSize: 14, fontWeight: FontWeight.w500)),
            ),
            Container(
              padding: const EdgeInsets.all(2.5),
              decoration: BoxDecoration(
                color: p.bg,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: p.border),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final opt in options)
                    GestureDetector(
                      onTap: () => onSelect(opt.$1),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 140),
                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                        decoration: BoxDecoration(
                          color: value == opt.$1 ? p.surfaceElevated : Colors.transparent,
                          borderRadius: BorderRadius.circular(7.5),
                        ),
                        child: Text(
                          opt.$2,
                          style: TextStyle(
                            color: value == opt.$1 ? p.textPrimary : p.textSecondary,
                            fontSize: 12,
                            fontWeight: value == opt.$1 ? FontWeight.w600 : FontWeight.w400,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      );

  Widget _buildFooter(AppPalette p) => Column(
        children: [
          Text(
            'MeshDesk · github.com/fjl-gj/meshdesk',
            style: TextStyle(
              color: p.textSecondary.withValues(alpha: 0.72),
              fontSize: 11.5,
              fontFamily: AppTheme.monoFamily,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            S.t('交流反馈 · 微信：VDAITOP', 'Contact · WeChat: VDAITOP'),
            style: TextStyle(
              color: p.textSecondary.withValues(alpha: 0.58),
              fontSize: 11,
            ),
          ),
        ],
      );
}
