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
import '../services/workspace_prefs.dart';
import '../services/cloud_account_service.dart';
import '../widgets/add_device_sheet.dart';
import '../widgets/floating_dock_bar.dart';
import 'chat_screen.dart';
import 'direct_workspace_screen.dart';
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

class _MainShellScreenState extends State<MainShellScreen> with WidgetsBindingObserver {
  int _tab = 0;
  final Set<int> _mountedTabs = {0};
  final ValueNotifier<int> _hostSection = ValueNotifier<int>(0);
  bool _initialTabResolved = false;
  Timer? _updateProbeTimer;
  Timer? _directoryTimer;
  Set<(String, String?, String?)> _paired = {};

  void _syncDirectoryTimer() {
    _directoryTimer?.cancel();
    if (_tab != 1 || WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return;
    _directoryTimer = Timer.periodic(const Duration(seconds: 20), (_) {
      unawaited(CloudAccountService.instance.refreshHosts());
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _syncDirectoryTimer();
  }

  void _selectTab(int i) {
    if (i == 1) unawaited(CloudAccountService.instance.refreshHosts());
    _initialTabResolved = true;
    setState(() {
      _tab = i;
      _mountedTabs.add(i);
    });
    _syncDirectoryTimer();
    DockAlertCenter.instance.markTabVisited(i);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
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
    SessionWatchService.instance.onHostIdentified = widget.deviceRepo.rememberHostId;
    NativeBridge.pendingSessionIdNotifier.addListener(_onPendingSessionLink);
    unawaited(NativeBridge.initDeepLinkListener());
    _onDevicesChanged();
    _syncDirectoryTimer();
    _scheduleSilentUpdateProbe();
  }

  @override
  void dispose() {
    _updateProbeTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _directoryTimer?.cancel();
    _hostSection.dispose();
    NativeBridge.pendingSessionIdNotifier.removeListener(_onPendingSessionLink);
    widget.deviceRepo.removeListener(_onDevicesChanged);
    SessionWatchService.instance.onHostIdentified = null;
    SessionWatchService.instance.watchDevices(const []);
    super.dispose();
  }

  bool _openingDeepLink = false;
  String? _selectedHost;

  void _selectHost(String? id) {
    if (_selectedHost == id) return;
    setState(() => _selectedHost = id);
  }

  void _onPendingSessionLink() {
    if (!mounted || _openingDeepLink) return;
    final raw = NativeBridge.pendingSessionIdNotifier.value;
    if (raw == null || !widget.deviceRepo.isLoaded) return;
    final link = SessionLink.parse(raw);
    NativeBridge.clearPendingSessionId();
    if (link == null) return;
    final devices = widget.deviceRepo.displayDevices.where((d) =>
        d.mode == ConnectionMode.directBridge && d.hasE2ee);
    // A legacy notification without a host cannot disambiguate duplicate IDs.
    final device = link.deviceId != null
        ? devices.where((d) => d.id == link.deviceId).firstOrNull
        : devices.length == 1 ? devices.first : null;
    if (device == null || (link.clientDeviceId != null && device.clientDeviceId != link.clientDeviceId)) {
      _linkFailure();
      return;
    }
    // Some approval prompts apply to a PC without an associated chat.
    if (link.sessionId.isEmpty) {
      _selectHost(device.id);
      if (_tab != 0) _selectTab(0);
      if (Navigator.of(context).canPop()) {
        unawaited(Navigator.of(context).push<void>(
          MaterialPageRoute(builder: (_) => DirectWorkspaceScreen(device: device)),
        ));
      }
      return;
    }
    if (SessionStreamManager.forDevice(device.id).activeVisibleSessionId == link.sessionId &&
        (_selectedHost ?? devices.first.id) == device.id) {
      return;
    }
    _selectHost(device.id);
    unawaited(_openDeepLinkedSession(device, link.sessionId));
  }

  void _linkFailure() {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(S.t('无法确认通知对应的会话，请在原主机重新选择', 'Cannot identify this session. Select it on the original host.')),
    ));
  }

  Future<void> _openDeepLinkedSession(RemoteDevice device, String sessionId) async {
    _openingDeepLink = true;
    try {
      if (_tab != 0 && mounted) _selectTab(0);
      final cachedList = SessionWatchService.instance.sessionsOf(device.id) ?? const [];
      final health = SessionWatchService.instance.healthOf(device.id);
      final client = DirectBridgeClient(device);
      AgentSession? target = cachedList.where((s) => s.id == sessionId).firstOrNull;
      if (target == null) {
        final aliases = cachedList.where((s) => s.remoteSessionId == sessionId).take(2).toList();
        if (aliases.length > 1) {
          _linkFailure();
          return;
        }
        target = aliases.firstOrNull;
      }
      target ??= await client.getSession(sessionId, limit: 20);
      if (!mounted || !widget.deviceRepo.devices.any((d) =>
          d.id == device.id && d.clientDeviceId == device.clientDeviceId && d.sharedKey == device.sharedKey)) {
        return;
      }
      final providers = health?.providers ?? const <AgentProviderInfo>[];
      final models = providers
          .where((p) => p.id == target!.providerId)
          .expand((p) => p.models)
          .toList();
      unawaited(Navigator.of(context).push<void>(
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
      ));
    } catch (_) {
      _linkFailure();
    } finally {
      _openingDeepLink = false;
      if (mounted && NativeBridge.pendingSessionIdNotifier.value != null) {
        _onPendingSessionLink();
      }
    }
  }

  void _onDevicesChanged() {
    final devs = widget.deviceRepo.devices;
    if (devs.isNotEmpty) {
      widget.relayRepo.syncFromDevices(devs);
    }
    if (_selectedHost != null && !devs.any((d) => d.id == _selectedHost)) _selectedHost = null;
    final paired = widget.deviceRepo.displayDevices.where(
        (d) => d.mode == ConnectionMode.directBridge && d.hasE2ee);
    if (paired.length == 1 && widget.deviceRepo.isLoaded) {
      unawaited(WorkspacePrefs.instance.migrateSingleHost(paired.single.id));
    }
    SessionWatchService.instance.watchDevices(paired);
    // Includes manual add, QR pairing, re-pairing and restoring a backup.
    final bindings = {for (final d in paired) (d.id, d.clientDeviceId, d.instanceId)};
    if (bindings.length != _paired.length || !_paired.containsAll(bindings)) {
      _paired = bindings;
      unawaited(CloudAccountService.instance.refreshHosts(afterPairing: true));
    }
    if (NativeBridge.pendingSessionIdNotifier.value != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _onPendingSessionLink());
    }
    if (!_initialTabResolved && widget.deviceRepo.isLoaded) {
      _initialTabResolved = true;
      final target = paired.isNotEmpty ? 0 : 1;
      if (target != _tab && mounted) {
        setState(() {
          _tab = target;
          _mountedTabs.add(target);
        });
        _syncDirectoryTimer();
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
                      ? TickerMode(
                          enabled: _tab == 0,
                          child: SessionsHubScreen(
                            repo: widget.deviceRepo,
                            selectedId: _selectedHost,
                            onHostSelected: _selectHost,
                            onScanTap: _openScanner,
                          ),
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
