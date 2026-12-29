import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../l10n/app_strings.dart';
import '../models/bridge_models.dart';
import '../models/remote_device.dart';
import 'app_preferences.dart';
import 'bridge_event_bus.dart';
import 'direct_bridge_client.dart';
import 'native_bridge.dart';

/// Pending approvals and in-flight decisions belong to one paired PC.
class ApprovalCenter extends ChangeNotifier {
  ApprovalCenter._(BridgeEventBus bus) {
    _sub = bus.events.listen(_onHubEvent);
  }

  static final ApprovalCenter instance = ApprovalCenter._(BridgeEventBus.instance);
  static final _hosts = <String, ApprovalCenter>{};
  static ApprovalCenter forDevice(String? id) => id == null ? instance :
      _hosts.putIfAbsent(id, () => ApprovalCenter._(BridgeEventBus.forDevice(id)));
  static void release(String id) {
    final center = _hosts.remove(id);
    center?.attachDevice(null);
    center?._sub.cancel();
  }
  late final StreamSubscription<BridgeHubEvent> _sub;
  String get hostName => _device?.name ?? '';

  RemoteDevice? _device;
  List<PendingApproval> _items = const [];
  final Set<String> _notifiedIds = {};
  final Set<String> _busyIds = {};
  int _decisionRevision = 0;
  bool _fetching = false;
  Completer<void>? _queuedRead;
  void _resetReads() {
    _fetching = false;
    _queuedRead?.complete();
    _queuedRead = null;
  }

  bool _needsReconciliation = true;
  int _generation = 0;
  int _requestEpoch = 0;
  bool _paused = false;
  int _retrySeconds = 2;
  Timer? _retry;
  Timer? _expiry;

  // A network transition supersedes reads only. Never replay a decision POST.
  void setPaused(bool paused) {
    if (paused != _paused) networkChanged(available: !paused);
  }

  void networkChanged({required bool available}) {
    _paused = !available;
    _requestEpoch++;
    _resetReads();
    _retry?.cancel();
    _retry = null;
    _retrySeconds = 2;
    _needsReconciliation = true;
    if (available) unawaited(refresh());
  }

  void _cancelTimers() {
    _retry?.cancel();
    _retry = null;
    _expiry?.cancel();
    _expiry = null;
    _retrySeconds = 2;
  }

  void _expireLocally() {
    _expiry?.cancel();
    final target = _device;
    if (target == null) return;
    final now = DateTime.now();
    final pending = _items.where((it) => it.expiresAt?.isAfter(now) ?? true).toList();
    if (pending.length != _items.length) {
      _items = pending;
      final ids = pending.map((it) => it.id).toSet();
      _notifiedIds.retainAll(ids);
      unawaited(NativeBridge.syncApprovalNotifications(target.id, ids));
      notifyListeners();
    }
    final deadlines = pending.map((it) => it.expiresAt).whereType<DateTime>();
    if (deadlines.isNotEmpty) {
      final first = deadlines.reduce((a, b) => a.isBefore(b) ? a : b);
      _expiry = Timer(first.difference(now), _expireLocally);
    }
  }

  List<PendingApproval> get items => _items;
  bool isBusy(String id) => _busyIds.contains(id);

  void attachDevice(RemoteDevice? device) {
    final previous = _device;
    if (device == null || device.mode != ConnectionMode.directBridge || !device.hasE2ee) {
      _cancelTimers();
      if (previous != null) {
        unawaited(NativeBridge.syncApprovalNotifications(previous.id, const []));
      }
      _generation++;
      _device = null;
      _busyIds.clear();
      _notifiedIds.clear();
      _resetReads();
      if (_items.isNotEmpty) {
        _items = const [];
        notifyListeners();
      }
      return;
    }
    final changed =
        _device?.id != device.id ||
        _device?.clientDeviceId != device.clientDeviceId ||
        _device?.endpoint != device.endpoint ||
        _device?.sharedKey != device.sharedKey;
    _device = device;
    if (changed) {
      _cancelTimers();
      _needsReconciliation = true;
      if (previous != null && (previous.id != device.id ||
          previous.clientDeviceId != device.clientDeviceId || previous.sharedKey != device.sharedKey)) {
        unawaited(NativeBridge.syncApprovalNotifications(previous.id, const []));
      }
      _generation++;
      _busyIds.clear();
      _resetReads();
      _items = const [];
      _notifiedIds.clear();
      notifyListeners();
      unawaited(refresh());
    }
  }

  // Access changes invalidate even an otherwise successful in-flight read.
  // Transport outages alone do not discard outstanding approvals.
  void invalidateAccess() {
    _decisionRevision++;
    _requestEpoch++;
    _resetReads();
    _cancelTimers();
    _needsReconciliation = true;
    _notifiedIds.clear();
    final host = _device;
    if (host != null) {
      unawaited(NativeBridge.syncApprovalNotifications(host.id, const []));
    }
    if (_items.isNotEmpty) {
      _items = const [];
      notifyListeners();
    }
  }

  void _onHubEvent(BridgeHubEvent evt) {
    if (_device == null) return;
    if (evt.type == 'project_access_changed') {
      invalidateAccess();
      unawaited(refresh());
      return;
    }
    if (evt.type == 'approval_resolved') _decisionRevision++;
    if (evt.type == 'approval_requested' || evt.type == 'approval_resolved') {
      unawaited(refresh());
    }
  }

  Future<void> refresh() async {
    final target = _device;
    if (_paused || target == null) return;
    if (_fetching) {
      // All callers arriving during a read share the next authoritative
      // snapshot. In particular, awaiting refresh must not return stale items.
      return (_queuedRead ??= Completer<void>()).future;
    }
    final generation = _generation;
    final epoch = _requestEpoch;
    final revision = _decisionRevision;
    _retry?.cancel();
    _retry = null;
    _fetching = true;
    try {
      final list = await DirectBridgeClient(target).listPendingApprovals();
      if (_generation != generation || epoch != _requestEpoch || revision != _decisionRevision) return;
      _retrySeconds = 2;
      final now = DateTime.now();
      _items = {
        for (final it in list)
          if (it.id.isNotEmpty && (it.expiresAt?.isAfter(now) ?? true)) it.id: it,
      }.values.toList();
      _expireLocally();
      // Also reconcile alerts left by an earlier app process.
      final pendingIds = _items.map((it) => it.id).toSet();
      if (_needsReconciliation || !_notifiedIds.every(pendingIds.contains)) {
        unawaited(NativeBridge.syncApprovalNotifications(target.id, pendingIds));
        _needsReconciliation = false;
      }
      _notifiedIds.retainAll(pendingIds);
      for (final it in _items) {
        if (_notifiedIds.add(it.id)) {
          AppPreferences.instance.hapticMedium();
          final detail = it.command.trim().isNotEmpty
              ? '${it.reason} · ${it.command.trim()}'
              : it.reason;
          NativeBridge.notifyTask(
            S.t('⚠️ ${target.name} · 高风险操作待审批', '⚠️ ${target.name} · Approval Needed'),
            detail.length > 90 ? '${detail.substring(0, 90)}…' : detail,
            important: true,
            sessionId: it.sessionId,
            deviceId: target.id,
            clientDeviceId: target.clientDeviceId,
            approvalId: it.id,
            expiresAt: it.expiresAt,
          );
        }
      }
      notifyListeners();
    } catch (_) {
      // A failed GET is not an empty queue. Retry independently of the catalog
      // timer so a missed SSE request isn't lost during a brief outage.
      if (generation == _generation && epoch == _requestEpoch && _queuedRead == null && !_paused) {
        _retry = Timer(Duration(seconds: _retrySeconds), refresh);
        _retrySeconds = (_retrySeconds * 2).clamp(2, 30);
      }
    } finally {
      if (generation == _generation && epoch == _requestEpoch) {
        _fetching = false;
        final queued = _queuedRead;
        _queuedRead = null;
        if (queued != null) queued.complete(refresh());
      }
    }
  }

  Future<bool> decide(String id, {required bool approve}) async {
    final target = _device;
    if (target == null || _paused || _busyIds.contains(id) ||
        !_items.any((e) => e.id == id && (e.expiresAt?.isAfter(DateTime.now()) ?? true))) {
      return false;
    }
    final generation = _generation;
    _busyIds.add(id);
    notifyListeners();
    try {
      final ok = await DirectBridgeClient(target).decideApproval(id, approve: approve);
      if (generation != _generation) return false;
      if (!ok) {
        unawaited(refresh());
        return false;
      }
      _decisionRevision++;
      // Ignore any older list response still in flight.
      if (_fetching) unawaited(refresh());
      _items = _items.where((e) => e.id != id).toList();
      _expireLocally();
      _notifiedIds.remove(id);
      unawaited(NativeBridge.syncApprovalNotifications(target.id, _items.map((it) => it.id)));
      notifyListeners();
      return ok;
    } catch (_) {
      if (generation == _generation) unawaited(refresh());
      return false;
    } finally {
      if (generation == _generation) {
        _busyIds.remove(id);
        notifyListeners();
      }
    }
  }

  @visibleForTesting
  void setItemsForTest(List<PendingApproval> list) {
    _items = list;
    notifyListeners();
  }
}
