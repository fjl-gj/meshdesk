import 'package:material_ui/material_ui.dart';

import '../app_theme.dart';
import '../l10n/app_strings.dart';
import 'gradient_button.dart';

/// Shared by the first launch on Hosts and the empty Sessions tab.
class EmptyDeviceView extends StatelessWidget {
  const EmptyDeviceView({super.key, required this.onScan, this.onManualAdd});

  final VoidCallback onScan;
  final VoidCallback? onManualAdd;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final compact = MediaQuery.sizeOf(context).height < 680;
    // Reserve the first screen for connection actions on short screens
    // and when accessibility text would otherwise push them below the dock.
    final actionsFirst =
        MediaQuery.sizeOf(context).height < 500 || MediaQuery.textScalerOf(context).scale(16) > 24;
    final actions = <Widget>[
      GradientActionButton(
        label: S.t('扫码连接主机', 'Scan QR to connect'),
        icon: Icons.qr_code_scanner_rounded,
        height: 50,
        onTap: onScan,
      ),
      if (onManualAdd != null)
        TextButton.icon(
          onPressed: onManualAdd,
          style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
          icon: const Icon(Icons.link_rounded, size: 18),
          label: Text(S.t('粘贴配对链接', 'Paste a pairing link'), textAlign: TextAlign.center),
        ),
    ];
    final detail = TextStyle(color: p.textSecondary, fontSize: 13, height: 1.55);
    final wide =
        MediaQuery.sizeOf(context).width >= 600 &&
        MediaQuery.sizeOf(context).height < 500 &&
        MediaQuery.textScalerOf(context).scale(16) <= 24;
    final intro = <Widget>[
      Row(
        children: [
          BrandLogoMark(size: compact ? 34 : 40),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              S.t('连接你的电脑', 'Connect your computer'),
              style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: p.textPrimary),
            ),
          ),
        ],
      ),
      SizedBox(height: compact ? 14 : 22),
    ];
    final guide = <Widget>[
      Text(
        S.t('在电脑上打开 MeshDesk Studio', 'Open MeshDesk Studio on your computer'),
        style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: p.textPrimary),
      ),
      const SizedBox(height: 6),
      Text(
        S.t(
          '在「设备连接」选择「扫码绑定新设备」。手机和电脑连着同一个 Wi-Fi 时，选择「局域网」。',
          'In Devices, choose Pair a new device. Select LAN when both devices are on the same Wi-Fi.',
        ),
        style: detail,
      ),
    ];
    return ListView(
      padding: EdgeInsets.fromLTRB(22, compact ? 8 : 28, 22, context.dockInset + 12),
      children: [
        Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: wide ? 760 : 480),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (wide)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        flex: 5,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [...intro, ...actions],
                        ),
                      ),
                      const SizedBox(width: 24),
                      Expanded(
                        flex: 6,
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: guide),
                      ),
                    ],
                  )
                else ...[
                  ...intro,
                  if (actionsFirst) ...[...actions, const SizedBox(height: 12)],
                  ...guide,
                  if (!actionsFirst) ...[SizedBox(height: compact ? 16 : 24), ...actions],
                ],
                const SizedBox(height: 10),
                Divider(height: 1, color: p.border),
                const SizedBox(height: 18),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.verified_user_outlined, size: 18, color: p.brandStart),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        S.t(
                          '核对主机后选择「安全配对并保存」。在「会话」打开已授权的项目，就能继续之前的对话。',
                          'Check the computer and choose Pair & Save. Open an authorized project in Sessions to continue a conversation.',
                        ),
                        style: detail,
                      ),
                    ),
                  ],
                ),
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  shape: const Border(),
                  collapsedShape: const Border(),
                  expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                  title: Text(
                    S.t('连接遇到问题？', 'Trouble connecting?'),
                    style: TextStyle(color: p.textPrimary, fontSize: 14, fontWeight: FontWeight.w600),
                  ),
                  children: [
                    Text(
                      S.t(
                        '二维码仅可使用一次，过期后请在电脑重新生成。相机不可用时，可以粘贴配对链接。\n\n不在同一网络时，请先在电脑配置「云端中继」，再生成中继配对码。',
                        'A code works once. Generate another on the computer if it expires. Paste the link if the camera is unavailable.\n\nOn a different network, configure Cloud Relay on the computer and create a relay pairing code.',
                      ),
                      style: detail,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
