import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../models/remote_device.dart';

class DeviceCard extends StatelessWidget {
  const DeviceCard({
    super.key,
    required this.device,
    required this.onConnect,
    required this.onTogglePin,
    required this.onEdit,
    required this.onCopyLink,
    required this.onDelete,
    this.onQrRelay,
    this.onRetry,
    this.online,
    this.connectionIssue,
    this.latencyMs,
  });

  final RemoteDevice device;
  final VoidCallback onConnect;
  final VoidCallback onTogglePin;
  final VoidCallback onEdit;
  final VoidCallback onCopyLink;
  final VoidCallback onDelete;
  final VoidCallback? onQrRelay;
  final VoidCallback? onRetry;
  final bool? online;
  final String? connectionIssue;
  final int? latencyMs;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final isOfficial = device.mode == ConnectionMode.officialTunnel;
    final provider = device.officialProvider;
    final dotColor = isOfficial
        ? p.brandStart
        : (online == null
            ? p.textSecondary
            : (online! ? p.onlineGreen : p.danger));
    final statusLabel = isOfficial
        ? provider.label
        : (online == null
            ? S.t('检测中', 'Checking')
            : (online!
                ? S.t('在线 · ${latencyMs ?? 0}ms', 'Online · ${latencyMs ?? 0}ms')
                : connectionIssue ?? S.t('离线', 'Offline')));
    final leadingIcon = !isOfficial
        ? LucideIcons.monitor
        : (provider == OfficialProvider.codex
            ? LucideIcons.qrCode
            : LucideIcons.globe);

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: GestureDetector(
        onTap: onConnect,
        child: ShadCard(
          padding: const EdgeInsets.fromLTRB(14, 14, 10, 12),
          radius: BorderRadius.circular(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: p.surfaceElevated,
                      borderRadius: BorderRadius.circular(9),
                      border: Border.all(color: p.border),
                    ),
                    child: Icon(
                      leadingIcon,
                      color: p.textPrimary,
                      size: 18,
                    ),
                  ),
                  const SizedBox(width: 11),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                device.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: p.textPrimary,
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            if (device.pinned) ...[
                              const SizedBox(width: 5),
                              Icon(LucideIcons.pin, size: 12.5, color: p.textSecondary),
                            ],
                          ],
                        ),
                        const SizedBox(height: 3),
                        Row(
                          children: [
                            Container(
                              width: 6,
                              height: 6,
                              decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              statusLabel,
                              style: TextStyle(
                                color: online == false ? p.danger : p.textSecondary,
                                fontSize: 11.5,
                              ),
                            ),
                            if (device.note != null && device.note!.isNotEmpty) ...[
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  '· ${device.note!}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(color: p.textSecondary, fontSize: 11.5),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ],
                    ),
                  ),
                  PopupMenuButton<String>(
                    icon: Icon(LucideIcons.ellipsis, size: 18, color: p.textSecondary),
                    onSelected: (v) {
                      if (v == 'qr_relay') onQrRelay?.call();
                      if (v == 'pin') onTogglePin();
                      if (v == 'edit') onEdit();
                      if (v == 'copy') onCopyLink();
                      if (v == 'delete') onDelete();
                    },
                    itemBuilder: (_) => [
                      if (!isOfficial && onQrRelay != null)
                        PopupMenuItem(
                          value: 'qr_relay',
                          child: Text(S.t('远程扫码接力 / 微信直连', 'QR Auth Relay / WeChat')),
                        ),
                      PopupMenuItem(
                        value: 'pin',
                        child: Text(device.pinned
                            ? S.t('取消置顶', 'Unpin')
                            : S.t('置顶主机', 'Pin Host')),
                      ),
                      PopupMenuItem(
                        value: 'edit',
                        child: Text(S.t('重命名 / 备注', 'Rename / Note')),
                      ),
                      PopupMenuItem(
                        value: 'copy',
                        child: Text(S.t('复制连接地址', 'Copy Endpoint')),
                      ),
                      PopupMenuItem(
                        value: 'delete',
                        child: Text(S.t('删除主机', 'Delete Host')),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                      decoration: BoxDecoration(
                        color: p.surfaceElevated,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: p.border),
                      ),
                      child: Text(
                        _shortEndpoint(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: p.textSecondary,
                          fontSize: 11.5,
                          fontFamily: AppTheme.monoFamily,
                          fontFamilyFallback: AppTheme.fontFallback,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (!isOfficial && online == false)
                    ShadButton.outline(
                      size: ShadButtonSize.sm,
                      onPressed: onRetry ?? onConnect,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(LucideIcons.refreshCw, size: 13.5, color: p.textPrimary),
                          const SizedBox(width: 5),
                          Text(
                            S.t('重连', 'Retry'),
                            style: TextStyle(fontSize: 12.5, color: p.textPrimary),
                          ),
                        ],
                      ),
                    )
                  else
                    ShadButton(
                      size: ShadButtonSize.sm,
                      onPressed: onConnect,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            isOfficial
                                ? S.t('打开', 'Open')
                                : S.t('进入', 'Enter'),
                            style: const TextStyle(fontSize: 12.5),
                          ),
                          const SizedBox(width: 4),
                          Icon(
                            isOfficial
                                ? LucideIcons.externalLink
                                : LucideIcons.arrowRight,
                            size: 14,
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _shortEndpoint() {
    if (device.mode == ConnectionMode.officialTunnel) {
      if (device.officialProvider == OfficialProvider.antigravity &&
          device.instanceId != null &&
          device.instanceId!.isNotEmpty) {
        return 'antigravity.google.com/r/${device.instanceId}';
      }
      final uri = Uri.tryParse(device.endpoint);
      if (uri != null && uri.host.isNotEmpty) {
        final path = uri.path.isEmpty ? '' : uri.path;
        return '${uri.host}$path';
      }
    }
    return device.endpoint.replaceFirst(RegExp(r'^https?://'), '');
  }
}
