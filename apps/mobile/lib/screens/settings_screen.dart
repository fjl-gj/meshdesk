import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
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
        title: Text(embedded ? '我的' : '设置'),
      ),
      body: ListenableBuilder(
        listenable: repo,
        builder: (context, _) => ListView(
          padding: EdgeInsets.fromLTRB(16, 12, 16, embedded ? 108 : 24),
          children: [
            ShadCard(
              padding: const EdgeInsets.all(16),
              radius: BorderRadius.circular(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(LucideIcons.palette, size: 17, color: p.textPrimary),
                      const SizedBox(width: 9),
                      Text(
                        '外观主题',
                        style: TextStyle(
                          color: p.textPrimary,
                          fontSize: 14.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      _themeBtn(context, '深色', ThemeMode.dark),
                      const SizedBox(width: 8),
                      _themeBtn(context, '浅色', ThemeMode.light),
                      const SizedBox(width: 8),
                      _themeBtn(context, '跟随系统', ThemeMode.system),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            const UpdateCheckCard(),
            const SizedBox(height: 12),
            GestureDetector(
              onTap: () => OfficialConnector.open(
                context,
                LinkParser.officialDashboardUrl,
              ),
              child: ShadCard(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                radius: BorderRadius.circular(16),
                child: Row(
                  children: [
                    Icon(LucideIcons.globe, size: 18, color: p.textPrimary),
                    const SizedBox(width: 11),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Antigravity 官方总控台',
                            style: TextStyle(
                              color: p.textPrimary,
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '查看账号下已开启远程控制的电脑实例',
                            style: TextStyle(color: p.textSecondary, fontSize: 11.5),
                          ),
                        ],
                      ),
                    ),
                    Icon(LucideIcons.externalLink, size: 16, color: p.textSecondary),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            Center(
              child: Text(
                'MeshDesk · Zero-Knowledge E2EE Control Plane',
                style: TextStyle(
                  color: p.textSecondary.withValues(alpha: 0.7),
                  fontSize: 11.5,
                  fontFamily: AppTheme.monoFamily,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _themeBtn(BuildContext context, String label, ThemeMode mode) {
    final active = repo.themeMode == mode;
    return Expanded(
      child: active
          ? ShadButton(
              size: ShadButtonSize.sm,
              onPressed: () => repo.setThemeMode(mode),
              child: Text(label, style: const TextStyle(fontSize: 12.5)),
            )
          : ShadButton.outline(
              size: ShadButtonSize.sm,
              onPressed: () => repo.setThemeMode(mode),
              child: Text(label, style: const TextStyle(fontSize: 12.5)),
            ),
    );
  }
}
