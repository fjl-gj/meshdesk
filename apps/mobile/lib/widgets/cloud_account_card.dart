import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../services/cloud_account_service.dart';
import '../services/device_repository.dart';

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
    _acct.ensureLoaded();
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _openAuthSheet() async {
    final emailCtrl = TextEditingController();
    final otpCtrl = TextEditingController();
    final passCtrl = TextEditingController();
    var mode = 'login';
    var busy = false;
    final p = context.palette;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: p.bg,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) {
          final needOtp = mode != 'login';
          return SafeArea(
            top: false,
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                16,
                14,
                16,
                MediaQuery.of(ctx).viewInsets.bottom + 20,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        mode == 'register'
                            ? S.t('创建 MeshDesk 账号', 'Create Account')
                            : mode == 'reset'
                                ? S.t('重置账号密码', 'Reset Password')
                                : S.t('登录 MeshDesk 账号', 'Sign In'),
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: p.textPrimary,
                        ),
                      ),
                      Wrap(
                        spacing: 6,
                        children: [
                          for (final m in [
                            ('login', S.t('登录', 'Sign In')),
                            ('register', S.t('注册', 'Sign Up')),
                            ('reset', S.t('忘记密码', 'Reset')),
                          ])
                            ChoiceChip(
                              label: Text(m.$2, style: const TextStyle(fontSize: 12)),
                              selected: mode == m.$1,
                              onSelected: (_) => setS(() => mode = m.$1),
                            ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: emailCtrl,
                    keyboardType: TextInputType.emailAddress,
                    decoration: InputDecoration(
                      labelText: S.t('邮箱地址', 'Email'),
                      border: const OutlineInputBorder(),
                    ),
                  ),
                  if (needOtp) ...[
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: otpCtrl,
                            keyboardType: TextInputType.number,
                            maxLength: 6,
                            decoration: InputDecoration(
                              counterText: '',
                              labelText: S.t('6 位验证码', '6-digit code'),
                              border: const OutlineInputBorder(),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        OutlinedButton(
                          onPressed: busy
                              ? null
                              : () async {
                                  final em = emailCtrl.text.trim();
                                  if (em.isEmpty) {
                                    _snack(S.t('请输入邮箱', 'Enter email'));
                                    return;
                                  }
                                  setS(() => busy = true);
                                  try {
                                    await _acct.requestCode(
                                      em,
                                      purpose: mode == 'reset' ? 'reset' : 'register',
                                    );
                                    _snack(S.t('验证码已发送，请查收邮箱', 'Verification code sent'));
                                  } catch (e) {
                                    _snack(e.toString().replaceFirst('Exception: ', ''));
                                  } finally {
                                    if (ctx.mounted) setS(() => busy = false);
                                  }
                                },
                          child: Text(S.t('获取验证码', 'Send Code')),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 10),
                  TextField(
                    controller: passCtrl,
                    obscureText: true,
                    decoration: InputDecoration(
                      labelText: needOtp
                          ? S.t('设置密码（至少 8 位）', 'New Password (8+ chars)')
                          : S.t('密码', 'Password'),
                      border: const OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 14),
                  FilledButton(
                    onPressed: busy
                        ? null
                        : () async {
                            setS(() => busy = true);
                            try {
                              if (mode == 'register') {
                                await _acct.register(emailCtrl.text, otpCtrl.text, passCtrl.text);
                              } else if (mode == 'reset') {
                                await _acct.resetPassword(emailCtrl.text, otpCtrl.text, passCtrl.text);
                              } else {
                                await _acct.login(emailCtrl.text, passCtrl.text);
                              }
                              if (ctx.mounted) Navigator.of(ctx).pop();
                              _snack(S.t('账号登录成功', 'Signed in'));
                            } catch (e) {
                              _snack(e.toString().replaceFirst('Exception: ', ''));
                            } finally {
                              if (ctx.mounted) setS(() => busy = false);
                            }
                          },
                    child: Text(
                      busy
                          ? S.t('处理中...', 'Working...')
                          : mode == 'register'
                              ? S.t('创建账号并登录', 'Create Account')
                              : mode == 'reset'
                                  ? S.t('重置并登录', 'Reset & Sign In')
                                  : S.t('登录', 'Sign In'),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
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
                FilledButton(
                  onPressed: _openAuthSheet,
                  child: Text(S.t('登录 / 注册', 'Sign In')),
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
