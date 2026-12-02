import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:material_ui/material_ui.dart';
import '../app_theme.dart';
import '../services/app_updater.dart';
import '../services/native_bridge.dart';

class UpdateCheckCard extends StatefulWidget {
  const UpdateCheckCard({super.key});

  @override
  State<UpdateCheckCard> createState() => _UpdateCheckCardState();
}

class _UpdateCheckCardState extends State<UpdateCheckCard>
    with WidgetsBindingObserver {
  final _proxyCtrl = TextEditingController(text: AppUpdater.defaultGhProxy);
  bool _useMirror = true;
  bool _checking = false;
  bool _downloading = false;
  bool _isForeground = true;
  double? _progress;
  String? _status;
  CachedApkInfo? _cachedApk;
  String? _pendingInstallPath;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadSavedProxy();
    _scanCachedApk();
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
    if (_isForeground && _pendingInstallPath != null) {
      final path = _pendingInstallPath!;
      _pendingInstallPath = null;
      _triggerInstall(path);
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
      setState(() => _status = '已唤起系统安装器（如取消安装，可随时点击下方直接重装）');
    } catch (e) {
      if (!mounted) return;
      setState(() => _status = '拉起安装器失败：${e.toString().replaceFirst('Exception: ', '')}');
    }
  }

  Future<void> _clearCache() async {
    await AppUpdater.clearCachedApks();
    if (!mounted) return;
    setState(() {
      _cachedApk = null;
      _pendingInstallPath = null;
      _status = '已清理安装包缓存';
    });
  }

  Future<void> _check() async {
    setState(() {
      _checking = true;
      _status = null;
    });
    try {
      final info = await AppUpdater.checkLatest(
        useMirror: _useMirror,
        ghProxy: _proxyCtrl.text.trim(),
      );
      if (!mounted) return;
      setState(() => _checking = false);
      if (!info.hasUpdate) {
        setState(() => _status = '当前已是最新版本 (v${AppUpdater.currentVersion})');
        return;
      }
      final hasCached = info.cachedApkPath != null;
      final go = await _showReleaseDialog(info, hasCached);
      if (go == true && mounted) {
        if (hasCached) {
          await _triggerInstall(info.cachedApkPath!);
        } else {
          await _downloadAndInstall(info);
        }
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _checking = false;
        _status = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }
  Future<bool?> _showReleaseDialog(AppReleaseInfo info, bool hasCached) {
    final p = context.palette;
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('发现新版本 v${info.mobileVersion}'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 280),
          child: SingleChildScrollView(
            child: MarkdownBody(
              data: info.notes,
              styleSheet: MarkdownStyleSheet(
                p: TextStyle(color: p.textPrimary, fontSize: 13.5, height: 1.5),
                h3: TextStyle(color: p.textPrimary, fontSize: 14.5, fontWeight: FontWeight.w700),
                listBullet: TextStyle(color: p.textSecondary, fontSize: 13.5),
                code: TextStyle(
                  color: p.brandStart,
                  backgroundColor: p.surfaceElevated,
                  fontSize: 12.5,
                ),
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('稍后'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(hasCached ? '直接安装（已下载）' : '立即下载并安装'),
          ),
        ],
      ),
    );
  }

  Future<void> _downloadAndInstall(AppReleaseInfo info) async {
    setState(() {
      _downloading = true;
      _progress = 0;
      _status = '正在连接下载 v${info.mobileVersion}...';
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
              _status = '正在下载 v${info.mobileVersion}：$recMb / $totMb MB (${(pct * 100).round()}%)';
            });
          } else {
            setState(() {
              _progress = null;
              _status = '正在下载 v${info.mobileVersion}：已下载 $recMb MB';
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
        setState(() => _status = 'v${info.mobileVersion} 已下载完成，回到应用即可直接安装');
        await NativeBridge.notifyTask(
          'MeshDesk v${info.mobileVersion} 已下载完成',
          '安装包已就绪，点回应用直接安装（无需重新下载）',
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _progress = null;
        _status = '更新中断：${e.toString().replaceFirst('Exception: ', '')}';
      });
    }
  }
  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final cached = _cachedApk;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: p.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.system_update_rounded, color: p.brandStart, size: 20),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  '在线更新 · v${AppUpdater.currentVersion}',
                  style: TextStyle(color: p.textPrimary, fontSize: 15, fontWeight: FontWeight.w700),
                ),
              ),
              TextButton(
                onPressed: (_checking || _downloading) ? null : _check,
                child: Text(_checking ? '检查中...' : (_downloading ? '下载中...' : '检查更新')),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('使用国内 GitHub 镜像加速', style: TextStyle(color: p.textPrimary, fontSize: 13)),
                    Text('支持按版本缓存与断点续传，切后台不重下', style: TextStyle(color: p.textSecondary, fontSize: 11)),
                  ],
                ),
              ),
              Switch(
                value: _useMirror,
                onChanged: _downloading ? null : (v) => setState(() => _useMirror = v),
              ),
            ],
          ),
          if (_useMirror) ...[
            const SizedBox(height: 8),
            TextField(
              controller: _proxyCtrl,
              enabled: !_downloading,
              onChanged: AppUpdater.saveGhProxy,
              style: TextStyle(color: p.textPrimary, fontSize: 12.5),
              decoration: InputDecoration(
                isDense: true,
                labelText: '加速/代理地址',
                hintText: AppUpdater.defaultGhProxy,
                contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              ),
            ),
          ],
          if (cached != null && !_downloading) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: p.surfaceElevated,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: p.brandStart.withValues(alpha: 0.35)),
              ),
              child: Row(
                children: [
                  Icon(Icons.download_done_rounded, size: 18, color: p.onlineGreen),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'v${cached.version} 已下载 (${(cached.sizeBytes / 1048576).toStringAsFixed(1)} MB)',
                      style: TextStyle(color: p.textPrimary, fontSize: 12.5, fontWeight: FontWeight.w600),
                    ),
                  ),
                  FilledButton(
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: () => _triggerInstall(cached.filePath),
                    child: const Text('直接安装', style: TextStyle(fontSize: 12)),
                  ),
                  const SizedBox(width: 4),
                  IconButton(
                    icon: Icon(Icons.delete_outline_rounded, size: 18, color: p.textSecondary),
                    tooltip: '清理缓存',
                    visualDensity: VisualDensity.compact,
                    onPressed: _clearCache,
                  ),
                ],
              ),
            ),
          ],
          if (_downloading) ...[
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(value: _progress, minHeight: 5),
            ),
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
