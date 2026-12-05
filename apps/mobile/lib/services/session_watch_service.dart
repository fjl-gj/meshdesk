import 'dart:async';
import 'package:material_ui/material_ui.dart';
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
import 'workspace_prefs.dart';

/// Foreground background watcher that polls the active bridge every 10s,
/// tracks remote running sessions, and notifies when computer-side tasks finish.
class SessionWatchService extends ChangeNotifier with WidgetsBindingObserver {
  SessionWatchService._() {
    WidgetsBinding.instance.addObserver(this);
    SessionStreamManager.instance.streamingIdsNotifier
        .addListener(_syncCombinedRunningCount);
    AppPreferences.instance.addListener(_onPrefsChanged);
    BridgeEventBus.instance.connectedNotifier.addListener(_onBusConnChanged);
    BridgeEventBus.instance.events.listen(_onHubEvent);
    NativeBridge.networkTransportNotifier.addListener(_onNetworkTransportChanged);
  }

  void _onNetworkTransportChanged() {
    final kind = NativeBridge.networkTransportNotifier.value;
    EndpointRouter.instance.setNetworkTransport(kind);
    if (_device == null || kind == 'none') return;
    if (_foreground || _hasActiveWatchedSession()) {
      BridgeEventBus.instance.reconnectNow();
      unawaited(pollNow());
    }
  }

  static final SessionWatchService instance = SessionWatchService._();

  RemoteDevice? _device;
  Timer? _timer;
  int _timerIntervalSec = 10;
  bool _inFlight = false;
  bool _pendingPoll = false;
  bool _foreground = true;
  bool _watchServiceRunning = false;

  void _syncForegroundWatchService() {
    final activeIds = _activeWatchedSessionIds();
    final shouldRun = !_foreground && activeIds.isNotEmpty && _device != null;
    if (shouldRun) {
      final firstId = activeIds.first;
      final list = _sessionsByDevice[_device!.id] ?? const <AgentSession>[];
      AgentSession? first;
      for (final s in list) {
        if (s.id == firstId) {
          first = s;
          break;
        }
      }
      final title = activeIds.length == 1
          ? S.t(
              '⭐ 正在守候：${first?.title ?? '重要会话'}',
              '⭐ Watching: ${first?.title ?? 'Important session'}',
            )
          : S.t(
              '⭐ 正在守候 ${activeIds.length} 个重要会话',
              '⭐ Watching ${activeIds.length} important sessions',
            );
      final body = S.t(
        '完成后将弹窗震动提醒 · 点击查看进度',
        'Will alert with sound & vibration when done · Tap to view',
      );
      _watchServiceRunning = true;
      unawaited(NativeBridge.startWatchService(
        title: title,
        body: body,
        sessionId: firstId,
      ));
    } else if (_watchServiceRunning) {
      _watchServiceRunning = false;
      unawaited(NativeBridge.stopWatchService());
    }
  }

  List<String> _activeWatchedSessionIds() {
    final watched = WorkspacePrefs.instance.watchedSessions;
    if (watched.isEmpty) return const [];
    final out = <String>[];
    for (final id in watched) {
      if (_remoteRunningIds.contains(id) ||
          SessionStreamManager.instance.isStreaming(id)) {
        out.add(id);
      }
    }
    return out;
  }

  void _onPrefsChanged() {
    final nextSec = _desiredIntervalSec();
    if (nextSec != _timerIntervalSec && _timer != null) {
      _stopTimer();
      _ensureTimer();
    }
  }

  void _onBusConnChanged() {
    if (_timer != null) {
      _stopTimer();
      _ensureTimer();
    }
  }

  void _onHubEvent(BridgeHubEvent evt) {
    if ((!_foreground && !_hasActiveWatchedSession()) || _device == null) return;
    if (evt.type == 'session_started' ||
        evt.type == 'session_finished' ||
        evt.type == 'session_created' ||
        evt.type == 'session_deleted') {
      if (_inFlight) {
        _pendingPoll = true;
      } else {
        unawaited(pollNow());
      }
    }
  }

  bool _hasActiveWatchedSession() {
    final watched = WorkspacePrefs.instance.watchedSessions;
    if (watched.isEmpty) return false;
    for (final id in watched) {
      if (_remoteRunningIds.contains(id) ||
          SessionStreamManager.instance.isStreaming(id)) {
        return true;
      }
    }
    return false;
  }

  int _desiredIntervalSec() {
    if (!_foreground) return 15;
    final base = AppPreferences.instance.syncIntervalSeconds;
    if (BridgeEventBus.instance.connected) {
      final relaxed = base * 3;
      return relaxed < 45 ? 45 : relaxed;
    }
    return base;
  }

  final Map<String, BridgeHealthResult> _healthByDevice = {};
  final Map<String, List<AgentSession>> _sessionsByDevice = {};
  final Map<String, bool> _prevRunningBySession = {};
  final Map<String, int> _healthFailStreak = {};
  Set<String> _remoteRunningIds = const {};

  BridgeHealthResult? healthOf(String deviceId) => _healthByDevice[deviceId];
  List<AgentSession>? sessionsOf(String deviceId) => _sessionsByDevice[deviceId];
  bool isRemoteRunning(String sessionId) => _remoteRunningIds.contains(sessionId);

  void watchDevice(RemoteDevice? device) {
    if (device == null ||
        device.mode != ConnectionMode.directBridge ||
        !device.hasE2ee) {
      _device = null;
      _stopTimer();
      BridgeEventBus.instance.disconnect();
      ApprovalCenter.instance.attachDevice(null);
      _remoteRunningIds = const {};
      _syncCombinedRunningCount();
      return;
    }
    final changed = _device?.id != device.id ||
        _device?.endpoint != device.endpoint ||
        _device?.sharedKey != device.sharedKey;
    _device = device;
    if (changed) {
      _prevRunningBySession.clear();
      _remoteRunningIds = const {};
    }
    if (_foreground) {
      BridgeEventBus.instance.connect(_device);
      ApprovalCenter.instance.attachDevice(_device);
    }
    _ensureTimer();
    if (changed) {
      unawaited(pollNow());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (_foreground) {
      _syncForegroundWatchService();
      BridgeEventBus.instance.connect(_device);
      ApprovalCenter.instance.attachDevice(_device);
      unawaited(ApprovalCenter.instance.refresh());
      _stopTimer();
      _ensureTimer();
      unawaited(pollNow());
    } else if (_hasActiveWatchedSession()) {
      // Keep lightweight watch + Android foreground service alive while an important session runs.
      _syncForegroundWatchService();
      _stopTimer();
      _ensureTimer();
    } else {
      _syncForegroundWatchService();
      BridgeEventBus.instance.disconnect();
      _stopTimer();
    }
  }

  void _ensureTimer() {
    if ((!_foreground && !_hasActiveWatchedSession()) ||
        _device == null ||
        _timer != null) {
      return;
    }
    _timerIntervalSec = _desiredIntervalSec();
    _timer = Timer.periodic(Duration(seconds: _timerIntervalSec), (_) {
      unawaited(pollNow());
    });
  }

  void _stopTimer() {
    _timer?.cancel();
    _timer = null;
  }

  Future<void> pollNow({RemoteDevice? overrideDevice}) async {
    final target = overrideDevice ?? _device;
    if (target == null || _inFlight) return;
    _inFlight = true;
    try {
      final client = DirectBridgeClient(target);
      final healthFuture = client.checkHealth();
      final listFuture = client.listSessions().then<List<AgentSession>?>(
            (v) => v,
            onError: (_) => null,
          );
      final prevHealth = _healthByDevice[target.id];
      final prevEndpoint = prevHealth?.activeEndpoint ?? '';
      final health = await healthFuture;
      if (!health.reachable) {
        final streak = (_healthFailStreak[target.id] ?? 0) + 1;
        _healthFailStreak[target.id] = streak;
        // Tolerate a single transient probe hiccup (e.g. post-turn disk flush / NAT switch).
        if (streak < 2 && prevHealth != null && prevHealth.reachable) {
          return;
        }
        _healthByDevice[target.id] = BridgeHealthResult(
          reachable: false,
          remoteDeviceName: prevHealth?.remoteDeviceName ?? health.remoteDeviceName,
          version: prevHealth?.version ?? health.version,
          providers: (prevHealth != null && prevHealth.providers.isNotEmpty)
              ? prevHealth.providers
              : health.providers,
          defaultWorkdir: (prevHealth?.defaultWorkdir ?? '').isNotEmpty
              ? prevHealth!.defaultWorkdir
              : health.defaultWorkdir,
          activeEndpoint: prevEndpoint,
          routeKind: prevHealth?.routeKind ?? health.routeKind,
          message: health.message,
        );
        DockAlertCenter.instance.reportHostOffline({target.id});
        notifyListeners();
        return;
      }
      _healthFailStreak[target.id] = 0;
      _healthByDevice[target.id] = health;
      if (health.activeEndpoint.isNotEmpty &&
          prevEndpoint.isNotEmpty &&
          health.activeEndpoint != prevEndpoint) {
        BridgeEventBus.instance.reconnectNow();
      }
      DockAlertCenter.instance.reportHostOffline(const {});
      final list = await listFuture;
      if (list != null) {
        _sessionsByDevice[target.id] = list;
        _diffRunningStates(list);
      }
      notifyListeners();
    } catch (_) {
    } finally {
      _inFlight = false;
      if (_pendingPoll && _foreground && _device != null) {
        _pendingPoll = false;
        unawaited(pollNow());
      }
    }
  }

  void _diffRunningStates(List<AgentSession> list) {
    final nextRunning = <String>{};
    final localStreaming = SessionStreamManager.instance.streamingSessionIds;
    final visibleId = SessionStreamManager.instance.activeVisibleSessionId;

    for (final s in list) {
      if (s.running) nextRunning.add(s.id);
      final wasRunning = _prevRunningBySession[s.id] == true;
      if (wasRunning && !s.running && !localStreaming.contains(s.id)) {
        final isImportant = WorkspacePrefs.instance.isSessionWatched(s.id);
        final shouldAlert = visibleId != s.id || !_foreground;
        if (shouldAlert) {
          DockAlertCenter.instance.markSessionCompletedUnread(s.id);
          if (isImportant) {
            AppPreferences.instance.hapticMedium();
            NativeBridge.notifyTask(
              S.t('⭐ 重要会话已完成 · ${s.projectName}', '⭐ Important Session Done · ${s.projectName}'),
              S.t('${s.title} 已执行结束，点击查看结果', '${s.title} has finished — tap to review'),
              important: true,
              sessionId: s.id,
            );
          } else if (AppPreferences.instance.taskNotificationsEnabled) {
            NativeBridge.notifyTask(
              '${s.projectName} · ${s.title}',
              S.t('电脑端智能体任务已完成', 'Desktop agent task completed'),
              sessionId: s.id,
            );
          }
        }
      }
      _prevRunningBySession[s.id] = s.running;
    }
    _remoteRunningIds = nextRunning;
    _syncCombinedRunningCount();
    _syncForegroundWatchService();
    if (!_foreground && !_hasActiveWatchedSession()) {
      BridgeEventBus.instance.disconnect();
      _stopTimer();
    }
  }

  void _syncCombinedRunningCount() {
    final merged = <String>{
      ..._remoteRunningIds,
      ...SessionStreamManager.instance.streamingSessionIds,
    };
    DockAlertCenter.instance.updateRunningCount(merged.length);
  }
}
