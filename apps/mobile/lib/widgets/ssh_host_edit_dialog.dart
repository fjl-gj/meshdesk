import 'package:material_ui/material_ui.dart';
import '../l10n/app_strings.dart';
import '../models/ssh_host.dart';

Future<SshHostProfile?> showSshHostEditDialog(
  BuildContext context, {
  SshHostProfile? existing,
}) async {
  final nameCtrl = TextEditingController(text: existing?.name ?? '');
  final hostCtrl = TextEditingController(text: existing?.host ?? '');
  final portCtrl = TextEditingController(text: '${existing?.port ?? 22}');
  final userCtrl = TextEditingController(text: existing?.username ?? 'root');
  final secretCtrl = TextEditingController(text: existing?.secret ?? '');
  final passCtrl = TextEditingController(text: existing?.passphrase ?? '');
  var authType = existing?.authType ?? SshAuthType.password;
  var obscure = true;

  final res = await showDialog<SshHostProfile>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) => AlertDialog(
        title: Text(existing == null
            ? S.t('添加 SSH 主机', 'Add SSH Host')
            : S.t('编辑 SSH 主机', 'Edit SSH Host')),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameCtrl,
                decoration: InputDecoration(
                  labelText: S.t('备注名称', 'Display Name'),
                  hintText: S.t('如：阿里云测试机', 'e.g. Prod VPS'),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    flex: 3,
                    child: TextField(
                      controller: hostCtrl,
                      decoration: InputDecoration(
                        labelText: S.t('主机 IP / 域名', 'Host / IP'),
                        hintText: '1.2.3.4',
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: portCtrl,
                      keyboardType: TextInputType.number,
                      decoration: InputDecoration(
                        labelText: S.t('端口', 'Port'),
                        isDense: true,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                controller: userCtrl,
                decoration: InputDecoration(
                  labelText: S.t('用户名', 'Username'),
                  hintText: 'root',
                  isDense: true,
                ),
              ),
              const SizedBox(height: 10),
              SegmentedButton<SshAuthType>(
                segments: [
                  ButtonSegment(
                    value: SshAuthType.password,
                    label: Text(S.t('密码', 'Password'), style: const TextStyle(fontSize: 12)),
                  ),
                  ButtonSegment(
                    value: SshAuthType.privateKey,
                    label: Text(S.t('私钥 PEM', 'Private Key'), style: const TextStyle(fontSize: 12)),
                  ),
                ],
                selected: {authType},
                onSelectionChanged: (v) => setLocal(() => authType = v.first),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: secretCtrl,
                obscureText: authType == SshAuthType.password ? obscure : false,
                minLines: authType == SshAuthType.privateKey ? 3 : 1,
                maxLines: authType == SshAuthType.privateKey ? 5 : 1,
                decoration: InputDecoration(
                  labelText: authType == SshAuthType.password
                      ? S.t('登录密码（本机加密保存）', 'Password (encrypted locally)')
                      : S.t('SSH 私钥内容 (-----BEGIN ...)', 'PEM Private Key'),
                  isDense: true,
                  suffixIcon: authType == SshAuthType.password
                      ? IconButton(
                          icon: Icon(
                            obscure ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                            size: 18,
                          ),
                          onPressed: () => setLocal(() => obscure = !obscure),
                        )
                      : null,
                ),
              ),
              if (authType == SshAuthType.privateKey) ...[
                const SizedBox(height: 8),
                TextField(
                  controller: passCtrl,
                  obscureText: true,
                  decoration: InputDecoration(
                    labelText: S.t('私钥口令（可选）', 'Passphrase (optional)'),
                    isDense: true,
                  ),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(S.t('取消', 'Cancel')),
          ),
          FilledButton(
            onPressed: () {
              if (hostCtrl.text.trim().isEmpty) return;
              Navigator.of(ctx).pop(SshHostProfile(
                id: existing?.id ?? '',
                name: nameCtrl.text.trim(),
                host: hostCtrl.text.trim(),
                port: int.tryParse(portCtrl.text.trim()) ?? 22,
                username: userCtrl.text.trim().isEmpty ? 'root' : userCtrl.text.trim(),
                authType: authType,
                secret: secretCtrl.text,
                passphrase: passCtrl.text,
              ));
            },
            child: Text(S.t('保存', 'Save')),
          ),
        ],
      ),
    ),
  );
  nameCtrl.dispose();
  hostCtrl.dispose();
  portCtrl.dispose();
  userCtrl.dispose();
  secretCtrl.dispose();
  passCtrl.dispose();
  return res;
}
