import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../app_theme.dart';
import '../widgets/preference_rows.dart';
import '../l10n/app_strings.dart';
import '../services/app_preferences.dart';
import '../services/session_stream_manager.dart';
import '../services/app_updater.dart';
import '../services/device_info_service.dart';
import '../services/workspace_prefs.dart';

enum _WatchMode { starred, running, continuous }

class SystemConfigScreen extends StatefulWidget {
  const SystemConfigScreen({super.key});

  @override
  State<SystemConfigScreen> createState() => _SystemConfigScreenState();
}

class _SystemConfigScreenState extends State<SystemConfigScreen> {
  ClientDeviceMeta? _meta;
  String? _statusMsg;

  @override
  void initState() {
    super.initState();
    WorkspacePrefs.instance.ensureLoaded();
    DeviceInfoService.getMeta().then((m) {
      if (mounted) setState(() => _meta = m);
    });
  }

  void _flash(String msg) {
    if (!mounted) return;
    setState(() => _statusMsg = msg);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _selectWatchMode(_WatchMode mode) async {
    final prefs = AppPreferences.instance;
    if (mode == _WatchMode.continuous) {
      if (prefs.keepWatching) return;
      final enable = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(S.t('常驻监听所有设备', 'Keep watching all PCs')),
          content: Text(
            S.t(
              '空闲时也监听所有已配对电脑的新任务和审批。后台会保留一条通知，可能增加耗电和流量。系统限制运行时长，超时后请重新打开应用。',
              'Listen for tasks and approvals on all paired PCs, even when idle. A notification stays visible in the background. This may use more battery and data. Reopen the app if Android stops monitoring.',
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(S.t('取消', 'Cancel'))),
            TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text(S.t('开启', 'Enable'))),
          ],
        ),
      );
      if (!mounted || enable != true) return;
    }
    await prefs.update(
      backgroundTasks: mode != _WatchMode.starred,
      keepWatching: mode == _WatchMode.continuous,
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final prefs = AppPreferences.instance;
    final ws = WorkspacePrefs.instance;
    return ListenableBuilder(
      listenable: Listenable.merge([prefs, ws, AppStrings.instance]),
      builder: (context, _) => Scaffold(
        appBar: AppBar(title: Text(S.t('通用、动线与缓存', 'General, Navigation & Cache'))),
        body: ListView(
          physics: const ClampingScrollPhysics(),
          padding: EdgeInsets.fromLTRB(16, 6, 16, MediaQuery.paddingOf(context).bottom + 16),
          children: [
            _label(p, S.t('启动与动线', 'NAVIGATION & ALERTS')),
            const SizedBox(height: 4),
            ShadCard(
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 6),
              radius: BorderRadius.circular(AppLayout.panelRadius),
              child: Column(
                children: [
                  preferenceChoice<StartTabPref>(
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
                  Divider(height: 4, color: p.border),
                  preferenceChoice<bool>(
                    p,
                    icon: LucideIcons.folderKanban,
                    title: S.t('会话默认视图', 'Session View'),
                    value: prefs.defaultProjectsView,
                    options: [(true, S.t('项目', 'Projects')), (false, S.t('最近', 'Recent'))],
                    onSelect: (v) => prefs.update(defaultProjectsView: v),
                  ),
                  Divider(height: 4, color: p.border),
                  Row(
                    children: [
                      Icon(LucideIcons.bell, size: 17, color: p.textPrimary),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          S.t('任务完成系统通知', 'Task Completion Alerts'),
                          style: TextStyle(
                            color: p.textPrimary,
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                      ShadSwitch(
                        value: prefs.taskNotificationsEnabled,
                        onChanged: (v) => prefs.update(taskNotificationsEnabled: v),
                      ),
                    ],
                  ),
                  Divider(height: 4, color: p.border),
                  if (prefs.supportsIdleWatch)
                    preferenceChoice<_WatchMode>(
                      p,
                      icon: LucideIcons.activity,
                      title: S.t('后台任务监听', 'Task Watch'),
                      value: !prefs.backgroundTasks
                          ? _WatchMode.starred
                          : prefs.keepWatching
                          ? _WatchMode.continuous
                          : _WatchMode.running,
                      options: [
                        (_WatchMode.starred, S.t('仅星标', 'Starred')),
                        (_WatchMode.running, S.t('运行中', 'Running')),
                        (_WatchMode.continuous, S.t('常驻', 'Always')),
                      ],
                      onSelect: _selectWatchMode,
                    )
                  else
                    Row(
                      children: [
                        Icon(LucideIcons.activity, size: 17, color: p.textPrimary),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            S.t('后台监听所有运行中任务', 'Watch All Running Tasks in Background'),
                            style: TextStyle(
                              color: p.textPrimary,
                              fontSize: 14,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                        ShadSwitch(
                          value: prefs.backgroundTasks,
                          onChanged: (v) => prefs.update(backgroundTasks: v),
                        ),
                      ],
                    ),
                ],
              ),
            ),
            const SizedBox(height: 11),
            _label(p, S.t('同步与性能', 'SYNC & PERFORMANCE')),
            const SizedBox(height: 4),
            ShadCard(
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 6),
              radius: BorderRadius.circular(AppLayout.panelRadius),
              child: Column(
                children: [
                  preferenceChoice<int>(
                    p,
                    icon: LucideIcons.activity,
                    title: S.t('后台状态刷新', 'Sync Interval'),
                    value: prefs.syncIntervalSeconds,
                    options: const [(5, '5s'), (10, '10s'), (30, '30s')],
                    onSelect: (v) => prefs.update(syncIntervalSeconds: v),
                  ),
                  Divider(height: 4, color: p.border),
                  preferenceChoice<int>(
                    p,
                    icon: LucideIcons.listOrdered,
                    title: S.t('首屏加载条数', 'Initial Messages'),
                    value: prefs.initialMessageLimit,
                    options: const [(5, '5'), (15, '15'), (30, '30')],
                    onSelect: (v) => prefs.update(initialMessageLimit: v),
                  ),
                  Divider(height: 4, color: p.border),
                  Row(
                    children: [
                      Icon(LucideIcons.vibrate, size: 17, color: p.textPrimary),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          S.t('操作触感反馈', 'Haptic Feedback'),
                          style: TextStyle(
                            color: p.textPrimary,
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                      ShadSwitch(
                        value: prefs.hapticEnabled,
                        onChanged: (v) => prefs.update(hapticEnabled: v),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 11),
            _label(p, S.t('存储与缓存维护', 'STORAGE & CACHE')),
            const SizedBox(height: 4),
            ShadCard(
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 2),
              radius: BorderRadius.circular(AppLayout.panelRadius),
              child: Column(
                children: [
                  preferenceRow(
                    p,
                    icon: LucideIcons.trash2,
                    title: S.t('清理会话与草稿缓存', 'Clear Session & Draft Cache'),
                    subtitle: S.t('含本机验收标记。保留主机、密钥和偏好', 'Includes local review marks. Keeps hosts, keys and settings.'),
                    onTap: () async {
                      final n = await prefs.clearRuntimeCaches();
                      SessionStreamManager.clearInactiveHistory();
                      _flash(S.t('已清理 $n 项本地缓存', 'Cleared $n cached entries'));
                    },
                  ),
                  Divider(height: 1, color: p.border),
                  preferenceRow(
                    p,
                    icon: LucideIcons.eye,
                    title: S.t(
                      '恢复已隐藏会话 (${ws.hiddenSessions.length})',
                      'Restore Hidden Sessions (${ws.hiddenSessions.length})',
                    ),
                    subtitle: S.t('重新显示在列表里长按隐藏的会话', 'Unhide all sessions hidden from list'),
                    onTap: () async {
                      await ws.restoreAllHidden();
                      _flash(S.t('已恢复全部隐藏会话', 'Restored all hidden sessions'));
                    },
                  ),
                  Divider(height: 1, color: p.border),
                  preferenceRow(
                    p,
                    icon: LucideIcons.packageX,
                    title: S.t('清理安装包缓存', 'Clear APK Download Cache'),
                    subtitle: S.t('删除本地已下载的更新 APK 文件', 'Removes locally cached update APKs'),
                    onTap: () async {
                      await AppUpdater.clearCachedApks();
                      _flash(S.t('已清理安装包缓存', 'Cleared APK cache'));
                    },
                  ),
                ],
              ),
            ),
            const SizedBox(height: 11),
            ShadCard(
              padding: const EdgeInsets.symmetric(horizontal: 13),
              radius: BorderRadius.circular(AppLayout.panelRadius),
              child: Material(
                type: MaterialType.transparency,
                child: ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  childrenPadding: const EdgeInsets.only(bottom: 12),
                  title: Text(S.t('设备与协议诊断', 'Diagnostics'), style: AppLayout.item),
                  subtitle: Text(
                    _statusMsg ?? _meta?.displayName ?? 'Android',
                    style: AppLayout.detail.copyWith(
                      color: _statusMsg == null ? p.textSecondary : p.onlineGreen,
                    ),
                  ),
                  children: [
                    _kv(p, S.t('客户端版本', 'App Version'), 'v${AppUpdater.currentVersion}'),
                    _kv(p, S.t('当前设备', 'Device'), _meta?.displayName ?? 'Android'),
                    _kv(p, S.t('系统版本', 'OS'), _meta?.androidVer ?? '-'),
                    _kv(p, S.t('加密套件', 'Cipher'), 'X25519 + HKDF-SHA256 + AES-256-GCM'),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _label(AppPalette p, String t) => Padding(
    padding: const EdgeInsets.only(left: 4),
    child: Text(
      t,
      style: TextStyle(
        color: p.textSecondary,
        fontSize: 13,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.4,
      ),
    ),
  );

  Widget _kv(AppPalette p, String k, String v) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 2.5),
    child: Row(
      children: [
        Flexible(
          child: Text(k, style: AppLayout.detail.copyWith(color: p.textSecondary)),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            v,
            textAlign: TextAlign.right,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: p.textPrimary, fontSize: 12, fontFamily: AppTheme.monoFamily),
          ),
        ),
      ],
    ),
  );
}
