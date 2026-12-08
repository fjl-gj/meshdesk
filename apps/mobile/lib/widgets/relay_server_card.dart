import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../models/relay_server.dart';
import '../services/app_preferences.dart';
import '../services/app_updater.dart';

/// Strips redundant `(<host>)` or `(<host>:<port>)` suffix from a relay display name
/// when it already matches the server URL, preventing duplicate address display.
String cleanRelayDisplayName(String rawName, String normalizedUrl) {
  final name = rawName.trim();
  if (name.isEmpty) return S.t('默认中继', 'Default Relay');
  if (name == '云端中继' || name.toLowerCase() == 'cloud relay') {
    return S.t('云端中继', 'Cloud Relay');
  }
  final uri = Uri.tryParse(normalizedUrl);
  if (uri == null || uri.host.isEmpty) return name;
  final hostOnly = uri.host;
  final hostPort = uri.hasPort ? '${uri.host}:${uri.port}' : uri.host;
  var cleaned = name;
  for (final token in [hostPort, hostOnly, normalizedUrl]) {
    final esc = RegExp.escape(token);
    cleaned = cleaned.replaceFirst(RegExp(r'\s*[\(（]' + esc + r'[\)）]\s*$'), '').trim();
  }
  if (cleaned == '云端中继') return S.t('云端中继', 'Cloud Relay');
  return cleaned.isEmpty ? S.t('默认中继', 'Default Relay') : cleaned;
}

({String scheme, String endpoint}) splitRelayEndpoint(String normalizedUrl) {
  final uri = Uri.tryParse(normalizedUrl);
  if (uri == null || uri.host.isEmpty) {
    return (scheme: 'HTTP', endpoint: normalizedUrl);
  }
  final scheme = uri.scheme.toUpperCase();
  final portPart = uri.hasPort ? ':${uri.port}' : '';
  final pathPart = (uri.path.isNotEmpty && uri.path != '/') ? uri.path : '';
  return (scheme: scheme, endpoint: '${uri.host}$portPart$pathPart');
}

class RelayServerCard extends StatelessWidget {
  const RelayServerCard({
    super.key,
    required this.server,
    required this.probe,
    required this.loading,
    required this.latestRelayVersion,
    required this.onProbe,
    required this.onUpdate,
    required this.onEdit,
    required this.onDelete,
  });

  final RelayServer server;
  final RelayProbeResult? probe;
  final bool loading;
  final String latestRelayVersion;
  final VoidCallback onProbe;
  final VoidCallback onUpdate;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final pr = probe;
    final online = pr?.online ?? false;
    final statusColor = loading
        ? p.brandStart
        : (pr == null ? p.textSecondary : (online ? p.onlineGreen : p.danger));
    final statusLabel = loading
        ? S.t('探测中', 'Probing')
        : (pr == null
            ? S.t('未探测', 'Idle')
            : (online ? S.t('在线', 'Online') : S.t('离线', 'Offline')));

    final title = cleanRelayDisplayName(server.name, server.normalizedUrl);
    final ep = splitRelayEndpoint(server.normalizedUrl);
    final isHttps = ep.scheme == 'HTTPS';

    return Container(
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: p.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _buildHeader(context, p, title, ep, isHttps, statusColor, statusLabel),
                if (pr != null) ...[
                  const SizedBox(height: 12),
                  _buildMetricsStrip(p, pr),
                ],
                if (pr != null && pr.online && pr.nodes.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  _buildNodesRow(p, pr),
                ],
              ],
            ),
          ),
          Divider(height: 1, thickness: 1, color: p.border.withValues(alpha: 0.7)),
          _buildFooter(p, pr),
        ],
      ),
    );
  }

  Widget _buildHeader(
    BuildContext context,
    AppPalette p,
    String title,
    ({String scheme, String endpoint}) ep,
    bool isHttps,
    Color statusColor,
    String statusLabel,
  ) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            color: statusColor.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(11),
          ),
          alignment: Alignment.center,
          child: Icon(LucideIcons.server, size: 18, color: statusColor),
        ),
        const SizedBox(width: 11),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: p.textPrimary,
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  height: 1.2,
                ),
              ),
              const SizedBox(height: 4),
              InkWell(
                borderRadius: BorderRadius.circular(5),
                onTap: () async {
                  await Clipboard.setData(ClipboardData(text: server.normalizedUrl));
                  AppPreferences.instance.hapticSelection();
                  if (!context.mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      duration: const Duration(seconds: 2),
                      content: Text(S.t('已复制中继地址', 'Relay URL copied')),
                    ),
                  );
                },
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                      decoration: BoxDecoration(
                        color: isHttps
                            ? p.onlineGreen.withValues(alpha: 0.12)
                            : p.surfaceElevated,
                        borderRadius: BorderRadius.circular(4),
                        border: Border.all(
                          color: isHttps
                              ? p.onlineGreen.withValues(alpha: 0.35)
                              : p.border,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (isHttps) ...[
                            Icon(LucideIcons.lock, size: 9, color: p.onlineGreen),
                            const SizedBox(width: 2.5),
                          ],
                          Text(
                            ep.scheme,
                            style: TextStyle(
                              color: isHttps ? p.onlineGreen : p.textSecondary,
                              fontSize: 9.5,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.3,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        ep.endpoint,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: p.textSecondary,
                          fontSize: 12,
                          fontFamily: AppTheme.monoFamily,
                          fontFamilyFallback: AppTheme.fontFallback,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 10),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4.5),
          decoration: BoxDecoration(
            color: statusColor.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(999),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 6.5,
                height: 6.5,
                decoration: BoxDecoration(color: statusColor, shape: BoxShape.circle),
              ),
              const SizedBox(width: 5),
              Text(
                statusLabel,
                style: TextStyle(
                  color: statusColor,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildMetricsStrip(AppPalette p, RelayProbeResult pr) {
    if (!pr.online) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: p.danger.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: p.danger.withValues(alpha: 0.25)),
        ),
        child: Row(
          children: [
            Icon(LucideIcons.triangleAlert, size: 14, color: p.danger),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                pr.diagnosis.isNotEmpty
                    ? pr.diagnosis
                    : S.t('中继服务器当前不可达', 'Relay server unreachable'),
                style: TextStyle(color: p.danger, fontSize: 12, height: 1.35),
              ),
            ),
          ],
        ),
      );
    }

    final authOk = pr.code == 'ok';
    final authLabel = authOk
        ? S.t('口令已校验', 'Auth OK')
        : (pr.code == 'no_secret'
            ? S.t('未填口令', 'No secret')
            : (pr.diagnosis.isNotEmpty ? pr.diagnosis : S.t('鉴权异常', 'Auth issue')));
    final authColor = authOk
        ? p.onlineGreen
        : (pr.code == 'no_secret' ? p.textSecondary : const Color(0xFFD97706));

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: p.surfaceElevated.withValues(alpha: 0.8),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: p.border.withValues(alpha: 0.7)),
      ),
      child: Wrap(
        spacing: 12,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          _metricItem(
            icon: LucideIcons.activity,
            color: p.onlineGreen,
            text: '${pr.latencyMs ?? 0}ms',
            p: p,
          ),
          if (pr.version.isNotEmpty)
            _metricItem(
              icon: LucideIcons.tag,
              color: p.textSecondary,
              text: 'v${pr.version}',
              p: p,
            ),
          _metricItem(
            icon: authOk ? LucideIcons.shieldCheck : LucideIcons.shieldAlert,
            color: authColor,
            text: authLabel,
            p: p,
            highlight: authOk,
          ),
        ],
      ),
    );
  }

  Widget _metricItem({
    required IconData icon,
    required Color color,
    required String text,
    required AppPalette p,
    bool highlight = false,
  }) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 13, color: color),
        const SizedBox(width: 4.5),
        Text(
          text,
          style: TextStyle(
            color: highlight ? color : p.textPrimary,
            fontSize: 12,
            fontWeight: FontWeight.w500,
          ),
        ),
      ],
    );
  }

  Widget _buildNodesRow(AppPalette p, RelayProbeResult pr) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Text(
          S.t('在线主机', 'Hosts'),
          style: TextStyle(
            color: p.textSecondary,
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final n in pr.nodes)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
                  decoration: BoxDecoration(
                    color: p.brandStart.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: p.brandStart.withValues(alpha: 0.22),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(LucideIcons.monitor, size: 11.5, color: p.brandStart),
                      const SizedBox(width: 4.5),
                      Text(
                        n.id,
                        style: TextStyle(
                          color: p.textPrimary,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildFooter(AppPalette p, RelayProbeResult? pr) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 9, 10, 9),
      child: Row(
        children: [
          Expanded(
            child: _actionButton(
              p: p,
              icon: LucideIcons.refreshCw,
              label: S.t('探测', 'Probe'),
              enabled: !loading,
              onTap: onProbe,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(child: _buildUpdateButton(p, pr)),
          const SizedBox(width: 6),
          _iconAction(
            tooltip: S.t('编辑中继', 'Edit'),
            icon: LucideIcons.pencil,
            color: p.textSecondary,
            onTap: onEdit,
          ),
          const SizedBox(width: 2),
          _iconAction(
            tooltip: S.t('删除中继', 'Delete'),
            icon: LucideIcons.trash2,
            color: p.danger,
            onTap: onDelete,
          ),
        ],
      ),
    );
  }

  Widget _iconAction({
    required String tooltip,
    required IconData icon,
    required Color color,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: SizedBox(
          width: 34,
          height: 34,
          child: Icon(icon, size: 16, color: color),
        ),
      ),
    );
  }

  Widget _actionButton({
    required AppPalette p,
    required IconData icon,
    required String label,
    required bool enabled,
    required VoidCallback onTap,
    bool primary = false,
  }) {
    final fg = primary
        ? Colors.white
        : (enabled ? p.textPrimary : p.textSecondary.withValues(alpha: 0.7));
    final bg = primary
        ? p.brandStart
        : (enabled ? p.surface : p.surfaceElevated.withValues(alpha: 0.55));
    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(9),
      child: InkWell(
        onTap: enabled ? onTap : null,
        borderRadius: BorderRadius.circular(9),
        child: Container(
          height: 34,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(9),
            border: primary ? null : Border.all(color: p.border),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 13.5, color: fg),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: fg,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildUpdateButton(AppPalette p, RelayProbeResult? pr) {
    if (pr != null && !pr.remoteUpdateEnabled) {
      return _actionButton(
        p: p,
        icon: LucideIcons.lock,
        label: S.t('已禁升级', 'Locked'),
        enabled: false,
        onTap: () {},
      );
    }
    final hasUpdate = pr != null &&
        pr.online &&
        pr.version.isNotEmpty &&
        latestRelayVersion.isNotEmpty &&
        AppUpdater.isNewer(latestRelayVersion, pr.version);
    if (hasUpdate) {
      return _actionButton(
        p: p,
        icon: LucideIcons.arrowUpCircle,
        label: S.t('升级 v$latestRelayVersion', 'v$latestRelayVersion'),
        enabled: !loading,
        onTap: onUpdate,
        primary: true,
      );
    }
    final upToDate = pr != null && pr.online && latestRelayVersion.isNotEmpty;
    return _actionButton(
      p: p,
      icon: upToDate ? LucideIcons.check : LucideIcons.arrowUpCircle,
      label: upToDate ? S.t('已是最新', 'Up to date') : S.t('远程升级', 'Update'),
      enabled: !loading && !upToDate,
      onTap: onUpdate,
    );
  }
}
