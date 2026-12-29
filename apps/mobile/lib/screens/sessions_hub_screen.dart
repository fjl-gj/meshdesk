import 'package:material_ui/material_ui.dart';

import '../app_theme.dart';
import '../widgets/mesh_visuals.dart';
import '../l10n/app_strings.dart';
import '../models/remote_device.dart';
import '../services/device_repository.dart';
import 'direct_workspace_screen.dart';
import 'all_hosts_workspace.dart';

class SessionsHubScreen extends StatelessWidget {
  const SessionsHubScreen({
    super.key,
    required this.repo,
    required this.onScanTap,
    this.selectedId,
    required this.onHostSelected,
  });

  final DeviceRepository repo;
  final VoidCallback onScanTap;

  final String? selectedId;
  final ValueChanged<String?> onHostSelected;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return ListenableBuilder(
      listenable: repo,
      builder: (context, _) {
        final directDevices = repo.displayDevices
            .where((d) => d.mode == ConnectionMode.directBridge)
            .toList();
        if (directDevices.isEmpty) {
          return Scaffold(
            appBar: AppBar(title: Text(S.t('会话', 'Sessions'))),
            body: Center(
              child: SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(32, 0, 32, context.dockInset),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const SizedBox.square(dimension: 132, child: OrbitArt()),
                    const SizedBox(height: 12),
                    Text(
                      S.t('暂未连接主机', 'No Host Connected'),
                      style: TextStyle(color: p.textPrimary, fontSize: 16, fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      S.t(
                        '扫描电脑端 MeshDesk 配对二维码后，这里将直接展示全部项目与智能体会话。',
                        'Scan the MeshDesk pairing QR on your computer to sync all agent sessions here.',
                      ),
                      textAlign: TextAlign.center,
                      style: TextStyle(color: p.textSecondary, fontSize: 13),
                    ),
                    const SizedBox(height: 16),
                    FilledButton.icon(
                      onPressed: onScanTap,
                      icon: const Icon(Icons.qr_code_scanner_rounded, size: 18),
                      label: Text(S.t('扫码连接主机', 'Scan QR to Connect')),
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        final all = directDevices.length > 1 && !directDevices.any((d) => d.id == selectedId);
        final active = directDevices.firstWhere(
          (d) => d.id == selectedId,
          orElse: () => directDevices.first,
        );

        void chooseHost() {
          showModalBottomSheet<void>(
            context: context,
            useSafeArea: true,
            builder: (ctx) => SafeArea(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final d in <RemoteDevice?>[null, ...directDevices])
                    ListTile(
                      selected: d == null ? all : !all && d.id == active.id,
                      leading: Icon(d == null ? Icons.devices : Icons.desktop_windows_outlined),
                      title: Text(d?.name ?? S.t('全部主机', 'All hosts')),
                      onTap: () {
                        Navigator.pop(ctx);
                        onHostSelected(d?.id);
                      },
                    ),
                ],
              ),
            ),
          );
        }

        return all
            ? AllHostsWorkspace(devices: directDevices, onChooseHost: chooseHost)
            : DirectWorkspaceScreen(
                device: active,
                embedded: true,
                onChooseHost: directDevices.length > 1 ? chooseHost : null,
              );
      },
    );
  }
}
