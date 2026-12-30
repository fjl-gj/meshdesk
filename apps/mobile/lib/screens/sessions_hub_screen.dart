import 'package:material_ui/material_ui.dart';

import '../widgets/empty_device_view.dart';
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
    this.onManualAdd,
    required this.onHostSelected,
  });

  final DeviceRepository repo;
  final VoidCallback onScanTap;
  final VoidCallback? onManualAdd;

  final String? selectedId;
  final ValueChanged<String?> onHostSelected;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: repo,
      builder: (context, _) {
        final directDevices = repo.displayDevices
            .where((d) => d.mode == ConnectionMode.directBridge)
            .toList();
        if (directDevices.isEmpty) {
          return Scaffold(
            appBar: AppBar(title: Text(S.t('会话', 'Sessions'))),
            body: EmptyDeviceView(onScan: onScanTap, onManualAdd: onManualAdd),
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
