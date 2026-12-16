import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../services/cloud_account_service.dart';
import '../services/device_repository.dart';
import 'cloud_auth_sheet.dart';

class CloudAccountCard extends StatefulWidget {
  const CloudAccountCard({super.key, required this.repo});
  final DeviceRepository repo;

  @override
  State<CloudAccountCard> createState() => _CloudAccountCardState();
}

class _CloudAccountCardState extends State<CloudAccountCard> {
  final _acct = CloudAccountService.instance;

  @override
  void initState() {
    super.initState();
    _acct.ensureLoaded().then((_) {
      if (_acct.isLoggedIn) _acct.refresh();
    });
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _openAuthSheet() async {
    final ok = await showCloudAuthSheet(context);
    if (ok && mounted) {
      _snack(S.t('账号登录成功', 'Signed in'));
    }
  }

  Future<void> _openVaultDialog({required bool upload}) async {
    final ctrl = TextEditingController();
    var busy = false;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Text(upload
              ? S.t('加密上传主机列表', 'Upload Encrypted Vault')
              : S.t('解密恢复主机列表', 'Restore Encrypted Vault')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                S.t(
                  '同步口令仅在本机用于 PBKDF2 + AES-256-GCM 加解密，与网页版互通，服务器无法解密。',
                  'Passphrase is used locally for PBKDF2 + AES-256-GCM and is compatible with Web PWA.',
                ),
                style: const TextStyle(fontSize: 12),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: ctrl,
                obscureText: true,
                decoration: InputDecoration(
                  labelText: S.t('同步口令（至少 8 位）', 'Sync Passphrase (8+ chars)'),
                  border: const OutlineInputBorder(),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: busy ? null : () => Navigator.of(ctx).pop(),
              child: Text(S.t('取消', 'Cancel')),
            ),
            FilledButton(
              onPressed: busy
                  ? null
                  : () async {
                      setS(() => busy = true);
                      try {
                        if (upload) {
                          final hosts = widget.repo.exportVaultHosts();
                          final v = await _acct.uploadVault(ctrl.text, hosts);
                          if (ctx.mounted) Navigator.of(ctx).pop();
                          _snack(S.t('加密备份成功 (v$v)', 'Backed up (v$v)'));
                        } else {
                          final hosts = await _acct.restoreVault(ctrl.text);
                          final n = await widget.repo.mergeVaultHosts(hosts);
                          if (ctx.mounted) Navigator.of(ctx).pop();
                          _snack(S.t('已恢复 $n 台主机配置', 'Restored $n hosts'));
                        }
                      } catch (e) {
                        _snack(e.toString().replaceFirst('Exception: ', ''));
                      } finally {
                        if (ctx.mounted) setS(() => busy = false);
                      }
                    },
              child: Text(busy
                  ? S.t('处理中...', 'Working...')
                  : upload
                      ? S.t('加密上传', 'Upload')
                      : S.t('解密恢复', 'Restore')),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _openRedeemDialog() async {
    final ctrl = TextEditingController();
    var busy = false;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Text(S.t('兑换体验码 / 卡密', 'Redeem Early Code')),
          content: TextField(
            controller: ctrl,
            decoration: const InputDecoration(
              labelText: 'MDK-XXXX-XXXX',
              border: OutlineInputBorder(),
            ),
          ),
          actions: [
            TextButton(
              onPressed: busy ? null : () => Navigator.of(ctx).pop(),
              child: Text(S.t('取消', 'Cancel')),
            ),
            FilledButton(
              onPressed: busy
                  ? null
                  : () async {
                      setS(() => busy = true);
                      try {
                        await _acct.redeemCode(ctrl.text);
                        if (ctx.mounted) Navigator.of(ctx).pop();
                        _snack(S.t('兑换成功，已签发官方凭证', 'Redeemed successfully'));
                      } catch (e) {
                        _snack(e.toString().replaceFirst('Exception: ', ''));
                      } finally {
                        if (ctx.mounted) setS(() => busy = false);
                      }
                    },
              child: Text(S.t('确认兑换', 'Redeem')),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return ListenableBuilder(
      listenable: _acct,
      builder: (context, _) {
        if (!_acct.isLoggedIn) {
          return ShadCard(
            padding: const EdgeInsets.all(14),
            radius: BorderRadius.circular(14),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        S.t('MeshDesk 云端账号（可选）', 'MeshDesk Cloud Account'),
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: p.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        S.t(
                          '登录后可零知识加密同步主机列表、跨设备与网页版互通。',
                          'Sign in for zero-knowledge encrypted host sync across devices.',
                        ),
                        style: TextStyle(fontSize: 12, color: p.textSecondary),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                ElevatedButton(
                  onPressed: _openAuthSheet,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Theme.of(context).brightness == Brightness.dark
                        ? const Color(0xFFFAFAFA)
                        : const Color(0xFF14191F),
                    foregroundColor: Theme.of(context).brightness == Brightness.dark
                        ? const Color(0xFF09090B)
                        : Colors.white,
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  ),
                  child: Text(S.t('登录', 'Sign In')),
                ),
              ],
            ),
          );
        }
        final email = (_acct.user?['email'] as String?) ?? '';
        final plan = ((_acct.user?['plan'] as String?) ?? 'free').toUpperCase();
        final activeCount =
            _acct.tokens.where((t) => t['status'] == 'active').length;
        return ShadCard(
          padding: const EdgeInsets.all(14),
          radius: BorderRadius.circular(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          email,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: p.textPrimary,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '$plan · Vault v${_acct.vaultVersion} · $activeCount ${S.t("张有效凭证", "active tokens")}',
                          style: TextStyle(fontSize: 12, color: p.textSecondary),
                        ),
                      ],
                    ),
                  ),
                  TextButton(
                    onPressed: () async {
                      await _acct.logout();
                      _snack(S.t('已退出云端账号', 'Signed out'));
                    },
                    child: Text(
                      S.t('退出', 'Sign Out'),
                      style: TextStyle(color: p.danger),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton(
                    onPressed: () => _openVaultDialog(upload: true),
                    child: Text(S.t('加密上传', 'Upload Vault')),
                  ),
                  OutlinedButton(
                    onPressed: () => _openVaultDialog(upload: false),
                    child: Text(S.t('解密恢复', 'Restore Vault')),
                  ),
                  OutlinedButton(
                    onPressed: _openRedeemDialog,
                    child: Text(S.t('兑换体验码', 'Redeem Code')),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}
