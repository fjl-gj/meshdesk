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
    text: initial?.ghProxy ?? 'https://gh-proxy.org/',
  );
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
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(labelText: '名称', hintText: '如 腾讯云上海'),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: urlCtrl,
                  decoration: const InputDecoration(labelText: '中继地址', hintText: 'http://服务器IP:9443'),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: secCtrl,
                  obscureText: true,
                  decoration: const InputDecoration(labelText: '通道口令（Secret）', hintText: '用于查节点与远程更新'),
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
