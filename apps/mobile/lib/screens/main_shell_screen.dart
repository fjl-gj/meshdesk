import 'dart:async';
import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../l10n/app_strings.dart';
import '../models/remote_device.dart';
import '../services/app_preferences.dart';
import '../services/app_updater.dart';
import '../services/device_repository.dart';
import '../services/dock_alert_center.dart';
import '../services/official_connector.dart';
import '../services/relay_repository.dart';
import '../services/session_watch_service.dart';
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
  final ValueNotifier<int> _hostSection = ValueNotifier<int>(0);
  bool _initialTabResolved = false;
  Timer? _updateProbeTimer;

  void _selectTab(int i) {
    _initialTabResolved = true;
    setState(() {
      _tab = i;
      _mountedTabs.add(i);
    });
    DockAlertCenter.instance.markTabVisited(i);
  }

  @override
  void initState() {
    super.initState();
    final pref = AppPreferences.instance.startTab;
    if (pref == StartTabPref.hosts) {
      _tab = 1;
      _mountedTabs.add(1);
      _initialTabResolved = true;
    } else if (pref == StartTabPref.sessions) {
      _tab = 0;
      _mountedTabs.add(0);
      _initialTabResolved = true;
    }
    widget.deviceRepo.addListener(_onDevicesChanged);
    _onDevicesChanged();
    _scheduleSilentUpdateProbe();
  }

  @override
  void dispose() {
    _updateProbeTimer?.cancel();
    _hostSection.dispose();
    widget.deviceRepo.removeListener(_onDevicesChanged);
    super.dispose();
  }

  void _onDevicesChanged() {
    final devs = widget.deviceRepo.devices;
    if (devs.isNotEmpty) {
      widget.relayRepo.syncFromDevices(devs);
    }
    RemoteDevice? primary;
    for (final d in devs) {
      if (d.mode == ConnectionMode.directBridge && d.hasE2ee) {
        primary = d;
        break;
      }
    }
    SessionWatchService.instance.watchDevice(primary);
    if (!_initialTabResolved && widget.deviceRepo.isLoaded) {
      _initialTabResolved = true;
      final target = primary != null ? 0 : 1;
      if (target != _tab && mounted) {
        setState(() {
          _tab = target;
          _mountedTabs.add(target);
        });
      }
    }
  }

  void _scheduleSilentUpdateProbe() {
    _updateProbeTimer?.cancel();
    _updateProbeTimer = Timer(const Duration(seconds: 3), () async {
      if (!mounted) return;
      try {
        final cached = await AppUpdater.findCachedUpdate();
        if (cached != null) {
          DockAlertCenter.instance.reportUpdateAvailable('v${cached.version}');
          return;
        }
        final proxy = await AppUpdater.loadGhProxy();
        final info = await AppUpdater.checkLatest(useMirror: true, ghProxy: proxy);
        if (info.hasUpdate) {
          DockAlertCenter.instance.reportUpdateAvailable(info.tagName);
        }
      } catch (_) {}
    });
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
    final device = await widget.deviceRepo.addOrUpdateFromParsed(
      res.parsed,
      customName: res.name,
      note: res.note,
      clientDeviceId: res.clientDeviceId,
      sharedKey: res.sharedKey,
    );
    await widget.relayRepo.syncFromDevices(widget.deviceRepo.devices);
    if (!mounted) return;
    _hostSection.value =
        device.mode == ConnectionMode.officialTunnel ? 1 : 0;
    final nextTab = device.mode == ConnectionMode.directBridge ? 0 : 1;
    setState(() {
      _tab = nextTab;
      _mountedTabs.add(nextTab);
    });
    if (device.mode == ConnectionMode.officialTunnel) {
      await OfficialConnector.open(context, device.endpoint);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        widget.deviceRepo,
        widget.relayRepo,
        DockAlertCenter.instance,
      ]),
      builder: (context, _) {
        final alerts = DockAlertCenter.instance;
        final unreadDone = alerts.unreadDoneCount;
        final hasRunning = alerts.runningSessionCount > 0;
        return Scaffold(
          body: Stack(
            children: [
              IndexedStack(
                index: _tab,
                children: [
                  _mountedTabs.contains(0)
                      ? SessionsHubScreen(
                          repo: widget.deviceRepo,
                          onScanTap: _openScanner,
                        )
                      : const SizedBox.shrink(),
                  _mountedTabs.contains(1)
                      ? HomeScreen(
                          repo: widget.deviceRepo,
                          embedded: true,
                          sectionNotifier: _hostSection,
                        )
                      : const SizedBox.shrink(),
                  _mountedTabs.contains(2)
                      ? RelayManageScreen(
                          repo: widget.relayRepo,
                          deviceRepo: widget.deviceRepo,
                        )
                      : const SizedBox.shrink(),
                  _mountedTabs.contains(3)
                      ? SettingsScreen(
                          repo: widget.deviceRepo,
                          relayRepo: widget.relayRepo,
                          embedded: true,
                        )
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
                      label: S.t('会话', 'Sessions'),
                      icon: LucideIcons.messageSquare,
                      activeIcon: LucideIcons.messageSquare,
                      badgeCount: unreadDone,
                      badgeDot: unreadDone == 0 && hasRunning,
                      badgeTone: unreadDone > 0
                          ? DockBadgeTone.info
                          : DockBadgeTone.active,
                    ),
                    DockTabItem(
                      label: S.t('主机', 'Hosts'),
                      icon: LucideIcons.monitor,
                      activeIcon: LucideIcons.monitor,
                      badgeDot: alerts.hasHostWarning,
                      badgeTone: DockBadgeTone.warning,
                    ),
                    DockTabItem(
                      label: S.t('云端', 'Cloud'),
                      icon: LucideIcons.cloud,
                      activeIcon: LucideIcons.cloud,
                      badgeDot: alerts.hasRelayWarning,
                      badgeTone: DockBadgeTone.warning,
                    ),
                    DockTabItem(
                      label: S.t('我的', 'Me'),
                      icon: LucideIcons.user,
                      activeIcon: LucideIcons.user,
                      badgeDot: alerts.hasUpdateNotice,
                      badgeTone: DockBadgeTone.info,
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
