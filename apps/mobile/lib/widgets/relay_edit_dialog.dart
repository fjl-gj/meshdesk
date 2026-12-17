import 'package:material_ui/material_ui.dart';
import '../app_theme.dart';
import '../models/relay_server.dart';
import '../services/relay_repository.dart';

Future<RelayServer?> showRelayEditDialog(
  BuildContext context, {
  RelayServer? initial,
}) {
  final nameCtrl = TextEditingController(text: initial?.name ?? '');
  final urlCtrl = TextEditingController(text: initial?.url ?? '');
  final secCtrl = TextEditingController(text: initial?.secret ?? '');
  final proxyCtrl = TextEditingController(
    text: initial?.ghProxy ?? 'https://dl.meshdeskai.com/',
  );
  var isCloudMode = (initial?.secret.trim().startsWith('mdk1.') ?? false) ||
      (initial?.url.contains('meshdeskai.com') ?? false);
  RelayProbeResult? diag;
  var testing = false;

  return showDialog<RelayServer>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        final p = ctx.palette;
        Future<void> runTest() async {
          setState(() {
            testing = true;
            diag = null;
          });
          final res = await RelayRepository.probe(RelayServer(
            id: 'tmp',
            name: nameCtrl.text.trim(),
            url: urlCtrl.text.trim(),
            secret: secCtrl.text.trim(),
            ghProxy: proxyCtrl.text.trim(),
          ));
          if (!ctx.mounted) return;
          setState(() {
            testing = false;
            diag = res;
          });
        }

        return AlertDialog(
          title: Text(initial == null ? '添加云端中继' : '编辑云端中继'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment<bool>(value: false, label: Text('Self-Host 自建')),
                    ButtonSegment<bool>(value: true, label: Text('官方云中继')),
                  ],
                  selected: {isCloudMode},
                  onSelectionChanged: (sel) {
                    final cloud = sel.first;
                    setState(() {
                      isCloudMode = cloud;
                      if (cloud) {
                        if (nameCtrl.text.trim().isEmpty) nameCtrl.text = 'MeshDesk Cloud';
                        if (urlCtrl.text.trim().isEmpty) urlCtrl.text = 'https://relay.meshdeskai.com';
                      }
                    });
                  },
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: nameCtrl,
                  decoration: InputDecoration(
                    labelText: '名称',
                    hintText: isCloudMode ? 'MeshDesk Cloud' : '如 腾讯云上海',
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: urlCtrl,
                  decoration: InputDecoration(
                    labelText: '中继地址',
                    hintText: isCloudMode ? 'https://relay.meshdeskai.com' : 'http://服务器IP:9443',
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: secCtrl,
                  obscureText: true,
                  decoration: InputDecoration(
                    labelText: isCloudMode ? '官方凭证（mdk1.*）' : '通道口令（Secret）',
                    hintText: isCloudMode ? '粘贴 mdk1. 开头托管凭证' : '用于查节点与远程更新',
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: proxyCtrl,
                  decoration: const InputDecoration(labelText: 'GitHub 镜像前缀', hintText: '留空直连'),
                ),
                if (diag != null || testing) ...[
                  const SizedBox(height: 10),
                  Text(
                    testing
                        ? '正在握手诊断...'
                        : '${diag!.latencyMs != null ? '${diag!.latencyMs}ms · ' : ''}${diag!.diagnosis}',
                    style: TextStyle(
                      fontSize: 12,
                      color: testing
                          ? p.textSecondary
                          : (diag!.online ? p.onlineGreen : p.danger),
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: testing ? null : runTest, child: const Text('测试连接')),
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
            FilledButton(
              onPressed: () {
                final url = urlCtrl.text.trim();
                if (url.isEmpty) return;
                final name = nameCtrl.text.trim();
                Navigator.pop(
                  ctx,
                  RelayServer(
                    id: initial?.id ?? 'relay_${DateTime.now().microsecondsSinceEpoch}',
                    name: name.isEmpty ? url : name,
                    url: url,
                    secret: secCtrl.text.trim(),
                    ghProxy: proxyCtrl.text.trim(),
                  ),
                );
              },
              child: const Text('保存'),
            ),
          ],
        );
      },
    ),
  );
}
