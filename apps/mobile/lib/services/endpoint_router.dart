import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/remote_device.dart';

/// Tracks discovered LAN and Cloud Relay endpoints per paired host and
/// selects the fastest reachable route automatically (LAN preferred when home,
/// seamless fallback to Relay when away).
class EndpointRouter {
  EndpointRouter._();
  static final EndpointRouter instance = EndpointRouter._();

  static const _prefsKey = 'meshdesk_endpoint_routes_v1';

  final Map<String, String> _activeBase = {};
  final Map<String, List<String>> _lanByDevice = {};
  final Map<String, List<String>> _relaysByDevice = {};
  bool _loaded = false;
  String _networkTransport = 'unknown';

  bool get isCellular => _networkTransport == 'cellular';

  /// Updates the active OS transport ('wifi' / 'cellular' / 'other' / 'none').
  /// On cellular, switches any LAN-pinned device straight to its Relay route
  /// immediately so requests never stall waiting for unreachable LAN timeouts.
  void setNetworkTransport(String kind) {
    _networkTransport = kind;
    if (kind == 'cellular') {
      final entries = List.of(_activeBase.entries);
      for (final e in entries) {
        if (isLanEndpoint(e.value)) {
          final relays = _relaysByDevice[e.key];
          if (relays != null && relays.isNotEmpty) {
            _activeBase[e.key] = relays.first;
          }
        }
      }
    }
  }

  static String normalize(String url) {
    final t = url.trim();
    return t.endsWith('/') ? t.substring(0, t.length - 1) : t;
  }

  static bool isLanEndpoint(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null) return false;
    final h = uri.host.toLowerCase();
    if (h == 'localhost' || h == '127.0.0.1') return true;
    final parts = h.split('.');
    if (parts.length != 4) return false;
    final a = int.tryParse(parts[0]);
    final b = int.tryParse(parts[1]);
    if (a == null || b == null) return false;
    if (a == 192 && b == 168) return true;
    if (a == 10) return true;
    if (a == 172 && b >= 16 && b <= 31) return true;
    return false;
  }

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsKey);
      if (raw == null || raw.isEmpty) return;
      final map = jsonDecode(raw) as Map<String, dynamic>;
      map.forEach((devId, val) {
        if (val is! Map<String, dynamic>) return;
        final lans = (val['lans'] as List<dynamic>?)
                ?.whereType<String>()
                .map(normalize)
                .where((e) => e.isNotEmpty)
                .toList() ??
            const <String>[];
        if (lans.isNotEmpty) _lanByDevice[devId] = lans;
        final relays = <String>[];
        final rawRelays = (val['relays'] as List<dynamic>?) ?? const [];
        for (final r in rawRelays.whereType<String>()) {
          final nr = normalize(r);
          if (nr.isNotEmpty && !relays.contains(nr)) relays.add(nr);
        }
        final legacyRelay = normalize((val['relay'] as String?) ?? '');
        if (legacyRelay.isNotEmpty && !relays.contains(legacyRelay)) {
          relays.insert(0, legacyRelay);
        }
        if (relays.isNotEmpty) _relaysByDevice[devId] = relays;
      });
    } catch (_) {}
  }

  String activeBaseFor(RemoteDevice device) {
    final cur = _activeBase[device.id] ?? normalize(device.endpoint);
    if (isCellular && isLanEndpoint(cur)) {
      final relays = _relaysByDevice[device.id];
      if (relays != null && relays.isNotEmpty) {
        return relays.first;
      }
    }
    return cur;
  }

  String activeRouteKindFor(RemoteDevice device) {
    return isLanEndpoint(activeBaseFor(device)) ? 'lan' : 'relay';
  }

  List<String> candidatesFor(RemoteDevice device) {
    final primary = normalize(device.endpoint);
    final lans = <String>[];
    final relays = <String>[];
    void add(String raw) {
      final u = normalize(raw);
      if (u.isEmpty) return;
      if (isLanEndpoint(u)) {
        if (!lans.contains(u)) lans.add(u);
      } else {
        if (!relays.contains(u)) relays.add(u);
      }
    }
    for (final l in _lanByDevice[device.id] ?? const <String>[]) {
      add(l);
    }
    add(primary);
    for (final r in _relaysByDevice[device.id] ?? const <String>[]) {
      add(r);
    }
    if (isCellular && relays.isNotEmpty) {
      return [...relays];
    }
    return [...lans, ...relays];
  }

  void markActive(String deviceId, String base) {
    final norm = normalize(base);
    if (norm.isNotEmpty) _activeBase[deviceId] = norm;
  }

  void markFailed(RemoteDevice device, String failedBase) {
    final norm = normalize(failedBase);
    final cands = candidatesFor(device);
    if (cands.length <= 1) return;
    final idx = cands.indexOf(norm);
    final nextIdx = idx < 0 ? 0 : (idx + 1) % cands.length;
    if (cands[nextIdx] != norm) {
      _activeBase[device.id] = cands[nextIdx];
    }
  }

  Future<void> recordDiscoveredRoutes(
    String deviceId, {
    List<String> lanEndpoints = const [],
    String relayEndpoint = '',
    List<String> relayEndpoints = const [],
  }) async {
    var changed = false;
    final cleanLans = lanEndpoints
        .map(normalize)
        .where((e) => e.isNotEmpty && isLanEndpoint(e))
        .toList();
    if (cleanLans.isNotEmpty &&
        cleanLans.join(',') != (_lanByDevice[deviceId] ?? const []).join(',')) {
      _lanByDevice[deviceId] = cleanLans;
      changed = true;
    }
    final cleanRelays = <String>[];
    void addRelay(String raw) {
      final nr = normalize(raw);
      if (nr.isNotEmpty && !isLanEndpoint(nr) && !cleanRelays.contains(nr)) {
        cleanRelays.add(nr);
      }
    }
    if (relayEndpoint.isNotEmpty) addRelay(relayEndpoint);
    for (final r in relayEndpoints) {
      addRelay(r);
    }
    if (cleanRelays.isNotEmpty &&
        cleanRelays.join(',') != (_relaysByDevice[deviceId] ?? const []).join(',')) {
      _relaysByDevice[deviceId] = cleanRelays;
      changed = true;
    }
    if (!changed) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final out = <String, dynamic>{};
      final allIds = {..._lanByDevice.keys, ..._relaysByDevice.keys};
      for (final id in allIds) {
        final rs = _relaysByDevice[id] ?? const <String>[];
        out[id] = {
          'lans': _lanByDevice[id] ?? const <String>[],
          'relay': rs.isNotEmpty ? rs.first : '',
          'relays': rs,
        };
      }
      await prefs.setString(_prefsKey, jsonEncode(out));
    } catch (_) {}
  }
}
