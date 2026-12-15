import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../models/remote_device.dart';
import '../models/remote_qr_models.dart';
import '../services/direct_bridge_client.dart';
import '../services/official_connector.dart';
import 'remote_qr_cards.dart';

void showRemoteQrRelaySheet(BuildContext context, RemoteDevice device) {
  final p = context.palette;
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: p.bg,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (_) => SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.85),
        child: RemoteQrRelaySheet(device: device),
      ),
    ),
  );
}

class RemoteQrRelaySheet extends StatefulWidget {
  const RemoteQrRelaySheet({
    super.key,
    required this.device,
    this.onScan,
    this.onWeixinStatus,
    this.onWeixinStart,
    this.onWeixinDisconnect,
  });

  final RemoteDevice device;
  final Future<ScreenQRScanResult> Function()? onScan;
  final Future<WeixinRemoteStatus> Function()? onWeixinStatus;
  final Future<WeixinRemoteStatus> Function()? onWeixinStart;
  final Future<WeixinRemoteStatus> Function()? onWeixinDisconnect;

  @override
  State<RemoteQrRelaySheet> createState() => _RemoteQrRelaySheetState();
}

class _RemoteQrRelaySheetState extends State<RemoteQrRelaySheet> {
  int _tab = 0; // 0=screen QR relay, 1=WeChat ClawBot
  bool _scanning = false;
  String? _scanErr;
  ScreenQRScanResult? _scanRes;
  bool _wxLoading = false;
  String? _wxErr;
  WeixinRemoteStatus? _wxStatus;

  DirectBridgeClient get _client => DirectBridgeClient(widget.device);

  @override
  void initState() {
    super.initState();
    _loadWeixinStatus();
  }

  Future<void> _runScan() async {
    setState(() { _scanning = true; _scanErr = null; });
    try {
      final res = await (widget.onScan?.call() ?? _client.scanScreenQRs());
      if (!mounted) return;
      setState(() => _scanRes = res);
    } catch (e) {
      if (!mounted) return;
      setState(() => _scanErr = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  Future<void> _loadWeixinStatus() async {
    setState(() { _wxLoading = true; _wxErr = null; });
    try {
      final st = await (widget.onWeixinStatus?.call() ?? _client.getWeixinStatus());
      if (!mounted) return;
      setState(() => _wxStatus = st);
    } catch (e) {
      if (!mounted) return;
      setState(() => _wxErr = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _wxLoading = false);
    }
  }

  Future<void> _startWeixin() async {
    setState(() { _wxLoading = true; _wxErr = null; });
    try {
      final st = await (widget.onWeixinStart?.call() ?? _client.startWeixinQR());
      if (!mounted) return;
      setState(() => _wxStatus = st);
    } catch (e) {
      if (!mounted) return;
      setState(() => _wxErr = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _wxLoading = false);
    }
  }

  Future<void> _disconnectWeixin() async {
    setState(() { _wxLoading = true; _wxErr = null; });
    try {
      final st = await (widget.onWeixinDisconnect?.call() ?? _client.disconnectWeixin());
      if (!mounted) return;
      setState(() => _wxStatus = st);
    } catch (e) {
      if (!mounted) return;
      setState(() => _wxErr = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _wxLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: Container(
              width: 36, height: 4, margin: const EdgeInsets.only(bottom: 12),
              decoration: BoxDecoration(color: p.border, borderRadius: BorderRadius.circular(99)),
            ),
          ),
          Row(
            children: [
              Icon(LucideIcons.qrCode, size: 18, color: p.brandStart),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  S.t('远程扫码接力 · ${widget.device.name}', 'QR Auth Relay · ${widget.device.name}'),
                  maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: p.textPrimary, fontSize: 15.5, fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(child: _tabBtn(p, 0, S.t('抓取屏幕二维码', 'Screen QR Relay'))),
              const SizedBox(width: 8),
              Expanded(child: _tabBtn(p, 1, S.t('微信直连 ClawBot', 'WeChat ClawBot'))),
            ],
          ),
          const SizedBox(height: 12),
          Flexible(
            child: SingleChildScrollView(
              child: _tab == 0 ? _buildScreenTab(p) : _buildWeixinTab(p),
            ),
          ),
        ],
      ),
    );
  }

  Widget _tabBtn(AppPalette p, int idx, String label) {
    final active = _tab == idx;
    return GestureDetector(
      onTap: () => setState(() => _tab = idx),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 8),
        decoration: BoxDecoration(
          color: active ? p.brandStart.withValues(alpha: 0.14) : p.surfaceElevated,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: active ? p.brandStart : p.border),
        ),
        alignment: Alignment.center,
        child: Text(
          label,
          style: TextStyle(
            color: active ? p.brandStart : p.textSecondary,
            fontSize: 12.5,
            fontWeight: active ? FontWeight.w600 : FontWeight.w500,
          ),
        ),
      ),
    );
  }

  Widget _buildScreenTab(AppPalette p) {
    final codes = _scanRes?.codes ?? const [];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          S.t(
            '手机在外面操作电脑弹出登录二维码时，一键提取电脑屏幕上的二维码与原链接，支持复制发微信点开、浏览器直开或全屏亮码。',
            'Extract QR codes & auth URLs directly from your remote PC screen via E2EE.',
          ),
          style: TextStyle(color: p.textSecondary, fontSize: 12, height: 1.45),
        ),
        const SizedBox(height: 12),
        ShadButton(
          onPressed: _scanning ? null : _runScan,
          child: Text(_scanning ? S.t('正在抓取并识别屏幕二维码...', 'Scanning PC screen...') : S.t('抓取电脑屏幕二维码', 'Scan Remote PC Screen')),
        ),
        if (_scanErr != null) ...[
          const SizedBox(height: 10),
          Text(_scanErr!, style: TextStyle(color: p.danger, fontSize: 12)),
        ],
        if (_scanRes != null && codes.isEmpty) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(color: p.surfaceElevated, borderRadius: BorderRadius.circular(12)),
            child: Text(
              S.t('当前电脑屏幕未检测到二维码（${_scanRes!.screenWidth}×${_scanRes!.screenHeight}）。请确保登录二维码未被遮挡后重试。',
                  'No QR codes detected (${_scanRes!.screenWidth}×${_scanRes!.screenHeight}).'),
              style: TextStyle(color: p.textSecondary, fontSize: 12),
            ),
          ),
        ],
        if (codes.isNotEmpty) ...[
          const SizedBox(height: 12),
          for (final c in codes) DetectedQrCard(code: c),
        ],
      ],
    );
  }

  Widget _buildWeixinTab(AppPalette p) {
    final st = _wxStatus;
    final connected = st?.connected == true;
    final hasQr = st != null && (st.qrUrl.isNotEmpty || st.qrPngBytes != null);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: p.surfaceElevated,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: p.border),
          ),
          child: Row(
            children: [
              Container(
                width: 8, height: 8,
                decoration: BoxDecoration(
                  color: connected ? p.onlineGreen : (hasQr ? Colors.orange : p.textSecondary),
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  connected
                      ? S.t('已连接微信（${st!.ownerMasked}）', 'WeChat Connected (${st.ownerMasked})')
                      : (hasQr ? S.t('等待微信授权确认', 'Waiting for WeChat confirmation') : S.t('未连接微信 ClawBot', 'Not connected')),
                  style: TextStyle(color: p.textPrimary, fontSize: 13, fontWeight: FontWeight.w600),
                ),
              ),
              IconButton(
                icon: Icon(LucideIcons.refreshCw, size: 15, color: p.textSecondary),
                onPressed: _wxLoading ? null : _loadWeixinStatus,
                visualDensity: VisualDensity.compact,
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        if (hasQr && !connected) ...[
          if (st.qrPngBytes != null)
            Center(
              child: GestureDetector(
                onTap: () => showFullscreenQrDialog(context, st.qrPngBytes!, S.t('微信直连 ClawBot 授权码', 'WeChat ClawBot QR'), st.qrUrl),
                child: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14)),
                  child: Image.memory(st.qrPngBytes!, width: 168, height: 168, fit: BoxFit.contain),
                ),
              ),
            ),
          const SizedBox(height: 10),
          if (st.qrUrl.isNotEmpty)
            Wrap(
              spacing: 8, runSpacing: 6, alignment: WrapAlignment.center,
              children: [
                ShadButton(
                  size: ShadButtonSize.sm,
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: st.qrUrl));
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(S.t('已复制微信授权链接，发到微信文件传输助手点开即可授权', 'Copied WeChat auth URL'))),
                    );
                  },
                  child: Text(S.t('复制授权链接（微信内点开）', 'Copy WeChat Auth URL'), style: const TextStyle(fontSize: 12)),
                ),
                ShadButton.outline(
                  size: ShadButtonSize.sm,
                  onPressed: () => OfficialConnector.open(context, st.qrUrl),
                  child: Text(S.t('直接打开', 'Open'), style: const TextStyle(fontSize: 12)),
                ),
              ],
            ),
          const SizedBox(height: 10),
        ],
        Wrap(
          spacing: 8, runSpacing: 8, alignment: WrapAlignment.center,
          children: [
            ShadButton(
              size: ShadButtonSize.sm,
              onPressed: _wxLoading ? null : _startWeixin,
              child: Text(
                _wxLoading ? S.t('请求中...', 'Loading...') : (hasQr ? S.t('刷新授权码', 'Refresh QR') : S.t('远程生成微信授权码', 'Generate WeChat QR')),
                style: const TextStyle(fontSize: 12.5),
              ),
            ),
            if (connected)
              ShadButton.outline(
                size: ShadButtonSize.sm,
                onPressed: _wxLoading ? null : _disconnectWeixin,
                child: Text(S.t('断开解绑', 'Disconnect'), style: const TextStyle(fontSize: 12.5)),
              ),
          ],
        ),
        if (_wxErr != null) ...[
          const SizedBox(height: 8),
          Text(_wxErr!, style: TextStyle(color: p.danger, fontSize: 12)),
        ],
        const SizedBox(height: 10),
        Text(
          S.t('提示：微信通道为便捷明文通道，由电脑直连微信 iLink；涉密代码请继续使用 MeshDesk Go 端到端加密通道。',
              'Note: WeChat ClawBot is a convenience channel via iLink. Use MeshDesk Go E2EE for sensitive code.'),
          style: TextStyle(color: p.textSecondary, fontSize: 11.5, height: 1.4),
        ),
      ],
    );
  }
}
