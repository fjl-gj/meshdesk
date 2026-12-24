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
  Set<String> get running => offline ? const {} : turns.running;
  final localTurns = <String>{};
  int failed = 0;
  int cursor = -1;
  late final Future<void> restored;
  SharedPreferences? prefs;
  final delivered = <String>{};
  DateTime? lastSave;
  void checkpoint() {
    final store = prefs;
    if (store == null || cursor < 0) return;
    lastSave = DateTime.now();
    unawaited(SessionSummaryCache.saveTurns(store, id, device.clientDeviceId!, cursor, delivered));
  }

  bool initialized = false;
  Timer? retry;
  Timer? expiry;
  bool get offline => health?.reachable == false;
  bool get syncing => !initialized && health?.failure == null;
  Completer<void>? interrupted;
  void interrupt() {
    interrupted?.complete();
    interrupted = null;
    revision++;
    poll = null;
    pending = false;
    retry?.cancel();
    retry = null;
  }
  int revision = 0;
  bool pending = false;
  bool syncLoaded = false;
  Timer? timer;
  Future<void>? poll;

  String get id => device.id;
  Set<String> get active => offline ? const {} : {...running, ...streams.streamingSessionIds};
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
    NativeBridge.networkPathNotifier.addListener(_networkChanged);
    EndpointRouter.instance.setNetworkTransport(NativeBridge.networkTransportNotifier.value);
  }

  static final SessionWatchService instance = SessionWatchService._();
  final _hosts = <String, _HostWatch>{};
  final _reachability = RelayReachability();
  final _waiting = Queue<Completer<void>>();
  int _inUse = 0;
  bool _foreground = true;
  ({String title, String body, String? deviceId, String? sessionId})? _watchNotification;
  void Function(RemoteDevice device, String id)? onHostIdentified;
  String? get singleHost => _hosts.length == 1 ? _hosts.keys.single : null;

  BridgeHealthResult? healthOf(String id) => _hosts[id]?.health;
  bool syncing(String id) => _hosts[id]?.syncing ?? true;
  bool get _noNetwork => NativeBridge.networkTransportNotifier.value == 'none';

  // Unknown reachability is not proof that the paired computers went offline.
  BridgeFailure? commonFailure(Iterable<String> ids) {
    final causes = <BridgeFailure?>{for (final id in ids) healthOf(id)?.failure};
    if (causes.isEmpty || causes.contains(null)) return null;
    if (causes.length == 1) return causes.single;
    if (causes.contains(BridgeFailure.connectivity)) return BridgeFailure.connectivity;
    return BridgeFailure.transport;
  }
  List<AgentSession>? sessionsOf(String id) => _hosts[id]?.sessions;
  bool isRemoteRunning(String sessionId, {String? deviceId}) => deviceId == null
      ? _hosts.values.any((h) => h.running.contains(sessionId))
      : _hosts[deviceId]?.running.contains(sessionId) == true;

  bool _current(_HostWatch h) => identical(_hosts[h.id], h);
  // The foreground service counts tasks, not subscriptions. Idle paired
  // hosts must still be able to report the first event of a new turn.
  bool _enabled(_HostWatch h) => !_noNetwork && _current(h) && (_foreground ||
      AppPreferences.instance.backgroundTasks ||
      WorkspacePrefs.instance.forDevice(h.id).watchedSessions.isNotEmpty);

  void watchDevices(Iterable<RemoteDevice> devices) {
    final next = {
      for (final d in devices)
        if (d.mode == ConnectionMode.directBridge && d.hasE2ee) d.id: d,
    };
    for (final h in _hosts.values.toList()) {
      final d = next[h.id];
      if (d == null || !h.same(d)) {
        _hosts.remove(h.id);
        h.interrupt();
        h.timer?.cancel();
        h.retry?.cancel();
        h.expiry?.cancel();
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
    if (_hosts.isEmpty) _reachability.reset();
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
      if (h.bus.connected || h.active.isNotEmpty) {
        if (h.bus.connected) unawaited(h.approvals.refresh());
        unawaited(_poll(h, followUp: true));
      }
    };
    h.bus.connectedNotifier.addListener(h.connectionChanged);
    h.restored = _restore(h);
    if (!_enabled(h)) h.approvals.networkChanged(available: false);
    h.approvals.attachDevice(device);
    if (_noNetwork) {
      _markUnavailable(h, BridgeFailure.network);
    } else if (_enabled(h)) {
      _schedule(h);
      unawaited(_poll(h));
    }
  }

  Future<void> _restore(_HostWatch h) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!_current(h)) return;
      h.prefs = prefs;
      final saved = SessionSummaryCache.readTurns(prefs, h.id, h.device.clientDeviceId!);
      if (saved != null) {
        h.cursor = saved.cursor;
        h.delivered.addAll(saved.delivered);
        for (final id in saved.delivered) {
          h.turns.remember(id);
        }
      }
      if (h.sessions != null) return;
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
    _reschedule();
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
        if (h.health?.failure == BridgeFailure.offline || h.health?.failure == BridgeFailure.auth) h.id,
    });
    final watched = [
      if (!_foreground)
        for (final h in _hosts.values)
          for (final id in h.background) (h, id),
    ];
    for (final h in _hosts.values) {
      // Bound stale live state even if probes queue up behind other PCs.
      if (h.active.isEmpty || !_enabled(h)) {
        h.expiry?.cancel();
        h.expiry = null;
      } else {
        h.expiry ??= Timer(const Duration(seconds: 65), () {
          h.expiry = null;
          if (!_enabled(h) || h.active.isEmpty) return;
          _markUnavailable(h, BridgeFailure.transport);
          _syncStatus();
          notifyListeners();
          unawaited(_poll(h, followUp: true));
        });
      }
    }
    final keepWatching = !_foreground && _hosts.isNotEmpty && AppPreferences.instance.keepWatching;
    if (watched.isEmpty && !keepWatching) {
      if (_watchNotification != null) unawaited(NativeBridge.stopWatchService());
      _watchNotification = null;
      return;
    }
    // Transition in place so Android never revokes background network access
    // between the last task ending and the next PC sending its first event.
    if (watched.isEmpty) {
      final total = _hosts.length;
      final cause = commonFailure(_hosts.keys);
      _showWatchNotification(
        title: S.t('正在监听已配对设备', 'Watching paired PCs'),
        body: cause == BridgeFailure.offline
            ? S.t('所有设备均离线，等待重新连接', 'All PCs offline · Waiting to reconnect')
            : cause?.label ?? S.t('等待新任务和审批 · 已配对 $total 台', 'Waiting for tasks and approvals · $total paired'),
      );
      return;
    }
    final (host, id) = watched.first;
    final starred = WorkspacePrefs.instance.forDevice(host.id).isSessionWatched(id);
    final name = host.sessions?.where((s) => s.id == id).firstOrNull?.title ?? host.device.name;
    _showWatchNotification(
      title: watched.length == 1
          ? (starred ? S.t('⭐ 正在守候：$name', '⭐ Watching: $name')
              : S.t('正在监听：$name', 'Watching: $name'))
          : S.t('正在监听 ${watched.length} 个任务', 'Watching ${watched.length} tasks'),
      body: keepWatching
          ? S.t('任务结束后继续监听所有设备 · 点击查看进度', 'Keeps watching all PCs after tasks end · Tap to view')
          : S.t('任务结束后自动停止监听 · 点击查看进度', 'Stops when tasks end · Tap to view'),
      sessionId: id,
      deviceId: host.id,
    );
  }

  void _showWatchNotification({
    required String title,
    required String body,
    String? sessionId,
    String? deviceId,
  }) {
    final next = (title: title, body: body, sessionId: sessionId, deviceId: deviceId);
    if (_watchNotification == next) return;
    _watchNotification = next;
    unawaited(NativeBridge.startWatchService(
      title: title,
      body: body,
      sessionId: sessionId,
      deviceId: deviceId,
    ));
  }

  void _event(_HostWatch h, BridgeHubEvent evt) {
    if (!_enabled(h)) return;
    if (!const {
      'session_started',
      'session_finished',
      'project_access_changed',
      'session_created',
      'session_deleted',
    }.contains(evt.type)) {
      return;
    }
    final session = h.sessions
        ?.where(
          (s) =>
              s.id == evt.sessionId ||
              (s.projectAccess.isEmpty && evt.sessionId.isNotEmpty && s.remoteSessionId == evt.sessionId),
        )
        .firstOrNull;
    final id = session?.id ?? evt.sessionId;
    if (id.isNotEmpty) {
      if (evt.type == 'session_started') {
        if (!h.turns.start(id, evt.runId)) return;
        DockAlertCenter.instance.markSessionRead(id, deviceId: h.id);
        if (!h.streams.isStreaming(id)) h.localTurns.remove(id);
      } else if (evt.type == 'session_finished') {
        final outcome = TaskOutcome.parse(evt.outcome);
        if (h.turns.reconcile(id, evt.runId, outcome, baseline: false)) {
          _complete(h, id, session, outcome, evt.title);
          if (evt.runId.isNotEmpty && h.delivered.add(evt.runId)) {
            if (h.delivered.length > 256) h.delivered.remove(h.delivered.first);
            h.checkpoint();
          }
        }
      } else if (evt.type == 'session_deleted') {
        h.turns.remove(id);
        h.localTurns.remove(id);
      }
    }
    h.revision++;
    _syncStatus();
    notifyListeners();
    _schedule(h);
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
    if (!important && (!AppPreferences.instance.taskNotificationsEnabled ||
        (!_foreground && !AppPreferences.instance.backgroundTasks))) {
      return;
    }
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
      h.retry?.cancel();
      h.retry = null;
      h.bus.disconnect(preserveCursor: true);
      h.approvals.setPaused(true);
      return;
    }
    h.approvals.setPaused(false);
    if (connect) h.bus.connect(h.device);
    final base = AppPreferences.instance.syncIntervalSeconds;
    final interval = h.active.isNotEmpty
        ? (_foreground ? min(base, 15) : 15)
        : !_foreground
        ? (h.bus.connected || h.offline ? 60 : 20)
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
    _reachability.reset();
    final kind = NativeBridge.networkTransportNotifier.value;
    EndpointRouter.instance.setNetworkTransport(kind);
    DirectBridgeClient.resetConnectionPool();
    for (final h in _hosts.values) {
      h.interrupt();
      h.failed = 0;
      h.approvals.networkChanged(available: _enabled(h));
      if (_noNetwork) {
        _markUnavailable(h, BridgeFailure.network);
      } else {
        if (h.health?.failure == BridgeFailure.network) {
          _markUnavailable(h, BridgeFailure.transport);
        } else {
          if (_enabled(h)) h.bus.reconnectNow();
          _schedule(h);
        }
        unawaited(_poll(h));
      }
    }
    _syncStatus();
    notifyListeners();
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
    final epoch = h.interrupted = Completer<void>();
    return h.poll = _fetch(h, epoch).whenComplete(() {
      if (epoch.isCompleted) return;
      h.interrupted = null;
      h.poll = null;
      if (h.pending && _enabled(h)) {
        h.pending = false;
        unawaited(_poll(h));
      }
    });
  }

  void _markUnavailable(_HostWatch h, BridgeFailure cause) {
    if (h.health?.failure == cause) return;
    final prev = h.health;
    h.health = BridgeHealthResult(
      reachable: false,
      failure: cause,
      message: cause.label,
      remoteDeviceName: prev?.remoteDeviceName,
      providers: prev?.providers ?? const [],
      defaultWorkdir: prev?.defaultWorkdir,
      version: prev?.version,
      activeEndpoint: prev?.activeEndpoint ?? '',
      routeKind: prev?.routeKind ?? '',
    );
    h.turns.suspend();
    h.sessions = h.sessions?.map((s) => s.running
        ? AgentSession.fromJson({...s.toSummaryJson(), 'running': false})
        : s).toList();
    _schedule(h);
  }

  void _failed(_HostWatch h, BridgeFailure cause) {
    if (!_enabled(h)) return;
    if (++h.failed >= 2 || (h.health == null && h.active.isEmpty)) {
      _markUnavailable(h, cause);
      if (cause == BridgeFailure.auth) return;
    }
    final delay = min(2 << min(h.failed - 1, 4), cause == BridgeFailure.offline ? 30 : 15);
    h.retry ??= Timer(Duration(seconds: delay), () {
      h.retry = null;
      if (_enabled(h)) unawaited(_poll(h));
    });
  }

  Future<void> _fetch(_HostWatch h, Completer<void> epoch) async {
    if (_inUse >= 4) {
      final ready = Completer<void>();
      _waiting.add(ready);
      await ready.future;
    } else {
      _inUse++;
    }
    try {
      if (epoch.isCompleted || !_enabled(h)) return;
      await h.restored;
      if (epoch.isCompleted || !_enabled(h)) return;
      await Future.any([_refreshHost(h, epoch), epoch.future]);
    } finally {
      if (_waiting.isNotEmpty) {
        _waiting.removeFirst().complete();
      } else {
        _inUse--;
      }
      if (_current(h) && !epoch.isCompleted) {
        _syncStatus();
        if (!_foreground && !_enabled(h)) _schedule(h);
        notifyListeners();
      }
    }
  }

  Future<void> _refreshHost(_HostWatch h, Completer<void> epoch) async {
    try {
      final revision = h.revision;
      final client = DirectBridgeClient(h.device);
      final initialRoute = EndpointRouter.instance.activeBaseFor(h.device);
      final healthFuture = client.checkHealth(retry: false, current: () => !epoch.isCompleted && _current(h));
      // First load and recovery should cost one round trip, not two. The
      // per-host slot still limits catalog fetches to four concurrently.
      final parallel = h.failed == 0 && (!h.initialized || h.offline);
      final early = parallel
          ? client.listSessionSnapshot(afterTurn: h.cursor, watcher: true)
              .then<SessionSnapshot?>((s) => s, onError: (_) => null)
          : null;
      final health = await healthFuture;
      if (epoch.isCompleted || !_enabled(h)) return;
      final prev = h.health;
      if (!health.reachable) {
        var cause = health.failure ?? BridgeFailure.transport;
        if (cause == BridgeFailure.transport &&
            Uri.tryParse(health.activeEndpoint)?.host == 'relay.meshdeskai.com') {
          cause = await _reachability.diagnose();
          if (epoch.isCompleted || !_enabled(h)) return;
        }
        _failed(h, cause);
        // Keep the slot until the parallel read has also finished.
        await early;
      } else {
        if (health.e2eeVerified && health.hostId != null && h.device.instanceId == null) {
          onHostIdentified?.call(h.device, health.hostId!);
        }
        final switched = initialRoute != health.activeEndpoint;
        if (switched || (h.offline && !h.bus.connected) || (prev != null &&
            prev.activeEndpoint.isNotEmpty &&
            prev.activeEndpoint != health.activeEndpoint)) {
          h.bus.reconnectNow();
        }
        unawaited(h.approvals.refresh());
        if (!h.syncLoaded) unawaited(_syncPrefs(h, client));
        // A previous Wi-Fi route can still be timing out when the relay wins.
        // Read on the verified route without waiting for that old socket.
        final snapshot = early != null && !switched
            ? await early
            : await client.listSessionSnapshot(afterTurn: h.cursor, watcher: true);
        if (epoch.isCompleted || !_enabled(h) || revision != h.revision) return;
        if (snapshot == null) {
          _failed(h, BridgeFailure.catalog);
          return;
        }
        _applySnapshot(h, health, snapshot);
      }
    } catch (_) {
      if (!epoch.isCompleted) _failed(h, BridgeFailure.catalog);
    }
  }

  void _applySnapshot(_HostWatch h, BridgeHealthResult health, SessionSnapshot snapshot) {
    final prev = h.health;
    h.failed = 0;
    h.retry?.cancel();
    h.retry = null;
    h.expiry?.cancel();
    h.expiry = null;
    h.health = health;
    final list = snapshot.sessions;
    final wasActive = h.active.isNotEmpty;
    // Consume the log first: several turns may share a session row.
    if (snapshot.completed.isNotEmpty) {
      final byId = {for (final row in list) row.id: row};
      for (final row in list) {
        if (row.projectAccess.isEmpty && row.remoteSessionId?.isNotEmpty == true) {
          byId.putIfAbsent(row.remoteSessionId!, () => row);
        }
      }
      for (final turn in snapshot.completed) {
        final row = byId[turn.sessionId];
        if (row == null || turn.runId.isEmpty) continue;
        final outcome = TaskOutcome.parse(turn.outcome);
        if (h.turns.reconcile(row.id, turn.runId, outcome, baseline: h.cursor < 0 && !h.initialized)) {
          _complete(h, row.id, row, outcome);
        }
      }
    }
    for (final s in list) {
      if (s.running) {
        if (h.turns.start(s.id, s.runId)) {
          DockAlertCenter.instance.markSessionRead(s.id, deviceId: h.id);
        }
      } else {
        final outcome = TaskOutcome.parse(s.outcome);
        if (h.turns.reconcile(s.id, s.runId, outcome, baseline: !h.initialized)) {
          _complete(h, s.id, s, outcome);
        }
        h.turns.remove(s.id);
      }
    }
    h.initialized = true;
    final next = snapshot.cursor ?? -1;
    if (next != h.cursor || h.delivered.isNotEmpty || h.lastSave == null ||
        DateTime.now().difference(h.lastSave!) >= const Duration(hours: 1)) {
      h.cursor = next;
      h.delivered.clear();
      h.checkpoint();
    }
    h.turns.retain(list.map((s) => s.id));
    if (wasActive != h.active.isNotEmpty || prev?.reachable != true) _schedule(h);
    h.sessions = list;
    h.localTurns.retainAll(h.active);
    unawaited(SessionSummaryCache.save(h.id, list));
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
