import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../services/device_repository.dart';
import '../services/relay_repository.dart';
import '../widgets/add_device_sheet.dart';
import '../widgets/floating_dock_bar.dart';
import 'home_screen.dart';
import 'relay_manage_screen.dart';
import 'scanner_screen.dart';
import 'sessions_hub_screen.dart';
import 'settings_screen.dart';

class MainShellScreen extends StatefulWidget {
  const MainShellScreen({
    super.key,
    required this.deviceRepo,
    required this.relayRepo,
  });

  final DeviceRepository deviceRepo;
  final RelayRepository relayRepo;

  @override
  State<MainShellScreen> createState() => _MainShellScreenState();
}

class _MainShellScreenState extends State<MainShellScreen> {
  int _tab = 0;
  final Set<int> _mountedTabs = {0};

  void _selectTab(int i) {
    setState(() {
      _tab = i;
      _mountedTabs.add(i);
    });
  }

  @override
  void initState() {
    super.initState();
    widget.deviceRepo.addListener(_syncRelays);
    _syncRelays();
  }

  @override
  void dispose() {
    widget.deviceRepo.removeListener(_syncRelays);
    super.dispose();
  }

  void _syncRelays() {
    if (widget.deviceRepo.devices.isNotEmpty) {
      widget.relayRepo.syncFromDevices(widget.deviceRepo.devices);
    }
  }

  Future<void> _openScanner() async {
    final code = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const ScannerScreen()),
    );
    if (code == null || !mounted) return;
    final res = await showModalBottomSheet<AddDeviceResult>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => AddDeviceSheet(initialRaw: code),
    );
    if (res == null || !mounted) return;
    await widget.deviceRepo.addOrUpdateFromParsed(
      res.parsed,
      customName: res.name,
      note: res.note,
      clientDeviceId: res.clientDeviceId,
      sharedKey: res.sharedKey,
    );
    await widget.relayRepo.syncFromDevices(widget.deviceRepo.devices);
    if (mounted) setState(() => _tab = 0);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([widget.deviceRepo, widget.relayRepo]),
      builder: (context, _) {
        return Scaffold(
          body: Stack(
            children: [
              IndexedStack(
                index: _tab,
                children: [
                  HomeScreen(repo: widget.deviceRepo, embedded: true),
                  _mountedTabs.contains(1)
                      ? SessionsHubScreen(
                          repo: widget.deviceRepo,
                          onScanTap: _openScanner,
                        )
                      : const SizedBox.shrink(),
                  _mountedTabs.contains(2)
                      ? RelayManageScreen(
                          repo: widget.relayRepo,
                          deviceRepo: widget.deviceRepo,
                        )
                      : const SizedBox.shrink(),
                  _mountedTabs.contains(3)
                      ? SettingsScreen(repo: widget.deviceRepo, embedded: true)
                      : const SizedBox.shrink(),
                ],
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: FloatingDockBar(
                  currentIndex: _tab,
                  onSelect: _selectTab,
                  onScanTap: _openScanner,
                  items: [
                    DockTabItem(
                      label: '主机',
                      icon: LucideIcons.monitor,
                      activeIcon: LucideIcons.monitor,
                      badgeCount: widget.deviceRepo.devices.length,
                    ),
                    const DockTabItem(
                      label: '会话',
                      icon: LucideIcons.messageSquare,
                      activeIcon: LucideIcons.messageSquare,
                    ),
                    DockTabItem(
                      label: '云端',
                      icon: LucideIcons.cloud,
                      activeIcon: LucideIcons.cloud,
                      badgeCount: widget.relayRepo.relays.length,
                    ),
                    const DockTabItem(
                      label: '我的',
                      icon: LucideIcons.user,
                      activeIcon: LucideIcons.user,
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
