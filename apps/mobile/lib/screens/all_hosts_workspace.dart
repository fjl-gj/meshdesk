import 'package:material_ui/material_ui.dart';

import '../models/remote_device.dart';
import 'workspace_browser.dart';

export '../services/workspace_catalog.dart' show HostedSession;

class AllHostsWorkspace extends StatelessWidget {
  const AllHostsWorkspace({super.key, required this.devices, this.onChooseHost});

  final List<RemoteDevice> devices;
  final VoidCallback? onChooseHost;

  @override
  Widget build(BuildContext context) =>
      WorkspaceBrowser(devices: devices, embedded: true, onChooseHost: onChooseHost);
}
