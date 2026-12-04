import 'dart:async';
import 'package:material_ui/material_ui.dart';
import '../models/bridge_models.dart';
import '../models/remote_device.dart';
import 'direct_bridge_client.dart';

/// Single persistent E2EE global event stream per active paired Bridge host.
/// Reconnects with bounded exponential backoff and notifies listeners on
/// connection state changes so pollers can relax into low-frequency fallback.
class BridgeEventBus {
  BridgeEventBus._();

  static final BridgeEventBus instance = BridgeEventBus._();

  final _ctrl = StreamController<BridgeHubEvent>.broadcast();
  final ValueNotifier<bool> connectedNotifier = ValueNotifier<bool>(false);
  final ValueNotifier<bool> disconnectedBannerNotifier = ValueNotifier<bool>(false);

  Stream<BridgeHubEvent> get events => _ctrl.stream;
  bool get connected => connectedNotifier.value;

  RemoteDevice? _device;
  StreamSubscription<BridgeHubEvent>? _sub;
  Timer? _reconnectTimer;
  int _generation = 0;
  int _backoffSec = 2;

  void connect(RemoteDevice? device) {
    if (device == null ||
        device.mode != ConnectionMode.directBridge ||
        !device.hasE2ee) {
      disconnect();
      return;
    }
    final same = _device?.id == device.id &&
        _device?.endpoint == device.endpoint &&
        _device?.sharedKey == device.sharedKey;
    _device = device;
    if (same && (_sub != null || _reconnectTimer != null)) return;
    _backoffSec = 2;
    _startStream();
  }

  void reconnectNow() {
    if (_device == null) return;
    _backoffSec = 2;
    _startStream();
  }

  void disconnect() {
    _generation++;
    _device = null;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _sub?.cancel();
    _sub = null;
    _setConnected(false);
  }

  void _setConnected(bool val, {bool fromFailure = false}) {
    if (connectedNotifier.value != val) {
      connectedNotifier.value = val;
    }
    final showBanner = !val && fromFailure && _device != null;
    if (disconnectedBannerNotifier.value != showBanner) {
      disconnectedBannerNotifier.value = showBanner;
    }
  }

  void _startStream() {
    final target = _device;
    if (target == null) return;
    final gen = ++_generation;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _sub?.cancel();

    final client = DirectBridgeClient(target);
    _sub = client.streamEvents().listen(
      (evt) {
        if (gen != _generation) return;
        if (evt.type == 'connected') {
          _backoffSec = 2;
          _setConnected(true);
        } else if (evt.type == 'heartbeat') {
          _setConnected(true);
        } else if (evt.type.isNotEmpty) {
          _setConnected(true);
          _ctrl.add(evt);
        }
      },
      onError: (_) => _scheduleReconnect(gen),
      onDone: () => _scheduleReconnect(gen),
      cancelOnError: true,
    );
  }

  void _scheduleReconnect(int gen) {
    if (gen != _generation || _device == null) return;
    _sub = null;
    _setConnected(false, fromFailure: true);
    final delay = Duration(seconds: _backoffSec);
    _backoffSec = (_backoffSec * 2).clamp(2, 15);
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(delay, () {
      if (gen == _generation && _device != null) {
        _startStream();
      }
    });
  }

  @visibleForTesting
  void emitForTest(BridgeHubEvent evt) => _ctrl.add(evt);
}
