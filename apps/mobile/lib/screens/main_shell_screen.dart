import 'dart:async';
import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../l10n/app_strings.dart';
import '../models/bridge_models.dart';
import '../models/remote_device.dart';
import '../services/app_preferences.dart';
import '../services/app_updater.dart';
import '../services/device_repository.dart';
import '../services/direct_bridge_client.dart';
import '../services/dock_alert_center.dart';
import '../services/native_bridge.dart';
import '../services/official_connector.dart';
import '../services/relay_repository.dart';
import '../services/session_stream_manager.dart';
import '../services/session_watch_service.dart';
import '../widgets/add_device_sheet.dart';
import '../widgets/floating_dock_bar.dart';
import 'chat_screen.dart';
import 'home_screen.dart';
import 'scanner_screen.dart';
import 'sessions_hub_screen.dart';
import 'settings_screen.dart';
import 'terminal_hub_screen.dart';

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
    NativeBridge.pendingSessionIdNotifier.addListener(_onPendingSessionLink);
    unawaited(NativeBridge.initDeepLinkListener());
    _onDevicesChanged();
    _scheduleSilentUpdateProbe();
  }

  @override
  void dispose() {
    _updateProbeTimer?.cancel();
    _hostSection.dispose();
    NativeBridge.pendingSessionIdNotifier.removeListener(_onPendingSessionLink);
    widget.deviceRepo.removeListener(_onDevicesChanged);
    super.dispose();
  }

  bool _openingDeepLink = false;

  void _onPendingSessionLink() {
    if (!mounted || _openingDeepLink) return;
    final sid = NativeBridge.pendingSessionIdNotifier.value;
    if (sid == null || sid.isEmpty) return;
    RemoteDevice? primary;
    for (final d in widget.deviceRepo.devices) {
      if (d.mode == ConnectionMode.directBridge && d.hasE2ee) {
        primary = d;
        break;
      }
    }
    if (primary == null) return;
    NativeBridge.clearPendingSessionId();
    if (SessionStreamManager.instance.activeVisibleSessionId == sid) return;
    unawaited(_openDeepLinkedSession(primary, sid));
  }

  Future<void> _openDeepLinkedSession(RemoteDevice device, String sessionId) async {
    _openingDeepLink = true;
    try {
      if (_tab != 0 && mounted) _selectTab(0);
      final cachedList = SessionWatchService.instance.sessionsOf(device.id) ?? const [];
      final health = SessionWatchService.instance.healthOf(device.id);
      final client = DirectBridgeClient(device);
      AgentSession? target;
      for (final s in cachedList) {
        if (s.id == sessionId) {
          target = s;
          break;
        }
      }
      target ??= await client.getSession(sessionId, limit: 20);
      if (!mounted) return;
      final providers = health?.providers ?? const <AgentProviderInfo>[];
      final models = providers
          .where((p) => p.id == target!.providerId)
          .expand((p) => p.models)
          .toList();
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => ChatScreen(
            client: client,
            session: target!,
            availableModels: models,
            allSessions: cachedList,
            providers: providers,
            defaultWorkdir: target.workdir,
          ),
        ),
      );
    } catch (_) {
    } finally {
      _openingDeepLink = false;
    }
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
    if (primary != null && NativeBridge.pendingSessionIdNotifier.value != null) {
      _onPendingSessionLink();
    }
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
                          relayRepo: widget.relayRepo,
                          embedded: true,
                          sectionNotifier: _hostSection,
                        )
                      : const SizedBox.shrink(),
                  _mountedTabs.contains(2)
                      ? TerminalHubScreen(
                          deviceRepo: widget.deviceRepo,
                          embedded: true,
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
                      badgeDot: alerts.hasHostWarning || alerts.hasRelayWarning,
                      badgeTone: DockBadgeTone.warning,
                    ),
                    DockTabItem(
                      label: S.t('终端', 'Terminal'),
                      icon: LucideIcons.terminal,
                      activeIcon: LucideIcons.terminal,
                    ),
                    DockTabItem(
                      label: S.t('设置', 'Settings'),
                      icon: LucideIcons.settings,
                      activeIcon: LucideIcons.settings,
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
