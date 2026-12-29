import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../models/remote_device.dart';
import '../models/ssh_host.dart';
import '../services/app_preferences.dart';
import '../services/device_repository.dart';
import '../services/direct_bridge_client.dart';
import '../services/ssh_host_repository.dart';
import '../widgets/ssh_host_edit_dialog.dart';
import 'terminal_session_screen.dart';

class TerminalHubScreen extends StatefulWidget {
  const TerminalHubScreen({
    super.key,
    required this.deviceRepo,
    this.embedded = true,
  });

  final DeviceRepository deviceRepo;
  final bool embedded;

  @override
  State<TerminalHubScreen> createState() => _TerminalHubScreenState();
}

class _TerminalHubScreenState extends State<TerminalHubScreen> {
  @override
  void initState() {
    super.initState();
    SshHostRepository.instance.ensureLoaded();
  }

  Future<void> _addOrEditSsh([SshHostProfile? existing]) async {
    final res = await showSshHostEditDialog(context, existing: existing);
    if (res == null) return;
    await SshHostRepository.instance.upsert(res);
    AppPreferences.instance.hapticLight();
  }

  void _openBridgeTerminal(RemoteDevice dev) {
    AppPreferences.instance.hapticLight();
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => TerminalSessionScreen.bridge(
          client: DirectBridgeClient(dev),
          title: '${dev.name} · Shell',
        ),
      ),
    );
  }

  void _openSshTerminal(SshHostProfile host) {
    AppPreferences.instance.hapticLight();
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => TerminalSessionScreen.ssh(host: host),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final sshRepo = SshHostRepository.instance;
    return ListenableBuilder(
      listenable: Listenable.merge([widget.deviceRepo, sshRepo, AppStrings.instance]),
      builder: (context, _) {
        final bridges = widget.deviceRepo.devices
            .where((d) => d.mode == ConnectionMode.directBridge && d.hasE2ee)
            .toList();
        final sshHosts = sshRepo.hosts;

        return Scaffold(
          appBar: AppBar(
            automaticallyImplyLeading: !widget.embedded,
            title: Text(S.t('终端', 'Terminal')),
            actions: [
              IconButton(
                tooltip: S.t('添加 SSH 主机', 'Add SSH Host'),
                onPressed: () => _addOrEditSsh(),
                icon: Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: p.surface,
                    borderRadius: BorderRadius.circular(11),
                    border: Border.all(color: p.border),
                  ),
                  child: Icon(Icons.add_rounded, size: 20, color: p.textPrimary),
                ),
              ),
              const SizedBox(width: 8),
            ],
          ),
          body: ListView(
            padding: EdgeInsets.fromLTRB(16, 10, 16, widget.embedded ? context.dockInset : 28),
            children: [
              _sectionLabel(p, S.t('本机穿透终端（免配置 E2EE）', 'BRIDGE E2EE SHELL')),
              const SizedBox(height: 6),
              if (bridges.isEmpty)
                _emptyCard(
                  p,
                  S.t('尚未绑定电脑端 MeshDesk，扫码配对后即可免配置穿透终端',
                      'Pair a MeshDesk desktop host to open zero-config E2EE shell'),
                )
              else
                ShadCard(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                  radius: BorderRadius.circular(16),
                  child: Column(
                    children: [
                      for (var i = 0; i < bridges.length; i++) ...[
                        if (i > 0) Divider(height: 1, color: p.border),
                        _hostRow(
                          p,
                          icon: LucideIcons.terminal,
                          accent: p.directAccent,
                          title: bridges[i].name,
                          subtitle: S.t('E2EE 加密穿透 · 无需公网 IP 与 SSH 密钥',
                              'Zero-config E2EE shell over Bridge tunnel'),
                          onTap: () => _openBridgeTerminal(bridges[i]),
                        ),
                      ],
                    ],
                  ),
                ),
              const SizedBox(height: 20),
              Row(
                children: [
                  Expanded(
                    child: _sectionLabel(p, S.t('标准 SSH 主机（VPS / Linux）', 'STANDARD SSH HOSTS')),
                  ),
                  TextButton.icon(
                    onPressed: () => _addOrEditSsh(),
                    icon: const Icon(LucideIcons.plus, size: 14),
                    label: Text(S.t('新增', 'Add'), style: const TextStyle(fontSize: 12)),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              if (sshHosts.isEmpty)
                _emptyCard(
                  p,
                  S.t('可添加任意 Linux VPS / 测试机，支持密码与私钥，凭据仅本机 AES-256 加密保存',
                      'Add any Linux VPS with password or PEM key (encrypted locally)'),
                )
              else
                ShadCard(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                  radius: BorderRadius.circular(16),
                  child: Column(
                    children: [
                      for (var i = 0; i < sshHosts.length; i++) ...[
                        if (i > 0) Divider(height: 1, color: p.border),
                        _hostRow(
                          p,
                          icon: LucideIcons.server,
                          accent: p.brandStart,
                          title: sshHosts[i].name,
                          subtitle:
                              '${sshHosts[i].addressLabel} · ${sshHosts[i].authType == SshAuthType.privateKey ? 'Key' : 'Pass'}',
                          onTap: () => _openSshTerminal(sshHosts[i]),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                tooltip: S.t('编辑', 'Edit'),
                                visualDensity: VisualDensity.compact,
                                onPressed: () => _addOrEditSsh(sshHosts[i]),
                                icon: Icon(LucideIcons.pencil, size: 15, color: p.textSecondary),
                              ),
                              IconButton(
                                tooltip: S.t('删除', 'Delete'),
                                visualDensity: VisualDensity.compact,
                                onPressed: () => sshRepo.remove(sshHosts[i].id),
                                icon: Icon(LucideIcons.trash2, size: 15, color: p.danger),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _sectionLabel(AppPalette p, String text) => Padding(
        padding: const EdgeInsets.only(left: 4),
        child: Text(
          text,
          style: TextStyle(
            color: p.textSecondary,
            fontSize: 13,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.4,
          ),
        ),
      );

  Widget _emptyCard(AppPalette p, String text) => ShadCard(
        padding: const EdgeInsets.all(14),
        radius: BorderRadius.circular(AppLayout.panelRadius),
        child: Text(text, style: TextStyle(color: p.textSecondary, fontSize: 13, height: 1.4)),
      );

  Widget _hostRow(
    AppPalette p, {
    required IconData icon,
    required Color accent,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
    Widget? trailing,
  }) =>
      InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(icon, size: 17, color: accent),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: p.textPrimary,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: p.textSecondary, fontSize: 13),
                    ),
                  ],
                ),
              ),
              if (trailing != null)
                trailing
              else
                Icon(Icons.chevron_right_rounded, size: 18, color: p.textSecondary),
            ],
          ),
        ),
      );
}
