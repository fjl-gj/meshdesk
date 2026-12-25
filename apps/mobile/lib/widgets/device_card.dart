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
    this.onUnbind,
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
  final VoidCallback? onUnbind;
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
                    ? S.t(
                        '在线 · ${latencyMs ?? 0}ms',
                        'Online · ${latencyMs ?? 0}ms',
                      )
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
          radius: BorderRadius.circular(AppLayout.panelRadius),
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
                    child: Icon(leadingIcon, color: p.textPrimary, size: 18),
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
                              Icon(
                                LucideIcons.pin,
                                size: 12.5,
                                color: p.textSecondary,
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 3),
                        Row(
                          children: [
                            Container(
                              width: 6,
                              height: 6,
                              decoration: BoxDecoration(
                                color: dotColor,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                statusLabel,
                                style: AppLayout.detail.copyWith(
                                  color: online == false
                                      ? p.danger
                                      : p.textSecondary,
                                ),
                              ),
                            ),
                          ],
                        ),
                        if (device.note?.isNotEmpty == true)
                          Text(
                            device.note!,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: AppLayout.detail.copyWith(
                              color: p.textSecondary,
                            ),
                          ),
                      ],
                    ),
                  ),
                  PopupMenuButton<String>(
                    icon: Icon(
                      LucideIcons.ellipsis,
                      size: 18,
                      color: p.textSecondary,
                    ),
                    onSelected: (v) {
                      if (v == 'qr_relay') onQrRelay?.call();
                      if (v == 'pin') onTogglePin();
                      if (v == 'edit') onEdit();
                      if (v == 'copy') onCopyLink();
                      if (v == 'delete') onDelete();
                      if (v == 'unbind') onUnbind?.call();
                    },
                    itemBuilder: (_) => [
                      if (!isOfficial && onQrRelay != null)
                        PopupMenuItem(
                          value: 'qr_relay',
                          child: Text(
                            S.t('远程扫码接力 / 微信直连', 'QR Auth Relay / WeChat'),
                          ),
                        ),
                      PopupMenuItem(
                        value: 'pin',
                        child: Text(
                          device.pinned
                              ? S.t('取消置顶', 'Unpin')
                              : S.t('置顶主机', 'Pin Host'),
                        ),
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
                        child: Text(S.t('移除本机记录', 'Remove from this phone')),
                      ),
                      if (onUnbind != null)
                        PopupMenuItem(
                          value: 'unbind',
                          child: Text(S.t('从账号解绑', 'Unbind from account')),
                        ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      _shortEndpoint(),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppLayout.detail.copyWith(
                        color: p.textSecondary,
                        fontFamily: AppTheme.monoFamily,
                        fontFamilyFallback: AppTheme.fontFallback,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    flex: 1,
                    fit: FlexFit.loose,
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: !isOfficial && online == false
                          ? OutlinedButton(
                              onPressed: onRetry ?? onConnect,
                              child: Text(S.t('重连', 'Retry')),
                            )
                          : FilledButton(
                              onPressed: onConnect,
                              child: Text(
                                isOfficial
                                    ? S.t('打开', 'Open')
                                    : S.t('进入', 'Enter'),
                              ),
                            ),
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
    final uri = Uri.tryParse(device.endpoint);
    if (uri == null || uri.host.isEmpty) return device.mode.label;
    return uri.hasPort ? '${uri.host}:${uri.port}' : uri.host;
  }
}
