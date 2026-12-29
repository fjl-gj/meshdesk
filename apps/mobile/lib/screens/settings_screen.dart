import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../app_theme.dart';
import '../widgets/preference_rows.dart';
import '../l10n/app_strings.dart';
import '../services/app_preferences.dart';
import '../services/app_updater.dart';
import '../services/cloud_account_service.dart';
import '../services/device_repository.dart';
import '../services/dock_alert_center.dart';
import '../services/official_connector.dart';
import '../services/prompt_template_store.dart';
import '../services/relay_repository.dart';
import '../services/voice_service.dart';
import '../widgets/cloud_account_card.dart';
import '../widgets/cloud_auth_sheet.dart';
import '../widgets/gradient_button.dart';
import '../widgets/prompt_template_sheet.dart';
import '../widgets/update_check_card.dart';
import 'relay_manage_screen.dart';
import 'system_config_screen.dart';
import 'voice_settings_screen.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.repo, this.relayRepo, this.embedded = false});

  final DeviceRepository repo;
  final RelayRepository? relayRepo;
  final bool embedded;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  @override
  void initState() {
    super.initState();
    PromptTemplateStore.instance.ensureLoaded();
    CloudAccountService.instance.ensureLoaded();
  }

  void _openUpdateSheet(BuildContext context) {
    final p = context.palette;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: p.bg,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (_) => SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsets.fromLTRB(16, 12, 16, MediaQuery.of(context).viewInsets.bottom + 20),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 36,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 14),
                  decoration: BoxDecoration(color: p.border, borderRadius: BorderRadius.circular(999)),
                ),
                const UpdateCheckCard(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  bool _accountOpen = false;

  Future<void> _openAccountSheet(BuildContext context) async {
    if (_accountOpen) return;
    _accountOpen = true;
    try {
      await _showAccount(context);
    } finally {
      _accountOpen = false;
    }
  }

  Future<void> _showAccount(BuildContext context) async {
    final cloud = CloudAccountService.instance;
    final recovering = cloud.restoring || cloud.retryPending;
    await cloud.ensureLoaded();
    if (!context.mounted) return;
    if (!cloud.isLoggedIn && cloud.retryPending) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(S.t('暂时无法验证账号，联网后将重试', 'Cannot verify account. Will retry when online.'))),
      );
      return;
    }
    if (!cloud.isLoggedIn) {
      final ok = await showCloudAuthSheet(context);
      if (ok && context.mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(S.t('账号登录成功', 'Signed in'))));
      }
      if (!ok ||
          !context.mounted ||
          !cloud.isLoggedIn ||
          cloud.vaultVersion == 0 ||
          widget.repo.exportVaultHosts().isNotEmpty) {
        return;
      }
    } else if (!recovering) {
      cloud.refresh();
    }
    final p = context.palette;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: p.bg,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (_) => SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsets.fromLTRB(16, 12, 16, MediaQuery.of(context).viewInsets.bottom + 20),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 36,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 14),
                  decoration: BoxDecoration(color: p.border, borderRadius: BorderRadius.circular(999)),
                ),
                CloudAccountCard(repo: widget.repo, relayRepo: widget.relayRepo),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final voice = VoiceService.instance;
    final prefs = AppPreferences.instance;
    final tpl = PromptTemplateStore.instance;
    final alerts = DockAlertCenter.instance;
    final cloud = CloudAccountService.instance;
    final listenables = <Listenable>[
      widget.repo,
      if (widget.relayRepo != null) widget.relayRepo!,
      AppStrings.instance,
      voice,
      prefs,
      tpl,
      alerts,
      cloud,
    ];
    return ListenableBuilder(
      listenable: Listenable.merge(listenables),
      builder: (context, _) {
        final relayCount = widget.relayRepo?.relays.length ?? 0;
        final updTag = alerts.availableUpdateTag;
        final isShortScreen = MediaQuery.sizeOf(context).height < 720;
        final sectionGap = isShortScreen ? 6.0 : 9.0;
        final bottomPad = widget.embedded
            ? context.dockInset
            : MediaQuery.paddingOf(context).bottom + 16;
        return Scaffold(
          appBar: AppBar(automaticallyImplyLeading: !widget.embedded, title: Text(S.t('设置', 'Settings'))),
          body: Padding(
            padding: EdgeInsets.only(bottom: bottomPad),
            child: ListView(
              physics: const ClampingScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _buildBrandCard(context, p, updTag),
                    SizedBox(height: sectionGap),
                    _sectionLabel(p, S.t('外观与语言', 'APPEARANCE')),
                    const SizedBox(height: 4),
                    ShadCard(
                      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 6),
                      radius: BorderRadius.circular(AppLayout.panelRadius),
                      child: Column(
                        children: [
                          preferenceChoice<ThemeMode>(
                            p,
                            icon: LucideIcons.palette,
                            title: S.t('外观主题', 'Theme'),
                            value: widget.repo.themeMode,
                            options: [
                              (ThemeMode.dark, S.t('深色', 'Dark')),
                              (ThemeMode.light, S.t('浅色', 'Light')),
                              (ThemeMode.system, S.t('自动', 'Auto')),
                            ],
                            onSelect: widget.repo.setThemeMode,
                          ),
                          Divider(height: 4, color: p.border),
                          preferenceChoice<AppLanguage>(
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
                        ],
                      ),
                    ),
                    SizedBox(height: sectionGap),
                    _sectionLabel(p, S.t('AI 与工作流', 'AI & WORKFLOW')),
                    const SizedBox(height: 4),
                    ShadCard(
                      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 2),
                      radius: BorderRadius.circular(AppLayout.panelRadius),
                      child: Column(
                        children: [
                          preferenceRow(
                            p,
                            icon: LucideIcons.mic,
                            title: S.t('语音助手', 'Voice Assistant'),
                            subtitle: S.t('云语音、额度与播报设置', 'Cloud voice, usage & playback'),
                            badge: voice.custom
                                ? S.t('自定义', 'Custom')
                                : voice.loggedIn
                                ? S.t('云语音', 'Cloud')
                                : S.t('请登录', 'Sign in'),
                            badgeColor: voice.isConfigured ? p.onlineGreen : p.brandStart,
                            onTap: () => Navigator.of(context)
                                .push(MaterialPageRoute(builder: (_) => const VoiceSettingsScreen())),
                          ),
                          Divider(height: 1, color: p.border),
                          preferenceRow(
                            p,
                            icon: LucideIcons.sparkles,
                            title: S.t('快捷指令模板', 'Prompt Templates'),
                            subtitle: S.t('自定义对话快捷栏指令与排序', 'Customize quick chat prompts & order'),
                            trailingText: S.t('${tpl.templates.length} 条', '${tpl.templates.length}'),
                            onTap: () => showPromptTemplateSheet(context),
                          ),
                        ],
                      ),
                    ),
                    SizedBox(height: sectionGap),
                    _sectionLabel(p, S.t('偏好与系统', 'SYSTEM')),
                    const SizedBox(height: 4),
                    ShadCard(
                      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 2),
                      radius: BorderRadius.circular(AppLayout.panelRadius),
                      child: Column(
                        children: [
                          preferenceRow(
                            p,
                            icon: LucideIcons.slidersHorizontal,
                            title: S.t('通用、动线与缓存', 'General, Navigation & Cache'),
                            subtitle: S.t('启动页、通知、同步间隔与缓存维护', 'Start tab, alerts, sync interval & cache'),
                            onTap: () =>
                                Navigator.of(context)
                                    .push(MaterialPageRoute(builder: (_) => const SystemConfigScreen())),
                          ),
                          if (widget.relayRepo != null) ...[
                            Divider(height: 1, color: p.border),
                            preferenceRow(
                              p,
                              icon: LucideIcons.cloud,
                              title: S.t('云端中继网络', 'Cloud Relays'),
                              subtitle: S.t('管理中继节点、测速与同步', 'Manage relay nodes, probe & sync'),
                              trailingText: S.t('$relayCount 个', '$relayCount'),
                              onTap: () => Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) =>
                                      RelayManageScreen(repo: widget.relayRepo!, deviceRepo: widget.repo),
                                ),
                              ),
                            ),
                          ],
                          Divider(height: 1, color: p.border),
                          preferenceRow(
                            p,
                            icon: LucideIcons.download,
                            title: S.t('检查更新与镜像', 'Updates & Mirror'),
                            subtitle: updTag != null
                                ? S.t('发现新版本 $updTag', 'Update available: $updTag')
                                : S.t(
                                    '当前 v${AppUpdater.currentVersion}',
                                    'Current v${AppUpdater.currentVersion}',
                                  ),
                            badge: updTag != null ? S.t('有更新', 'New') : null,
                            badgeColor: p.brandStart,
                            onTap: () => _openUpdateSheet(context),
                          ),
                        ],
                      ),
                    ),
                    SizedBox(height: sectionGap),
                    _buildFooter(p),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _sectionLabel(AppPalette p, String text) => Padding(
    padding: const EdgeInsets.only(left: 4),
    child: Text(
      text,
      style: TextStyle(
        color: p.textSecondary,
        fontSize: 13,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.4,
      ),
    ),
  );

  Widget _buildBrandCard(BuildContext context, AppPalette p, String? updTag) {
    final cloud = CloudAccountService.instance;
    final loggedIn = cloud.isLoggedIn;
    final hosts = widget.repo.exportVaultHosts();
    final synced = cloud.matchesBackup(hosts);
    final confirmedBackup = loggedIn && !cloud.retryPending && !cloud.restoring &&
        cloud.vaultVersion > 0 && hosts.isNotEmpty && synced == true;
    final email = (cloud.user?['email'] as String?) ?? '';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
      decoration: BoxDecoration(
        gradient: p.panelWash,
        border: Border.all(color: p.border),
        borderRadius: BorderRadius.circular(AppLayout.panelRadius),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () => _openAccountSheet(context),
        child: Row(
          children: [
            const BrandLogoMark(size: 40),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        'MeshDesk Go',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: p.textPrimary, fontSize: 15, fontWeight: FontWeight.w700),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6.5, vertical: 1.5),
                        decoration: BoxDecoration(
                          color: p.surfaceElevated,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: p.border),
                        ),
                        child: Text(
                          'v${AppUpdater.currentVersion}',
                          style: TextStyle(
                            color: p.textSecondary,
                            fontSize: 10,
                            fontFamily: AppTheme.monoFamily,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 1),
                  Text(
                    loggedIn && email.isNotEmpty
                        ? email
                        : S.t('登录 MeshDesk 账号 · 加密云同步', 'Sign in for MeshDesk Cloud & E2EE Sync'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: p.textSecondary, fontSize: 13),
                  ),
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: !loggedIn
                    ? p.solid
                    : confirmedBackup
                    ? p.onlineGreen.withValues(alpha: 0.14)
                    : p.textPrimary.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                cloud.retryPending
                    ? S.t('待重试', 'Retry')
                    : cloud.restoring
                    ? S.t('验证中', 'Checking')
                    : !loggedIn
                    ? S.t('登录', 'Sign in')
                    : cloud.vaultVersion == 0
                    ? S.t('未备份', 'No backup')
                    : hosts.isEmpty
                    ? S.t('待恢复', 'Restore')
                    : synced == true
                    ? S.t('已同步', 'Synced')
                    : synced == false
                    ? S.t('待同步', 'Pending')
                    : S.t('已登录', 'Signed in'),
                style: TextStyle(
                  color: !loggedIn
                      ? Colors.white
                      : confirmedBackup
                      ? p.onlineGreen
                      : p.textSecondary,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _openRepository() async {
    const url = 'https://github.com/${AppUpdater.repoSlug}';
    try {
      await OfficialConnector.open(context, url);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: SelectableText(S.t('请用浏览器打开 $url', 'Open $url in your browser'))));
    }
  }

  Widget _buildFooter(AppPalette p) => Column(
    children: [
      TextButton.icon(
        onPressed: _openRepository,
        icon: const Icon(LucideIcons.externalLink, size: 14),
        label: Text(S.t('访问 GitHub 仓库', 'View on GitHub')),
        style: TextButton.styleFrom(foregroundColor: p.textSecondary),
      ),
      Text(
        S.t('交流反馈 · 微信：VDAITOP', 'Contact · WeChat: VDAITOP'),
        style: TextStyle(color: p.textSecondary, fontSize: 13),
      ),
    ],
  );
}
