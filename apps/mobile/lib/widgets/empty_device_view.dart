import 'package:material_ui/material_ui.dart';
import '../app_theme.dart';
import '../l10n/app_strings.dart';
import 'gradient_button.dart';

class EmptyDeviceView extends StatelessWidget {
  const EmptyDeviceView({
    super.key,
    required this.onScan,
    required this.onManualAdd,
  });

  final VoidCallback onScan;
  final VoidCallback onManualAdd;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final bottomPad = MediaQuery.of(context).padding.bottom + 112;
    return ListView(
      padding: EdgeInsets.fromLTRB(16, 8, 16, bottomPad),
      children: [
        Container(
          padding: const EdgeInsets.all(22),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: [
                p.brandStart.withValues(alpha: 0.16),
                p.brandEnd.withValues(alpha: 0.05),
                p.surface,
              ],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: p.brandStart.withValues(alpha: 0.32)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const BrandLogoMark(size: 46),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          S.t('远程掌控你的 Agent', 'Control Your Agents Remotely'),
                          style: TextStyle(
                            color: p.textPrimary,
                            fontSize: 19,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.3,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          S.t('扫码安全配对自建 Bridge，支持局域网与云端中继', 'Pair via one-time E2EE QR over LAN or Cloud Relay'),
                          style: TextStyle(color: p.textSecondary, fontSize: 13),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 20),
              SizedBox(
                width: double.infinity,
                child: GradientActionButton(
                  label: S.t('扫码添加主机', 'Scan QR to Add Host'),
                  icon: Icons.qr_code_scanner_rounded,
                  height: 50,
                  onTap: onScan,
                ),
              ),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                height: 46,
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: p.textPrimary,
                    side: BorderSide(color: p.border),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                  onPressed: onManualAdd,
                  icon: const Icon(Icons.link_rounded, size: 18),
                  label: Text(S.t('粘贴链接或配置直连地址', 'Paste Pairing Link or URL')),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: p.surface,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: p.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                S.t('3 步快速开始', 'Quick Start in 3 Steps'),
                style: TextStyle(
                  color: p.textPrimary,
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 14),
              _StepRow(
                index: '1',
                text: S.t(
                  '在电脑端启动 MeshDesk Bridge 并打开本地控制台',
                  'Launch MeshDesk Desktop or Bridge on your computer',
                ),
                p: p,
              ),
              const SizedBox(height: 12),
              _StepRow(
                index: '2',
                text: S.t(
                  '点击上方按钮扫描一次性 E2EE 配对二维码或粘贴配对链接',
                  'Tap above to scan the one-time E2EE QR code or paste a pairing link',
                ),
                p: p,
              ),
              const SizedBox(height: 12),
              _StepRow(
                index: '3',
                text: S.t(
                  '随时在手机统一调度 Antigravity / Codex / Claude 等智能体',
                  'Control Antigravity, Codex, DeepSeek & Claude from anywhere',
                ),
                p: p,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _StepRow extends StatelessWidget {
  const _StepRow({required this.index, required this.text, required this.p});
  final String index;
  final String text;
  final AppPalette p;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 22,
          height: 22,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: p.brandStart.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(7),
          ),
          child: Text(
            index,
            style: TextStyle(
              color: p.brandStart,
              fontSize: 12,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            text,
            style: TextStyle(color: p.textSecondary, fontSize: 13, height: 1.4),
          ),
        ),
      ],
    );
  }
}
