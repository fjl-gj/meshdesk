import 'package:material_ui/material_ui.dart';
import '../app_theme.dart';
import '../services/app_updater.dart';

class UpdateCheckCard extends StatefulWidget {
  const UpdateCheckCard({super.key});

  @override
  State<UpdateCheckCard> createState() => _UpdateCheckCardState();
}

class _UpdateCheckCardState extends State<UpdateCheckCard> {
  bool _useMirror = true;
  bool _checking = false;
  bool _downloading = false;
  double? _progress;
  String? _status;

  Future<void> _check() async {
    setState(() {
      _checking = true;
      _status = null;
    });
    try {
      final info = await AppUpdater.checkLatest(useMirror: _useMirror);
      if (!mounted) return;
      setState(() => _checking = false);
      if (!info.hasUpdate) {
        setState(() => _status = '当前已是最新版本 (v${AppUpdater.currentVersion})');
        return;
      }
      final go = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('发现新版本 ${info.tagName}'),
          content: SingleChildScrollView(child: Text(info.notes)),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('稍后'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('立即下载并安装'),
            ),
          ],
        ),
      );
      if (go == true && mounted) {
        await _downloadAndInstall(info.apkUrl, info.tagName);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _checking = false;
        _status = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _downloadAndInstall(String url, String tag) async {
    setState(() {
      _downloading = true;
      _progress = 0;
      _status = '正在连接下载 $tag...';
    });
    try {
      await AppUpdater.downloadAndInstall(
        url,
        onProgress: (rec, total) {
          if (!mounted) return;
          final recMb = (rec / 1048576).toStringAsFixed(1);
          if (total > 0) {
            final totMb = (total / 1048576).toStringAsFixed(1);
            final pct = (rec / total).clamp(0.0, 1.0);
            setState(() {
              _progress = pct;
              _status = '正在下载 $tag：$recMb / $totMb MB (${(pct * 100).round()}%)';
            });
          } else {
            setState(() {
              _progress = null;
              _status = '正在下载 $tag：已下载 $recMb MB';
            });
          }
        },
      );
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _progress = 1;
        _status = '下载完成，已唤起系统安装器';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _progress = null;
        _status = '更新失败：${e.toString().replaceFirst('Exception: ', '')}';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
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
                    Text('App 内直接流式下载并安装最新 APK', style: TextStyle(color: p.textSecondary, fontSize: 11)),
                  ],
                ),
              ),
              Switch(
                value: _useMirror,
                onChanged: _downloading ? null : (v) => setState(() => _useMirror = v),
              ),
            ],
          ),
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
