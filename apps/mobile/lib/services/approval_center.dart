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
  bool _pending = false;
  bool _needsReconciliation = true;
  int _generation = 0;

  List<PendingApproval> get items => _items;
  bool isBusy(String id) => _busyIds.contains(id);

  void attachDevice(RemoteDevice? device) {
    final previous = _device;
    if (device == null || device.mode != ConnectionMode.directBridge || !device.hasE2ee) {
      if (previous != null) {
        unawaited(NativeBridge.syncApprovalNotifications(previous.id, const []));
      }
      _generation++;
      _device = null;
      _busyIds.clear();
      _notifiedIds.clear();
      _pending = _fetching = false;
      if (_items.isNotEmpty) {
        _items = const [];
        notifyListeners();
      }
      return;
    }
    final changed =
        _device?.id != device.id ||
        _device?.endpoint != device.endpoint ||
        _device?.sharedKey != device.sharedKey;
    _device = device;
    if (changed) {
      _needsReconciliation = true;
      if (previous != null && previous.id != device.id) {
        unawaited(NativeBridge.syncApprovalNotifications(previous.id, const []));
      }
      _generation++;
      _busyIds.clear();
      _pending = _fetching = false;
      _items = const [];
      _notifiedIds.clear();
      notifyListeners();
      unawaited(refresh());
    }
  }

  void _onHubEvent(BridgeHubEvent evt) {
    if (_device == null) return;
    if (evt.type == 'approval_requested' || evt.type == 'approval_resolved') {
      unawaited(refresh());
    }
  }

  Future<void> refresh() async {
    final target = _device;
    if (target == null) return;
    if (_fetching) {
      _pending = true;
      return;
    }
    final generation = _generation;
    final revision = _decisionRevision;
    _fetching = true;
    try {
      final list = await DirectBridgeClient(target).listPendingApprovals();
      if (_generation != generation || revision != _decisionRevision) return;
      _items = list.where((it) => it.expiresAt?.isBefore(DateTime.now()) != true).toList();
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
            approvalId: it.id,
            expiresAt: it.expiresAt,
          );
        }
      }
      notifyListeners();
    } catch (_) {
    } finally {
      if (generation == _generation) {
        _fetching = false;
        if (_pending) {
          _pending = false;
          unawaited(refresh());
        }
      }
    }
  }

  Future<bool> decide(String id, {required bool approve}) async {
    final target = _device;
    if (target == null || _busyIds.contains(id) ||
        !_items.any((e) => e.id == id && e.expiresAt?.isBefore(DateTime.now()) != true)) {
      return false;
    }
    final generation = _generation;
    _busyIds.add(id);
    notifyListeners();
    try {
      final ok = await DirectBridgeClient(target).decideApproval(id, approve: approve);
      if (!ok || generation != _generation) return false;
      _decisionRevision++;
      // Ignore any older list response still in flight.
      if (_fetching) _pending = true;
      _items = _items.where((e) => e.id != id).toList();
      _notifiedIds.remove(id);
      unawaited(NativeBridge.syncApprovalNotifications(target.id, _items.map((it) => it.id)));
      notifyListeners();
      return ok;
    } catch (_) {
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
