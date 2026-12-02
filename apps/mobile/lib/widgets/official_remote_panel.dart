import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../app_theme.dart';
import '../models/remote_device.dart';
import '../services/link_parser.dart';
import 'device_card.dart';

class OfficialRemotePanel extends StatelessWidget {
  const OfficialRemotePanel({
    super.key,
    required this.devices,
    required this.onOpenUrl,
    required this.onScan,
    required this.onManualAdd,
    required this.onConnectDevice,
    required this.onTogglePin,
    required this.onEdit,
    required this.onCopyLink,
    required this.onDelete,
  });

  final List<RemoteDevice> devices;
  final ValueChanged<String> onOpenUrl;
  final VoidCallback onScan;
  final VoidCallback onManualAdd;
  final ValueChanged<RemoteDevice> onConnectDevice;
  final ValueChanged<RemoteDevice> onTogglePin;
  final ValueChanged<RemoteDevice> onEdit;
  final ValueChanged<RemoteDevice> onCopyLink;
  final ValueChanged<RemoteDevice> onDelete;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 108),
      children: [
        _OfficialEntryCard(
          icon: LucideIcons.qrCode,
          title: 'Codex 官方 Remote',
          subtitle: '扫描桌面端官方配对二维码直连，或打开 Codex 网页总控台',
          primaryLabel: '扫码官方 Remote',
          primaryIcon: LucideIcons.scanLine,
          onPrimary: onScan,
          secondaryLabel: '网页总控',
          onSecondary: () => onOpenUrl(LinkParser.codexRemoteUrl),
        ),
        const SizedBox(height: 10),
        _OfficialEntryCard(
          icon: LucideIcons.globe,
          title: 'Antigravity 官方账号远控',
          subtitle: '登录 Google 账号查看全部在线电脑实例与远程会话列表',
          primaryLabel: '账号登录总控台',
          primaryIcon: LucideIcons.externalLink,
          onPrimary: () => onOpenUrl(LinkParser.officialDashboardUrl),
          secondaryLabel: '扫码添加',
          onSecondary: onScan,
        ),
        const SizedBox(height: 18),
        Row(
          children: [
            Text(
              '已保存的官方远控 (${devices.length})',
              style: TextStyle(
                color: p.textSecondary,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
            const Spacer(),
            GestureDetector(
              onTap: onManualAdd,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(LucideIcons.link2, size: 13.5, color: p.brandStart),
                  const SizedBox(width: 4),
                  Text(
                    '粘贴链接',
                    style: TextStyle(
                      color: p.brandStart,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        if (devices.isEmpty)
          _EmptyOfficialListCard(p: p)
        else
          for (final device in devices)
            DeviceCard(
              device: device,
              onConnect: () => onConnectDevice(device),
              onTogglePin: () => onTogglePin(device),
              onEdit: () => onEdit(device),
              onCopyLink: () => onCopyLink(device),
              onDelete: () => onDelete(device),
            ),
      ],
    );
  }
}

class _OfficialEntryCard extends StatelessWidget {
  const _OfficialEntryCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.primaryLabel,
    required this.primaryIcon,
    required this.onPrimary,
    required this.secondaryLabel,
    required this.onSecondary,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final String primaryLabel;
  final IconData primaryIcon;
  final VoidCallback onPrimary;
  final String secondaryLabel;
  final VoidCallback onSecondary;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return ShadCard(
      padding: const EdgeInsets.all(14),
      radius: BorderRadius.circular(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: p.surfaceElevated,
                  borderRadius: BorderRadius.circular(9),
                  border: Border.all(color: p.border),
                ),
                child: Icon(icon, size: 17, color: p.textPrimary),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        color: p.textPrimary,
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: TextStyle(color: p.textSecondary, fontSize: 11.5),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: ShadButton(
                  size: ShadButtonSize.sm,
                  onPressed: onPrimary,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(primaryIcon, size: 14),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          primaryLabel,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12.5),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              ShadButton.outline(
                size: ShadButtonSize.sm,
                onPressed: onSecondary,
                child: Text(secondaryLabel, style: const TextStyle(fontSize: 12.5)),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _EmptyOfficialListCard extends StatelessWidget {
  const _EmptyOfficialListCard({required this.p});
  final AppPalette p;

  @override
  Widget build(BuildContext context) {
    return ShadCard(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
      radius: BorderRadius.circular(14),
      child: Column(
        children: [
          Icon(LucideIcons.radar, size: 22, color: p.textSecondary),
          const SizedBox(height: 8),
          Text(
            '暂无已保存的官方远控实例',
            style: TextStyle(
              color: p.textPrimary,
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '扫描 Codex / Antigravity 官方 Remote 二维码或粘贴链接后，将自动保存在这里方便一键直达',
            textAlign: TextAlign.center,
            style: TextStyle(color: p.textSecondary, fontSize: 12, height: 1.45),
          ),
        ],
      ),
    );
  }
}
