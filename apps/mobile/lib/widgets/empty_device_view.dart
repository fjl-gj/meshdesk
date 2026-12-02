import 'package:material_ui/material_ui.dart';
import '../app_theme.dart';
import 'gradient_button.dart';

class EmptyDeviceView extends StatelessWidget {
  const EmptyDeviceView({
    super.key,
    required this.onScan,
    required this.onManualAdd,
    required this.onOpenDashboard,
  });

  final VoidCallback onScan;
  final VoidCallback onManualAdd;
  final VoidCallback onOpenDashboard;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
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
                          '远程掌控你的 Agent',
                          style: TextStyle(
                            color: p.textPrimary,
                            fontSize: 19,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.3,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          '扫码即连官方隧道，同时支持局域网直连',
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
                  label: '扫码添加主机',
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
                  label: const Text('粘贴链接或配置直连地址'),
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
                '3 步快速开始',
                style: TextStyle(
                  color: p.textPrimary,
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 14),
              _StepRow(index: '1', text: '在电脑端启动 MeshDesk Bridge 并打开本地控制台', p: p),
              const SizedBox(height: 12),
              _StepRow(index: '2', text: '点击上方按钮扫描一次性 E2EE 配对二维码或粘贴配对链接', p: p),
              const SizedBox(height: 12),
              _StepRow(index: '3', text: '随时在手机统一调度 Antigravity / Codex / Claude 等智能体', p: p),
            ],
          ),
        ),
        const SizedBox(height: 14),
        InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: onOpenDashboard,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: BoxDecoration(
              color: p.surface,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: p.border),
            ),
            child: Row(
              children: [
                Icon(Icons.public_rounded, color: p.brandStart, size: 20),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '直接进入官方总控台',
                        style: TextStyle(
                          color: p.textPrimary,
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        '无需扫码，按 Google 账号列出所有在线电脑',
                        style: TextStyle(color: p.textSecondary, fontSize: 12),
                      ),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right_rounded, color: p.textSecondary),
              ],
            ),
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
