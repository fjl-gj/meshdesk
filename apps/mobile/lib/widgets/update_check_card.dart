import 'package:material_ui/material_ui.dart';
import '../app_theme.dart';
import '../services/app_updater.dart';
import '../services/official_connector.dart';

class UpdateCheckCard extends StatefulWidget {
  const UpdateCheckCard({super.key});

  @override
  State<UpdateCheckCard> createState() => _UpdateCheckCardState();
}

class _UpdateCheckCardState extends State<UpdateCheckCard> {
  bool _useMirror = true;
  bool _checking = false;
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
              child: const Text('下载更新 APK'),
            ),
          ],
        ),
      );
      if (go == true && mounted) {
        await OfficialConnector.open(context, info.apkUrl);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _checking = false;
        _status = e.toString().replaceFirst('Exception: ', '');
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
                  style: TextStyle(
                    color: p.textPrimary,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              TextButton(
                onPressed: _checking ? null : _check,
                child: Text(_checking ? '检查中...' : '检查更新'),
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
                    Text(
                      '使用国内 GitHub 镜像加速',
                      style: TextStyle(color: p.textPrimary, fontSize: 13),
                    ),
                    Text(
                      '通过 gh-proxy.org 加速下载最新 APK',
                      style: TextStyle(color: p.textSecondary, fontSize: 11),
                    ),
                  ],
                ),
              ),
              Switch(
                value: _useMirror,
                onChanged: (v) => setState(() => _useMirror = v),
              ),
            ],
          ),
          if (_status != null)
            Text(
              _status!,
              style: TextStyle(color: p.textSecondary, fontSize: 12),
            ),
        ],
      ),
    );
  }
}
