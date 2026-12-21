import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../services/cloud_account_service.dart';
import '../services/device_repository.dart';
import '../services/relay_repository.dart';
import '../services/vault_preferences.dart';
import 'cloud_auth_sheet.dart';

class CloudAccountCard extends StatefulWidget {
  const CloudAccountCard({super.key, required this.repo, this.relayRepo});
  final RelayRepository? relayRepo;
  final DeviceRepository repo;

  @override
  State<CloudAccountCard> createState() => _CloudAccountCardState();
}

class _CloudAccountCardState extends State<CloudAccountCard> {
  final _acct = CloudAccountService.instance;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          _acct.isLoggedIn &&
          _acct.vaultVersion > 0 &&
          widget.repo.isLoaded &&
          widget.repo.exportVaultHosts().isEmpty) {
        _openVaultDialog(upload: false);
      }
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

  Future<bool> _confirm(String message, String label) async {
    if (!mounted) return false;
    return await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            content: Text(message),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: Text(S.t('取消', 'Cancel'))),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(label)),
            ],
          ),
        ) ??
        false;
  }

  Future<void> _openVaultDialog({required bool upload}) async {
    if (upload && (!widget.repo.isLoaded || widget.repo.exportVaultHosts().isEmpty)) {
      _snack(S.t('本机没有可备份的主机，请先配对或恢复', 'Pair or restore a host before backing up.'));
      return;
    }
    final generation = _acct.generation;
    final archives = upload ? <Map<String, dynamic>>[] : await _acct.history();
    if (!mounted || generation != _acct.generation) return;
    var selection = 0;
    var includePreferences = false;
    String? problem;
    final ctrl = TextEditingController();
    var busy = false;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          scrollable: true,
          title: Text(
            upload
                ? S.t('加密上传主机列表', 'Upload Encrypted Vault')
                : S.t('解密恢复主机列表', 'Restore Encrypted Vault'),
          ),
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
              if (archives.isNotEmpty)
                DropdownButton<int>(
                  isExpanded: true,
                  value: selection,
                  items: [
                    DropdownMenuItem(value: 0, child: Text(S.t('云端最新备份', 'Latest cloud backup'))),
                    for (int i = 0; i < archives.length; i++)
                      DropdownMenuItem(
                        value: i + 1,
                        child: Text('${S.t("本机历史备份", "Local backup")} v${archives[i]["version"]}'),
                      ),
                  ],
                  onChanged: busy ? null : (v) => setS(() => selection = v ?? 0),
                ),
              CheckboxListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                value: includePreferences,
                title: Text(
                  S.t('包含置顶、提醒、模板与偏好设置', 'Include pins, alerts, templates and preferences'),
                ),
                onChanged: busy ? null : (v) => setS(() => includePreferences = v ?? false),
              ),
              const SizedBox(height: 10),
              TextField(
                enabled: !busy,
                controller: ctrl,
                obscureText: true,
                decoration: InputDecoration(
                  errorText: problem,
                  errorMaxLines: 3,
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
                        _acct.checkSession(generation);
                        final pass = ctrl.text;
                        if (upload) {
                          final hosts = widget.repo.exportVaultHosts();
                          final settings = includePreferences
                              ? await VaultPreferences.export()
                              : null;
                          _acct.checkSession(generation);
                          final v = await _acct.uploadVault(
                            pass,
                            hosts,
                            preferences: settings,
                            confirm: (diff) async {
                              if (!ctx.mounted) return false;
                              return _confirm(
                                S.t(
                                  '将替换 ${_acct.user?["email"]} 的云端主机列表。新增 ${diff.added} 台，更新 ${diff.updated} 台，移除 ${diff.removed} 台。原备份在本机保留最近 3 版。',
                                  'Replace the cloud host list for ${_acct.user?["email"]}? Add ${diff.added}, update ${diff.updated}, remove ${diff.removed}. Up to 3 prior versions are kept locally.',
                                ),
                                S.t('确认上传', 'Upload'),
                              );
                            },
                          );
                          if (v == 0) return;
                          if (ctx.mounted) Navigator.of(ctx).pop();
                          _snack(S.t('加密备份成功 (v$v)', 'Backed up (v$v)'));
                        } else {
                          final data = await _acct.readVault(
                            pass,
                            archive: selection == 0 ? null : archives[selection - 1],
                          );
                          if (!ctx.mounted) return;
                          _acct.checkSession(generation);
                          final n = await widget.repo.mergeVaultHosts(data.hosts);
                          _acct.checkSession(generation);
                          if (includePreferences) {
                            await VaultPreferences.restore(data.extra['mobilePrefs']);
                          }
                          if (ctx.mounted) Navigator.of(ctx).pop();
                          final skipped = data.hosts.length - n;
                          _snack(
                            skipped == 0
                                ? S.t('已恢复 $n 台主机配置', 'Restored $n hosts')
                                : S.t(
                                    '已恢复 $n 台，跳过 $skipped 台冲突或无效的主机',
                                    'Restored $n, skipped $skipped conflicting or invalid hosts',
                                  ),
                          );
                        }
                      } catch (e) {
                        problem = e is Exception && e.toString().startsWith('Exception: ')
                            ? e.toString().substring(11)
                            : S.t('请检查网络、同步口令和备份内容', 'Check connection, passphrase and backup.');
                      } finally {
                        if (ctx.mounted) setS(() => busy = false);
                      }
                    },
              child: Text(
                busy
                    ? S.t('处理中...', 'Working...')
                    : upload
                    ? S.t('加密上传', 'Upload')
                    : S.t('解密恢复', 'Restore'),
              ),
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
                        final generation = _acct.generation;
                        final result = await _acct.redeemCode(ctrl.text);
                        if (ctx.mounted) Navigator.of(ctx).pop();
                        _snack(S.t('兑换成功，已签发官方凭证', 'Redeemed successfully'));
                        final record = result['token'];
                        final secret = record is Map ? record['token'] : null;
                        final repo = widget.relayRepo;
                        final url = _acct.relayUrl;
                        if (repo != null &&
                            secret is String &&
                            secret.startsWith('mdk1.') &&
                            Uri.tryParse(url)?.scheme == 'https' &&
                            await _confirm(
                              S.t(
                                '将新凭证应用到 $url？这会替换本机该通道的旧凭证。',
                                'Apply the new credential to $url and replace its local credential?',
                              ),
                              S.t('应用', 'Apply'),
                            )) {
                          _acct.checkSession(generation);
                          await repo.mergeFromBridge([
                            {'url': url, 'secret': secret},
                          ]);
                          _snack(S.t('已应用官方凭证', 'Credential applied'));
                        }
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
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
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
        final activeCount = _acct.tokens.where((t) => t['status'] == 'active').length;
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
                      try {
                        await _acct.logout();
                        if (context.mounted) Navigator.of(context).pop();
                      } catch (_) {
                        _snack(S.t('本地退出失败，请重试', 'Failed to sign out locally. Try again.'));
                      }
                    },
                    child: Text(S.t('退出', 'Sign Out'), style: TextStyle(color: p.danger)),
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
