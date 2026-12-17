import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../services/app_updater.dart';
import '../services/native_bridge.dart';
import 'release_update_dialog.dart';

class UpdateCheckCard extends StatefulWidget {
  const UpdateCheckCard({super.key});

  @override
  State<UpdateCheckCard> createState() => _UpdateCheckCardState();
}

class _UpdateCheckCardState extends State<UpdateCheckCard>
    with WidgetsBindingObserver {
  final _proxyCtrl = TextEditingController(text: AppUpdater.defaultGhProxy);
  bool _useMirror = AppUpdater.defaultUseMirror;
  bool _showMirrorConfig = false;
  bool _checking = false;
  bool _downloading = false;
  bool _isForeground = true;
  double? _progress;
  String? _status;
  CachedApkInfo? _cachedApk;
  AppReleaseInfo? _knownUpdate;
  String? _pendingInstallPath;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refreshVersion();
    _loadSavedProxy();
    _scanCachedApk();
    final memo = AppUpdater.recentReleaseInfo;
    if (memo != null && memo.hasUpdate) {
      _knownUpdate = memo;
    }
  }

  Future<void> _refreshVersion() async {
    await AppUpdater.resolveCurrentVersion();
    if (mounted) setState(() {});
  }

  Future<void> _loadSavedProxy() async {
    final saved = await AppUpdater.loadGhProxy();
    if (mounted) _proxyCtrl.text = saved;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _proxyCtrl.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _isForeground = state == AppLifecycleState.resumed;
    if (_isForeground) {
      if (_pendingInstallPath != null) {
        final path = _pendingInstallPath!;
        _pendingInstallPath = null;
        _triggerInstall(path);
      } else {
        _scanCachedApk();
      }
    }
  }

  Future<void> _scanCachedApk() async {
    final cached = await AppUpdater.findCachedUpdate();
    if (!mounted) return;
    setState(() => _cachedApk = cached);
  }

  Future<void> _triggerInstall(String path) async {
    try {
      await AppUpdater.installLocalApk(path);
      if (!mounted) return;
      setState(() => _status = S.t(
            '已唤起系统安装器（如取消安装，可随时点击下方直接重装）',
            'System installer opened. You can reinstall anytime below if cancelled.',
          ));
    } catch (e) {
      if (!mounted) return;
      setState(() => _status = S.t(
            '拉起安装器失败：${e.toString().replaceFirst('Exception: ', '')}',
            'Failed to launch installer: ${e.toString().replaceFirst('Exception: ', '')}',
          ));
    }
  }

  Future<void> _clearCache() async {
    await AppUpdater.clearCachedApks();
    if (!mounted) return;
    setState(() {
      _cachedApk = null;
      _pendingInstallPath = null;
      _status = S.t('已清理安装包缓存', 'Installer cache cleared');
    });
  }

  Future<void> _check({bool forceRefresh = true}) async {
    setState(() {
      _checking = true;
      _status = S.t('正在并发测速多条线路...', 'Racing mirrors & GitHub...');
    });
    final sw = Stopwatch()..start();
    try {
      final info = await AppUpdater.checkLatest(
        useMirror: _useMirror,
        ghProxy: _proxyCtrl.text.trim(),
        forceRefresh: forceRefresh,
      );
      sw.stop();
      if (!mounted) return;
      setState(() {
        _checking = false;
        _knownUpdate = info.hasUpdate ? info : null;
      });
      final via = info.sourceLabel.isNotEmpty ? ' · ${info.sourceLabel}' : '';
      if (!info.hasUpdate) {
        final bridgeHigher = AppUpdater.isNewer(info.bridgeVersion, AppUpdater.currentVersion);
        final detail = bridgeHigher
            ? S.t(
                '移动端已是最新 v${AppUpdater.currentVersion}（最新 Release ${info.tagName} · 桌面端有 v${info.bridgeVersion} 更新$via）',
                'Mobile is up to date v${AppUpdater.currentVersion} (Release ${info.tagName} · Desktop v${info.bridgeVersion} available$via)',
              )
            : S.t(
                '当前已是最新版本 (v${AppUpdater.currentVersion}$via · ${sw.elapsedMilliseconds}ms)',
                'Already up to date (v${AppUpdater.currentVersion}$via · ${sw.elapsedMilliseconds}ms)',
              );
        setState(() => _status = detail);
        return;
      }
      setState(() => _status = null);
      await _promptInstallOrDownload(info);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _checking = false;
        _status = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _promptInstallOrDownload(AppReleaseInfo info) async {
    final hasCached = info.cachedApkPath != null;
    final go = await _showReleaseDialog(info, hasCached);
    if (go == true && mounted) {
      if (hasCached) {
        await _triggerInstall(info.cachedApkPath!);
      } else {
        await _downloadAndInstall(info);
      }
    }
  }
  Future<bool?> _showReleaseDialog(AppReleaseInfo info, bool hasCached) {
    return showDialog<bool>(
      context: context,
      builder: (_) => ReleaseUpdateDialog(info: info, hasCached: hasCached),
    );
  }

  Future<void> _downloadAndInstall(AppReleaseInfo info) async {
    setState(() {
      _downloading = true;
      _progress = 0;
      _status = S.t(
        '正在连接下载 v${info.mobileVersion}...',
        'Connecting to download v${info.mobileVersion}...',
      );
    });
    try {
      final path = await AppUpdater.downloadApk(
        info,
        onProgress: (rec, total) {
          if (!mounted) return;
          final recMb = (rec / 1048576).toStringAsFixed(1);
          if (total > 0) {
            final totMb = (total / 1048576).toStringAsFixed(1);
            final pct = (rec / total).clamp(0.0, 1.0);
            setState(() {
              _progress = pct;
              _status = S.t(
                '正在下载 v${info.mobileVersion}：$recMb / $totMb MB (${(pct * 100).round()}%)',
                'Downloading v${info.mobileVersion}: $recMb / $totMb MB (${(pct * 100).round()}%)',
              );
            });
          } else {
            setState(() {
              _progress = null;
              _status = S.t(
                '正在下载 v${info.mobileVersion}：已下载 $recMb MB',
                'Downloading v${info.mobileVersion}: $recMb MB',
              );
            });
          }
        },
      );
      await _scanCachedApk();
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _progress = 1;
      });
      if (_isForeground) {
        await _triggerInstall(path);
      } else {
        _pendingInstallPath = path;
        setState(() => _status = S.t(
              'v${info.mobileVersion} 已下载完成，回到应用即可直接安装',
              'v${info.mobileVersion} downloaded. Return to the app to install.',
            ));
        await NativeBridge.notifyTask(
          S.t('MeshDesk v${info.mobileVersion} 已下载完成', 'MeshDesk v${info.mobileVersion} Ready'),
          S.t(
            '安装包已就绪，点回应用直接安装（无需重新下载）',
            'APK is ready. Tap to install immediately.',
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _progress = null;
        _status = S.t(
          '更新中断：${e.toString().replaceFirst('Exception: ', '')}',
          'Update interrupted: ${e.toString().replaceFirst('Exception: ', '')}',
        );
      });
    }
  }
  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final cached = _cachedApk;
    return ShadCard(
      padding: const EdgeInsets.all(16),
      radius: BorderRadius.circular(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(LucideIcons.arrowDownToLine, color: p.textPrimary, size: 18),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  S.t(
                    '在线更新 · v${AppUpdater.currentVersion}',
                    'Updates · v${AppUpdater.currentVersion}',
                  ),
                  style: TextStyle(color: p.textPrimary, fontSize: 14.5, fontWeight: FontWeight.w600),
                ),
              ),
              ShadButton.outline(
                size: ShadButtonSize.sm,
                enabled: !(_checking || _downloading),
                onPressed: () => _check(),
                child: Text(
                  _checking
                      ? S.t('检查中...', 'Checking...')
                      : (_downloading
                          ? S.t('下载中...', 'Downloading...')
                          : S.t('检查更新', 'Check')),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () => setState(() => _showMirrorConfig = !_showMirrorConfig),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  Icon(LucideIcons.globe, size: 14.5, color: p.textSecondary),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      _useMirror
                          ? S.t('国内镜像加速已开启', 'GitHub Mirror: ON')
                          : S.t('直连 GitHub 官方源', 'GitHub Direct'),
                      style: TextStyle(color: p.textSecondary, fontSize: 12.5),
                    ),
                  ),
                  Text(
                    _showMirrorConfig ? S.t('收起', 'Hide') : S.t('镜像设置', 'Mirror'),
                    style: TextStyle(color: p.brandStart, fontSize: 12, fontWeight: FontWeight.w500),
                  ),
                  Icon(
                    _showMirrorConfig ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                    size: 16,
                    color: p.brandStart,
                  ),
                ],
              ),
            ),
          ),
          if (_showMirrorConfig) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        S.t('启用国内 GitHub 镜像加速', 'GitHub Mirror Acceleration'),
                        style: TextStyle(color: p.textPrimary, fontSize: 13),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        S.t('按版本缓存与断点续传，切后台不重下', 'Versioned cache & resumable downloads'),
                        style: TextStyle(color: p.textSecondary, fontSize: 11.5),
                      ),
                    ],
                  ),
                ),
                ShadSwitch(
                  value: _useMirror,
                  enabled: !_downloading,
                  onChanged: (v) {
                    AppUpdater.invalidateCache();
                    setState(() => _useMirror = v);
                  },
                ),
              ],
            ),
            if (_useMirror) ...[
              const SizedBox(height: 10),
              ShadInput(
                controller: _proxyCtrl,
                enabled: !_downloading,
                onChanged: (v) {
                  AppUpdater.invalidateCache();
                  AppUpdater.saveGhProxy(v);
                },
                placeholder: Text(S.t(
                  '加速/代理地址 (https://dl.meshdeskai.com/)',
                  'Mirror URL (e.g. https://dl.meshdeskai.com/)',
                )),
                style: TextStyle(
                  color: p.textPrimary,
                  fontSize: 12.5,
                  fontFamily: AppTheme.monoFamily,
                  fontFamilyFallback: AppTheme.fontFallback,
                ),
              ),
            ],
          ],
          if (_knownUpdate != null && cached == null && !_downloading) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
              decoration: BoxDecoration(
                color: p.brandStart.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: p.brandStart.withValues(alpha: 0.35)),
              ),
              child: Row(
                children: [
                  Icon(LucideIcons.sparkles, size: 15, color: p.brandStart),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      S.t(
                        '发现新版本 v${_knownUpdate!.mobileVersion}${_knownUpdate!.sourceLabel.isNotEmpty ? ' · ${_knownUpdate!.sourceLabel}' : ''}',
                        'New v${_knownUpdate!.mobileVersion} available',
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: p.textPrimary,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  ShadButton(
                    size: ShadButtonSize.sm,
                    onPressed: () => _promptInstallOrDownload(_knownUpdate!),
                    child: Text(S.t('查看更新', 'Update')),
                  ),
                ],
              ),
            ),
          ],
          if (cached != null && !_downloading) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
              decoration: BoxDecoration(
                color: p.surfaceElevated,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: p.border),
              ),
              child: Row(
                children: [
                  Icon(LucideIcons.circleCheck, size: 16, color: p.onlineGreen),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      S.t(
                        'v${cached.version} 已下载 (${(cached.sizeBytes / 1048576).toStringAsFixed(1)} MB)',
                        'v${cached.version} cached (${(cached.sizeBytes / 1048576).toStringAsFixed(1)} MB)',
                      ),
                      style: TextStyle(color: p.textPrimary, fontSize: 12, fontWeight: FontWeight.w500),
                    ),
                  ),
                  ShadButton(
                    size: ShadButtonSize.sm,
                    onPressed: () => _triggerInstall(cached.filePath),
                    child: Text(S.t('直接安装', 'Install')),
                  ),
                  const SizedBox(width: 4),
                  ShadButton.ghost(
                    size: ShadButtonSize.sm,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    onPressed: _clearCache,
                    child: Icon(LucideIcons.trash2, size: 15, color: p.textSecondary),
                  ),
                ],
              ),
            ),
          ],
          if (_downloading) ...[
            const SizedBox(height: 10),
            ShadProgress(value: _progress, minHeight: 5),
          ],
          if (_status != null) ...[
            const SizedBox(height: 8),
            Text(_status!, style: TextStyle(color: p.textSecondary, fontSize: 12)),
          ],
        ],
      ),
    );
  }
}
