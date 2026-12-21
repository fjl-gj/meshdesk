import 'dart:async';
import 'dart:collection';
import 'dart:math';

import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n/app_strings.dart';
import '../models/bridge_models.dart';
import '../models/remote_device.dart';
import 'app_preferences.dart';
import 'approval_center.dart';
import 'bridge_event_bus.dart';
import 'direct_bridge_client.dart';
import 'dock_alert_center.dart';
import 'endpoint_router.dart';
import 'native_bridge.dart';
import 'session_stream_manager.dart';
import 'session_summary_cache.dart';
import 'workspace_prefs.dart';
import 'task_outcome.dart';

/// Each paired PC owns its event stream, fallback timer and running set.
/// Selecting a different tab never changes which PCs are watched.
class _HostWatch {
  _HostWatch(this.device)
    : bus = BridgeEventBus.forDevice(device.id),
      streams = SessionStreamManager.forDevice(device.id),
      approvals = ApprovalCenter.forDevice(device.id);
  RemoteDevice device;
  final BridgeEventBus bus;
  final SessionStreamManager streams;
  final ApprovalCenter approvals;
  late final StreamSubscription<BridgeHubEvent> events;
  late final VoidCallback connectionChanged;
  BridgeHealthResult? health;
  List<AgentSession>? sessions;
  final turns = TaskRuns();
  Set<String> get running => turns.running;
  final localTurns = <String>{};
  int failed = 0;
  int revision = 0;
  bool pending = false;
  bool syncLoaded = false;
  Timer? timer;
  Future<void>? poll;

  String get id => device.id;
  Set<String> get active => {...running, ...streams.streamingSessionIds};
  Set<String> get background => backgroundTasksFor(
    active, WorkspacePrefs.instance.forDevice(id).watchedSessions,
    all: AppPreferences.instance.backgroundTasks,
  );
  bool same(RemoteDevice d) =>
      d.id == id &&
      d.endpoint == device.endpoint &&
      d.clientDeviceId == device.clientDeviceId &&
      d.sharedKey == device.sharedKey;
}

class SessionWatchService extends ChangeNotifier with WidgetsBindingObserver {
  SessionWatchService._() {
    WidgetsBinding.instance.addObserver(this);
    AppPreferences.instance.addListener(_onPrefsChanged);
    WorkspacePrefs.instance.addListener(_onPrefsChanged);
    NativeBridge.networkTransportNotifier.addListener(_networkChanged);
  }

  static final SessionWatchService instance = SessionWatchService._();
  final _hosts = <String, _HostWatch>{};
  final _waiting = Queue<Completer<void>>();
  int _inUse = 0;
  bool _foreground = true;
  String? _serviceKey;
  void Function(RemoteDevice device, String id)? onHostIdentified;
  String? get singleHost => _hosts.length == 1 ? _hosts.keys.single : null;

  BridgeHealthResult? healthOf(String id) => _hosts[id]?.health;
  List<AgentSession>? sessionsOf(String id) => _hosts[id]?.sessions;
  bool isRemoteRunning(String sessionId, {String? deviceId}) => deviceId == null
      ? _hosts.values.any((h) => h.running.contains(sessionId))
      : _hosts[deviceId]?.running.contains(sessionId) == true;

  bool _current(_HostWatch h) => identical(_hosts[h.id], h);
  bool _enabled(_HostWatch h) => _current(h) && (_foreground || h.background.isNotEmpty);

  void watchDevices(Iterable<RemoteDevice> devices) {
    final next = {
      for (final d in devices)
        if (d.mode == ConnectionMode.directBridge && d.hasE2ee) d.id: d,
    };
    for (final h in _hosts.values.toList()) {
      final d = next[h.id];
      if (d == null || !h.same(d)) {
        _hosts.remove(h.id);
        h.timer?.cancel();
        h.events.cancel();
        h.bus.connectedNotifier.removeListener(h.connectionChanged);
        h.streams.streamingIdsNotifier.removeListener(_streamsChanged);
        SessionStreamManager.release(h.id);
        ApprovalCenter.release(h.id);
        BridgeEventBus.release(h.id);
        DirectBridgeClient.resetConnectionPool(h.id);
        DockAlertCenter.instance.forgetHost(h.id);
      }
    }
    for (final d in next.values) {
      watchDevice(d);
    }
    _syncStatus();
  }

  void watchDevice(RemoteDevice device) {
    if (!device.hasE2ee || device.mode != ConnectionMode.directBridge) return;
    final existing = _hosts[device.id];
    if (existing != null) {
      if (existing.same(device)) {
        existing.device = device;
        existing.approvals.attachDevice(device);
      }
      return;
    }
    final h = _HostWatch(device);
    _hosts[h.id] = h;
    h.streams.appInBackground = !_foreground;
    h.streams.streamingIdsNotifier.addListener(_streamsChanged);
    h.events = h.bus.events.listen((e) => _event(h, e));
    h.connectionChanged = () {
      if (!_enabled(h)) return;
      _schedule(h, connect: false);
      if (h.bus.connected) unawaited(_poll(h, followUp: true));
    };
    h.bus.connectedNotifier.addListener(h.connectionChanged);
    unawaited(_restore(h));
    if (_enabled(h)) {
      h.approvals.attachDevice(device);
      _schedule(h);
      unawaited(_poll(h));
    }
  }

  Future<void> _restore(_HostWatch h) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!_current(h) || h.sessions != null) return;
      final list = SessionSummaryCache.read(prefs, h.id);
      if (list.isEmpty) return;
      h.sessions = list;
      notifyListeners();
    } catch (_) {}
  }

  void _streamsChanged() {
    for (final h in _hosts.values) {
      // A stream attached to a desktop turn has no local completion alert.
      h.localTurns.removeWhere((id) => !h.streams.sendsCompletion(id));
      h.localTurns.addAll(h.streams.streamingSessionIds.where(h.streams.sendsCompletion));
    }
    _syncStatus();
    if (!_foreground) _reschedule();
    notifyListeners();
  }

  void _onPrefsChanged() {
    _syncStatus();
    _reschedule();
  }

  void _syncStatus() {
    final alerts = DockAlertCenter.instance;
    alerts.updateRunningCount(_hosts.values.fold<int>(0, (count, h) => count + h.active.length));
    alerts.reportHostOffline({
      for (final h in _hosts.values)
        if (h.health?.reachable == false) h.id,
    });
    final watched = [
      if (!_foreground)
        for (final h in _hosts.values)
          for (final id in h.background) (h, id),
    ];
    if (watched.isEmpty) {
      if (_serviceKey != null) unawaited(NativeBridge.stopWatchService());
      _serviceKey = null;
      return;
    }
    final (host, id) = watched.first;
    final starred = WorkspacePrefs.instance.forDevice(host.id).isSessionWatched(id);
    final key = '${host.id}/$id/${watched.length}/$starred';
    if (key == _serviceKey) return;
    _serviceKey = key;
    final name = host.sessions?.where((s) => s.id == id).firstOrNull?.title ?? host.device.name;
    unawaited(
      NativeBridge.startWatchService(
        title: watched.length == 1
            ? (starred ? S.t('⭐ 正在守候：$name', '⭐ Watching: $name')
                : S.t('正在监听：$name', 'Watching: $name'))
            : S.t('正在监听 ${watched.length} 个任务', 'Watching ${watched.length} tasks'),
        body: S.t('任务结束后自动停止监听 · 点击查看进度', 'Stops when tasks end · Tap to view'),
        sessionId: id,
        deviceId: host.id,
      ),
    );
  }

  void _event(_HostWatch h, BridgeHubEvent evt) {
    if (!_enabled(h)) return;
    if (!const {
      'session_started',
      'session_finished',
      'session_created',
      'session_deleted',
    }.contains(evt.type)) {
      return;
    }
    h.revision++;
    final session = h.sessions
        ?.where(
          (s) =>
              s.id == evt.sessionId ||
              (evt.sessionId.isNotEmpty && s.remoteSessionId == evt.sessionId),
        )
        .firstOrNull;
    final id = session?.id ?? evt.sessionId;
    if (id.isNotEmpty) {
      if (evt.type == 'session_started') {
        if (!h.turns.start(id, evt.runId)) return;
        DockAlertCenter.instance.markSessionRead(id, deviceId: h.id);
        if (!h.streams.isStreaming(id)) h.localTurns.remove(id);
      } else if (evt.type == 'session_finished') {
        if (h.turns.finish(id, evt.runId)) {
          _complete(h, id, session, TaskOutcome.parse(evt.outcome), evt.title);
        }
      } else if (evt.type == 'session_deleted') {
        h.turns.remove(id);
        h.localTurns.remove(id);
      }
    }
    _syncStatus();
    notifyListeners();
    if (!_enabled(h)) _schedule(h);
    unawaited(_poll(h, followUp: true));
  }

  void _complete(_HostWatch h, String id, AgentSession? s, TaskOutcome outcome, [String title = '']) {
    // A locally streamed turn already issues its own completion notification.
    if (h.localTurns.remove(id)) return;
    if (!outcome.notify) {
      DockAlertCenter.instance.markSessionRead(id, deviceId: h.id);
      return;
    }
    if (_foreground && h.streams.activeVisibleSessionId == id) return;
    final important = WorkspacePrefs.instance.forDevice(h.id).isSessionWatched(id);
    DockAlertCenter.instance.markSessionCompletedUnread(id, deviceId: h.id, outcome: outcome);
    if (!important && !AppPreferences.instance.taskNotificationsEnabled) return;
    if (important) AppPreferences.instance.hapticMedium();
    final label = s?.title ?? title;
    unawaited(
      NativeBridge.notifyTask(
        '${important ? "⭐ " : ""}${h.device.name} · ${s?.projectName ?? label}',
        outcome.message(label.isEmpty ? h.device.name : label),
        important: important,
        deviceId: h.id,
        sessionId: id,
      ),
    );
  }

  void _schedule(_HostWatch h, {bool connect = true}) {
    h.timer?.cancel();
    if (!_enabled(h)) {
      h.bus.disconnect();
      return;
    }
    if (connect) h.bus.connect(h.device);
    final base = AppPreferences.instance.syncIntervalSeconds;
    final interval = !_foreground
        ? 15
        : h.bus.connected
        ? max(45, base * 3)
        : base;
    h.timer = Timer.periodic(Duration(seconds: interval), (_) => unawaited(_poll(h)));
  }

  void _reschedule() {
    for (final h in _hosts.values) {
      _schedule(h);
    }
  }

  void _networkChanged() {
    final kind = NativeBridge.networkTransportNotifier.value;
    EndpointRouter.instance.setNetworkTransport(kind);
    if (kind == 'none') return;
    DirectBridgeClient.resetConnectionPool();
    for (final h in _hosts.values.where(_enabled)) {
      h.bus.reconnectNow();
      unawaited(_poll(h, followUp: true));
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    for (final h in _hosts.values) {
      h.streams.appInBackground = !_foreground;
      if (_foreground) h.approvals.attachDevice(h.device);
      _schedule(h);
      if (_foreground) unawaited(_poll(h, followUp: true));
    }
    _syncStatus();
  }

  Future<void> pollNow({RemoteDevice? overrideDevice}) async {
    await Future.wait([
      for (final h in _hosts.values)
        if (overrideDevice == null || overrideDevice.id == h.id) _poll(h),
    ]);
  }

  Future<void> _poll(_HostWatch h, {bool followUp = false}) {
    if (!_enabled(h)) return Future.value();
    if (h.poll != null) {
      h.pending |= followUp;
      return h.poll!;
    }
    return h.poll = _fetch(h).whenComplete(() {
      h.poll = null;
      if (h.pending && _enabled(h)) {
        h.pending = false;
        unawaited(_poll(h));
      }
    });
  }

  Future<void> _fetch(_HostWatch h) async {
    if (_inUse >= 4) {
      final ready = Completer<void>();
      _waiting.add(ready);
      await ready.future;
    } else {
      _inUse++;
    }
    try {
      if (!_enabled(h)) return;
      final revision = h.revision;
      final client = DirectBridgeClient(h.device);
      final health = await client.checkHealth();
      if (!_current(h)) return;
      final prev = h.health;
      if (!health.reachable) {
        if (++h.failed < 2 && prev?.reachable == true) return;
        h.health = BridgeHealthResult(
          reachable: false,
          message: health.message,
          remoteDeviceName: prev?.remoteDeviceName,
          providers: prev?.providers ?? health.providers,
          defaultWorkdir: prev?.defaultWorkdir,
          version: prev?.version,
          activeEndpoint: prev?.activeEndpoint ?? '',
          routeKind: prev?.routeKind ?? health.routeKind,
        );
      } else {
        h.failed = 0;
        h.health = health;
        if (health.e2eeVerified && health.hostId != null && h.device.instanceId == null) {
          onHostIdentified?.call(h.device, health.hostId!);
        }
        if (prev != null &&
            prev.activeEndpoint.isNotEmpty &&
            prev.activeEndpoint != health.activeEndpoint) {
          h.bus.reconnectNow();
        }
        unawaited(h.approvals.refresh());
        if (!h.syncLoaded) unawaited(_syncPrefs(h, client));
        final list = await client.listSessions();
        if (!_current(h) || revision != h.revision) return;
        for (final s in list) {
          if (s.running) {
            if (h.turns.start(s.id, s.runId)) {
              DockAlertCenter.instance.markSessionRead(s.id, deviceId: h.id);
            }
          } else if (h.turns.finish(s.id, s.runId)) {
            _complete(h, s.id, s, TaskOutcome.parse(s.outcome));
          }
        }
        h.turns.retain(list.map((s) => s.id));
        h.sessions = list;
        h.localTurns.retainAll(h.active);
        unawaited(SessionSummaryCache.save(h.id, list));
      }
    } catch (_) {
      // Keep the last valid host snapshot when a refresh fails.
    } finally {
      if (_waiting.isNotEmpty) {
        _waiting.removeFirst().complete();
      } else {
        _inUse--;
      }
      if (_current(h)) {
        _syncStatus();
        if (!_foreground && !_enabled(h)) _schedule(h);
        notifyListeners();
      }
    }
  }

  Future<void> _syncPrefs(_HostWatch h, DirectBridgeClient client) async {
    final sync = await client.getWorkspaceSync();
    if (!_current(h) || sync == null) return;
    h.syncLoaded = true;
    final watched = sync['watchedSessions'];
    if (watched is List && watched.isNotEmpty) {
      await WorkspacePrefs.instance
          .forDevice(h.id)
          .mergeWatchedFromSync(watched.whereType<String>());
    }
  }
}
