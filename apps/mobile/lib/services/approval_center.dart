import 'dart:async';
import 'package:material_ui/material_ui.dart';
import '../l10n/app_strings.dart';
import '../models/bridge_models.dart';
import '../models/remote_device.dart';
import 'app_preferences.dart';
import 'bridge_event_bus.dart';
import 'direct_bridge_client.dart';
import 'native_bridge.dart';

/// Tracks pending HITL high-risk approvals for the active Bridge host,
/// reacting immediately to Global SSE Event Bus notifications.
class ApprovalCenter extends ChangeNotifier {
  ApprovalCenter._() {
    BridgeEventBus.instance.events.listen(_onHubEvent);
  }

  static final ApprovalCenter instance = ApprovalCenter._();

  RemoteDevice? _device;
  List<PendingApproval> _items = const [];
  final Set<String> _notifiedIds = {};
  final Set<String> _busyIds = {};
  bool _fetching = false;

  List<PendingApproval> get items => _items;
  bool isBusy(String id) => _busyIds.contains(id);

  void attachDevice(RemoteDevice? device) {
    if (device == null ||
        device.mode != ConnectionMode.directBridge ||
        !device.hasE2ee) {
      _device = null;
      if (_items.isNotEmpty) {
        _items = const [];
        notifyListeners();
      }
      return;
    }
    final changed = _device?.id != device.id ||
        _device?.endpoint != device.endpoint ||
        _device?.sharedKey != device.sharedKey;
    _device = device;
    if (changed) {
      _items = const [];
      _notifiedIds.clear();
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
    if (target == null || _fetching) return;
    _fetching = true;
    try {
      final list = await DirectBridgeClient(target).listPendingApprovals();
      _items = list;
      for (final it in list) {
        if (_notifiedIds.add(it.id)) {
          AppPreferences.instance.hapticMedium();
          final detail = it.command.trim().isNotEmpty
              ? '${it.reason} · ${it.command.trim()}'
              : it.reason;
          NativeBridge.notifyTask(
            S.t('⚠️ 高风险操作待审批 · ${it.title}', '⚠️ Approval Needed · ${it.title}'),
            detail.length > 90 ? '${detail.substring(0, 90)}…' : detail,
            important: true,
            sessionId: it.sessionId,
          );
        }
      }
      notifyListeners();
    } catch (_) {
    } finally {
      _fetching = false;
    }
  }

  Future<bool> decide(String id, {required bool approve}) async {
    final target = _device;
    if (target == null || _busyIds.contains(id)) return false;
    _busyIds.add(id);
    notifyListeners();
    try {
      final ok = await DirectBridgeClient(target).decideApproval(id, approve: approve);
      _items = _items.where((e) => e.id != id).toList();
      notifyListeners();
      return ok;
    } catch (_) {
      return false;
    } finally {
      _busyIds.remove(id);
      notifyListeners();
    }
  }

  @visibleForTesting
  void setItemsForTest(List<PendingApproval> list) {
    _items = list;
    notifyListeners();
  }
}
