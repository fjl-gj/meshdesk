import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../l10n/app_strings.dart';
import '../app_theme.dart';
import '../widgets/mesh_visuals.dart';
import '../services/link_parser.dart';

class ScannerScreen extends StatefulWidget {
  const ScannerScreen({super.key});

  @override
  State<ScannerScreen> createState() => _ScannerScreenState();
}

class _ScannerScreenState extends State<ScannerScreen> {
  final MobileScannerController _controller = MobileScannerController(
    formats: const [BarcodeFormat.qrCode],
  );
  bool _handled = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _onDetect(BarcodeCapture capture) {
    if (_handled) return;
    for (final barcode in capture.barcodes) {
      final raw = barcode.rawValue?.trim();
      if (raw == null || raw.isEmpty) continue;
      final parsed = LinkParser.parse(raw);
      if (parsed == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              S.t(
                '非 MeshDesk 安全配对码或受支持的远程连接二维码',
                'Unsupported QR code. Scan a MeshDesk pairing or official remote QR.',
              ),
            ),
          ),
        );
        return;
      }
      _handled = true;
      Navigator.of(context).pop(raw);
      return;
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Scaffold(
      backgroundColor: p.bg,
      appBar: AppBar(
        backgroundColor: p.bg,
        foregroundColor: p.textPrimary,
        title: Text(S.t('扫描配对二维码', 'Scan Pairing QR')),
        actions: [
          ValueListenableBuilder(
            valueListenable: _controller,
            builder: (_, state, _) {
              if (!state.isRunning || state.torchState == TorchState.unavailable) {
                return const SizedBox.shrink();
              }
              return IconButton(
                tooltip: S.t('手电筒', 'Flashlight'),
                icon: Icon(
                  state.torchState == TorchState.on ? Icons.flash_on_rounded : Icons.flash_off_rounded,
                ),
                onPressed: _controller.toggleTorch,
              );
            },
          ),
        ],
      ),
      body: Stack(
        fit: StackFit.expand,
        children: [
          MobileScanner(
            controller: _controller,
            tapToFocus: true,
            onDetect: _onDetect,
            errorBuilder: (ctx, error) {
              final denied = error.errorCode == MobileScannerErrorCode.permissionDenied;
              return ColoredBox(
                color: p.bg,
                child: Center(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(horizontal: 36, vertical: 12),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        TintIcon(Icons.camera_alt_outlined, size: 64),
                        const SizedBox(height: 14),
                        Text(
                          denied
                              ? S.t('需要相机权限', 'Camera permission needed')
                              : S.t('相机暂不可用', 'Camera unavailable'),
                          style: AppLayout.title,
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 10),
                        Text(
                          denied
                              ? S.t(
                                  '请在系统设置中允许 MeshDesk Go 使用相机，再返回扫码。',
                                  'Allow camera access for MeshDesk Go in system settings, then return to scan.',
                                )
                              : S.t(
                                  '请检查相机是否被占用，再重新打开扫码页。',
                                  'Check that the camera is free and reopen the scanner.',
                                ),
                          style: AppLayout.detail.copyWith(color: p.textSecondary),
                          textAlign: TextAlign.center,
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
          ValueListenableBuilder(
            valueListenable: _controller,
            builder: (_, state, _) => !state.isRunning
                ? const SizedBox.shrink()
                : IgnorePointer(
                    child: Center(
                      child: Container(
                        width: 248,
                        height: 248,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(26),
                          border: Border.all(color: const Color(0xffc4b7ff), width: 3),
                        ),
                      ),
                    ),
                  ),
          ),
          ValueListenableBuilder(
            valueListenable: _controller,
            builder: (_, state, _) => !state.isRunning || MediaQuery.sizeOf(context).height < 480
                ? const SizedBox.shrink()
                : Positioned(
                    left: 24,
                    right: 24,
                    bottom: MediaQuery.paddingOf(context).bottom + 16,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                      decoration: BoxDecoration(
                        color: p.textPrimary.withValues(alpha: .92),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Text(
                        S.t(
                          '支持扫描 MeshDesk Bridge 控制台的 E2EE 安全配对二维码\n或 Codex / Antigravity 官方远程控制二维码',
                          'Scan a MeshDesk E2EE pairing QR code\nor Codex / Antigravity official remote QR code',
                        ),
                        textAlign: TextAlign.center,
                        style: TextStyle(color: p.canvas, fontSize: 13, height: 1.4),
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}
