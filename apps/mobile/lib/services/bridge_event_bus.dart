import 'dart:async';
import 'dart:io' show IOException;
import 'package:http/http.dart' as http;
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
  static final _hosts = <String, BridgeEventBus>{};
  static BridgeEventBus forDevice(String id) => _hosts.putIfAbsent(id, BridgeEventBus._);

  static void release(String id) {
    final bus = _hosts.remove(id);
    bus?.disconnect();
    bus?._ctrl.close();
  }

  final _ctrl = StreamController<BridgeHubEvent>.broadcast();
  final ValueNotifier<bool> connectedNotifier = ValueNotifier<bool>(false);
  final ValueNotifier<bool> disconnectedBannerNotifier = ValueNotifier<bool>(false);

  Stream<BridgeHubEvent> get events => _ctrl.stream;
  bool get connected => connectedNotifier.value;

  RemoteDevice? _device;
  http.Client? _connection;
  bool _paused = false;
  StreamSubscription<BridgeHubEvent>? _sub;
  Timer? _reconnectTimer;
  Timer? _bannerDelayTimer;
  int _generation = 0;
  int _backoffSec = 1;
  int _cursor = 0;

  void connect(RemoteDevice? device) {
    if (_ctrl.isClosed) return;
    if (device == null ||
        device.mode != ConnectionMode.directBridge ||
        !device.hasE2ee) {
      disconnect();
      return;
    }
    final same = _device?.id == device.id &&
        _device?.endpoint == device.endpoint &&
        _device?.clientDeviceId == device.clientDeviceId &&
        _device?.sharedKey == device.sharedKey;
    if (!same) {
      _cursor = 0;
      _setConnected(false);
    }
    _device = device;
    _paused = false;
    if (same && (_sub != null || _reconnectTimer != null)) return;
    _backoffSec = 1;
    _startStream();
  }

  void reconnectNow() {
    if (_paused || _device == null) return;
    _backoffSec = 1;
    _setConnected(false);
    _startStream();
  }

  void disconnect({bool preserveCursor = false}) {
    _generation++;
    _paused = true;
    if (!preserveCursor) {
      _device = null;
      _cursor = 0;
    }
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _bannerDelayTimer?.cancel();
    _bannerDelayTimer = null;
    _closeStream();
    _setConnected(false);
  }

  void _closeStream() {
    final old = _sub;
    _sub = null;
    // Cancelling an async generator waits for its in-flight read. Closing
    // that socket unblocks it, but can also fail the cancellation future.
    if (old != null) unawaited(_cancelRead(old));
    _connection?.close();
    _connection = null;
  }

  Future<void> _cancelRead(StreamSubscription<BridgeHubEvent> old) async {
    try {
      await old.cancel();
    } on http.ClientException {
      // An intentionally closed HTTP stream cannot report a new outage.
    } on IOException {
      // The old socket may have already been lost on a network change.
    } on TimeoutException {
      // The old heartbeat deadline may coincide with cancellation.
    }
  }

  void _setConnected(bool val, {bool fromFailure = false}) {
    if (connectedNotifier.value != val) {
      connectedNotifier.value = val;
    }
    if (val || !fromFailure || _device == null) {
      _bannerDelayTimer?.cancel();
      _bannerDelayTimer = null;
      if (disconnectedBannerNotifier.value) {
        disconnectedBannerNotifier.value = false;
      }
      return;
    }
    // The grace period belongs to the outage, not a single socket. The 1s
    // and 2s retries must not invalidate it. Success and disconnect cancel it.
    if (_bannerDelayTimer == null && !disconnectedBannerNotifier.value) {
      _bannerDelayTimer = Timer(const Duration(seconds: 4), () {
        _bannerDelayTimer = null;
        if (!_paused && !connectedNotifier.value && _device != null) {
          disconnectedBannerNotifier.value = true;
        }
      });
    }
  }

  void _startStream() {
    final target = _device;
    if (target == null) return;
    final gen = ++_generation;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _closeStream();

    final client = DirectBridgeClient(target);
    // Cancelling an async generator alone can leave a silent socket
    // waiting for its heartbeat timeout after a network change.
    _connection = http.Client();
    _sub = client.streamEvents(since: _cursor, connection: _connection).listen(
      (evt) {
        if (gen != _generation) return;
        if (evt.type == 'connected') {
          // A restarted Bridge has a new, lower event sequence.
          if (_cursor == 0 || evt.seq < _cursor) _cursor = evt.seq;
          _backoffSec = 1;
          _setConnected(true);
        } else if (evt.type == 'heartbeat') {
          _setConnected(true);
        } else if (evt.type.isNotEmpty) {
          if (evt.seq > 0 && evt.seq <= _cursor) return;
          if (evt.seq > 0) _cursor = evt.seq;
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
