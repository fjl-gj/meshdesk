import 'package:material_ui/material_ui.dart';
import '../app_theme.dart';
import '../services/device_repository.dart';
import '../services/link_parser.dart';
import '../services/official_connector.dart';
import '../widgets/update_check_card.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key, required this.repo, this.embedded = false});
  final DeviceRepository repo;
  final bool embedded;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: !embedded,
        title: Text(embedded ? '我的' : '设置与协议说明'),
      ),
      body: ListenableBuilder(
        listenable: repo,
        builder: (context, _) => ListView(
          padding: EdgeInsets.fromLTRB(16, 16, 16, embedded ? 108 : 24),
          children: [
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: p.surface,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: p.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '外观主题',
                    style: TextStyle(
                      color: p.textPrimary,
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      _themeBtn(context, '深空暗黑', ThemeMode.dark),
                      const SizedBox(width: 8),
                      _themeBtn(context, '陶瓷浅色', ThemeMode.light),
                      const SizedBox(width: 8),
                      _themeBtn(context, '跟随系统', ThemeMode.system),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            const UpdateCheckCard(),
            const SizedBox(height: 14),
            InkWell(
              borderRadius: BorderRadius.circular(20),
              onTap: () => OfficialConnector.open(
                context,
                LinkParser.officialDashboardUrl,
              ),
              child: Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: p.surface,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: p.border),
                ),
                child: Row(
                  children: [
                    Icon(Icons.public_rounded, color: p.brandStart),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Antigravity 官方总控台',
                            style: TextStyle(
                              color: p.textPrimary,
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '查看账号下所有已开启远程控制的电脑实例',
                            style: TextStyle(color: p.textSecondary, fontSize: 12),
                          ),
                        ],
                      ),
                    ),
                    Icon(Icons.open_in_new_rounded, size: 18, color: p.textSecondary),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: p.surface,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: p.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '支持的连接协议',
                    style: TextStyle(
                      color: p.textPrimary,
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    '• MeshDesk E2EE 直连 / 零知识中继：扫描电脑端 Bridge 控制台的 meshdesk-pair:// 一次性安全配对码，全链路端到端加密操控 Antigravity、Codex、Claude 与未来远程终端。\n\n'
                    '• 局域网 / 直连地址：支持 meshdesk-direct://<host>:<port>?token=...&name=... 或直接输入 Bridge 地址。\n\n'
                    '• Antigravity 官方链接：兼容粘贴 https://antigravity.google.com/r/... 经 Chrome Custom Tabs 复用 Google 登录态。',
                    style: TextStyle(color: p.textSecondary, fontSize: 13, height: 1.5),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _themeBtn(BuildContext context, String label, ThemeMode mode) {
    final p = context.palette;
    final active = repo.themeMode == mode;
    return Expanded(
      child: GestureDetector(
        onTap: () => repo.setThemeMode(mode),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active ? p.brandStart.withValues(alpha: 0.16) : p.surfaceElevated,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: active ? p.brandStart : p.border,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: active ? p.brandStart : p.textSecondary,
              fontSize: 13,
              fontWeight: active ? FontWeight.w700 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}
