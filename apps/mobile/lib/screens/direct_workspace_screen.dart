import 'package:material_ui/material_ui.dart';

import '../models/remote_device.dart';
import 'workspace_browser.dart';

class DirectWorkspaceScreen extends StatelessWidget {
  const DirectWorkspaceScreen({
    super.key,
    required this.device,
    this.embedded = false,
    this.onChooseHost,
  });

  final RemoteDevice device;
  final bool embedded;
  final VoidCallback? onChooseHost;

  @override
  Widget build(BuildContext context) => WorkspaceBrowser(
    key: ValueKey((device.id, device.endpoint, device.clientDeviceId, device.sharedKey.hashCode)),
    devices: [device],
    embedded: embedded,
    onChooseHost: onChooseHost,
  );
}
