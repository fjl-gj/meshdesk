import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../app_theme.dart';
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
          content: Text(S.t(
            '空闲时也监听所有已配对电脑的新任务和审批。后台会保留一条通知，可能增加耗电和流量。系统限制运行时长，超时后请重新打开应用。',
            'Listen for tasks and approvals on all paired PCs, even when idle. A notification stays visible in the background. This may use more battery and data. Reopen the app if Android stops monitoring.',
          )),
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
        appBar: AppBar(
          title: Text(S.t('通用、动线与缓存', 'General, Navigation & Cache')),
        ),
        body: ListView(
          physics: const ClampingScrollPhysics(),
          padding: EdgeInsets.fromLTRB(
            16,
            6,
            16,
            MediaQuery.paddingOf(context).bottom + 16,
          ),
          children: [
            _label(p, S.t('启动与动线', 'NAVIGATION & ALERTS')),
            const SizedBox(height: 4),
            ShadCard(
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 6),
              radius: BorderRadius.circular(14),
              child: Column(
                children: [
                  _segRow<StartTabPref>(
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
                  Divider(height: 10, color: p.border),
                  _segRow<bool>(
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
                  Divider(height: 10, color: p.border),
                  Row(
                    children: [
                      Icon(LucideIcons.bell, size: 17, color: p.textPrimary),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          S.t('任务完成系统通知', 'Task Completion Alerts'),
                          style: TextStyle(color: p.textPrimary, fontSize: 14, fontWeight: FontWeight.w500),
                        ),
                      ),
                      ShadSwitch(
                        value: prefs.taskNotificationsEnabled,
                        onChanged: (v) => prefs.update(taskNotificationsEnabled: v),
                      ),
                    ],
                  ),
                  Divider(height: 10, color: p.border),
                  if (prefs.supportsIdleWatch)
                    _segRow<_WatchMode>(
                      p,
                      icon: LucideIcons.activity,
                      title: S.t('后台任务监听', 'Task Watch'),
                      value: !prefs.backgroundTasks
                          ? _WatchMode.starred
                          : prefs.keepWatching ? _WatchMode.continuous : _WatchMode.running,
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
                            style: TextStyle(color: p.textPrimary, fontSize: 14, fontWeight: FontWeight.w500),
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
              radius: BorderRadius.circular(14),
              child: Column(
                children: [
                  _segRow<int>(
                    p,
                    icon: LucideIcons.activity,
                    title: S.t('后台状态刷新', 'Sync Interval'),
                    value: prefs.syncIntervalSeconds,
                    options: const [(5, '5s'), (10, '10s'), (30, '30s')],
                    onSelect: (v) => prefs.update(syncIntervalSeconds: v),
                  ),
                  Divider(height: 10, color: p.border),
                  _segRow<int>(
                    p,
                    icon: LucideIcons.listOrdered,
                    title: S.t('首屏加载条数', 'Initial Messages'),
                    value: prefs.initialMessageLimit,
                    options: const [(5, '5'), (15, '15'), (30, '30')],
                    onSelect: (v) => prefs.update(initialMessageLimit: v),
                  ),
                  Divider(height: 10, color: p.border),
                  Row(
                    children: [
                      Icon(LucideIcons.vibrate, size: 17, color: p.textPrimary),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          S.t('操作触感反馈', 'Haptic Feedback'),
                          style: TextStyle(color: p.textPrimary, fontSize: 14, fontWeight: FontWeight.w500),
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
              radius: BorderRadius.circular(14),
              child: Column(
                children: [
                  _actionRow(
                    p,
                    icon: LucideIcons.trash2,
                    title: S.t('清理会话与草稿缓存', 'Clear Session & Draft Cache'),
                    subtitle: S.t('不影响已绑定主机、密钥和偏好设置', 'Keeps paired hosts, keys & settings intact'),
                    onTap: () async {
                      final n = await prefs.clearRuntimeCaches();
                      SessionStreamManager.clearInactiveHistory();
                      _flash(S.t('已清理 $n 项本地缓存', 'Cleared $n cached entries'));
                    },
                  ),
                  Divider(height: 1, color: p.border),
                  _actionRow(
                    p,
                    icon: LucideIcons.eye,
                    title: S.t('恢复已隐藏会话 (${ws.hiddenSessions.length})', 'Restore Hidden Sessions (${ws.hiddenSessions.length})'),
                    subtitle: S.t('重新显示在列表里长按隐藏的会话', 'Unhide all sessions hidden from list'),
                    onTap: () async {
                      await ws.restoreAllHidden();
                      _flash(S.t('已恢复全部隐藏会话', 'Restored all hidden sessions'));
                    },
                  ),
                  Divider(height: 1, color: p.border),
                  _actionRow(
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
            _label(p, S.t('设备与协议诊断', 'DIAGNOSTICS')),
            const SizedBox(height: 4),
            ShadCard(
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
              radius: BorderRadius.circular(14),
              child: Column(
                children: [
                  _kv(p, S.t('客户端版本', 'App Version'), 'v${AppUpdater.currentVersion}'),
                  _kv(p, S.t('当前设备', 'Device'), _meta?.displayName ?? 'Android'),
                  _kv(p, S.t('系统版本', 'OS'), _meta?.androidVer ?? '-'),
                  _kv(p, S.t('加密套件', 'Cipher'), 'X25519 + HKDF-SHA256 + AES-256-GCM'),
                  if (_statusMsg != null) ...[
                    const SizedBox(height: 6),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        _statusMsg!,
                        style: TextStyle(color: p.onlineGreen, fontSize: 11.5),
                      ),
                    ),
                  ],
                ],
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
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.4,
          ),
        ),
      );

  Widget _actionRow(
    AppPalette p, {
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) =>
      InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 7.5),
          child: Row(
            children: [
              Icon(icon, size: 17, color: p.textPrimary),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: TextStyle(color: p.textPrimary, fontSize: 13.5, fontWeight: FontWeight.w500)),
                    const SizedBox(height: 1),
                    Text(subtitle, style: TextStyle(color: p.textSecondary, fontSize: 11)),
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded, size: 18, color: p.textSecondary),
            ],
          ),
        ),
      );

  Widget _kv(AppPalette p, String k, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2.5),
        child: Row(
          children: [
            Text(k, style: TextStyle(color: p.textSecondary, fontSize: 12.5)),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                v,
                textAlign: TextAlign.right,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: p.textPrimary,
                  fontSize: 12,
                  fontFamily: AppTheme.monoFamily,
                ),
              ),
            ),
          ],
        ),
      );

  Widget _segRow<T>(
    AppPalette p, {
    required IconData icon,
    required String title,
    required T value,
    required List<(T, String)> options,
    required ValueChanged<T> onSelect,
  }) =>
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          children: [
            Icon(icon, size: 17, color: p.textPrimary),
            const SizedBox(width: 10),
            Expanded(
              child: Text(title, style: TextStyle(color: p.textPrimary, fontSize: 13.5, fontWeight: FontWeight.w500)),
            ),
            Container(
              padding: const EdgeInsets.all(2),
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
                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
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
}
