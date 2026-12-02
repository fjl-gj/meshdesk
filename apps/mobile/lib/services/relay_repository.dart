import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/relay_server.dart';
import '../models/remote_device.dart';

class RelayRepository extends ChangeNotifier {
  static const _storageKey = 'meshdesk_relays_v1';
  final List<RelayServer> _relays = [];

  List<RelayServer> get relays => List.unmodifiable(_relays);

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_storageKey);
    if (raw != null && raw.isNotEmpty) {
      final list = jsonDecode(raw) as List<dynamic>;
      _relays
        ..clear()
        ..addAll(list.whereType<Map<String, dynamic>>().map(RelayServer.fromJson));
    }
    notifyListeners();
  }

  Future<void> syncFromDevices(List<RemoteDevice> devices) async {
    var changed = false;
    for (final d in devices) {
      final uri = Uri.tryParse(d.endpoint);
      if (uri == null || !uri.path.startsWith('/r/')) continue;
      final portPart = uri.hasPort ? ':${uri.port}' : '';
      final base = '${uri.scheme}://${uri.host}$portPart';
      final exists = _relays.any((r) => r.normalizedUrl.toLowerCase() == base.toLowerCase());
      if (!exists) {
        _relays.add(RelayServer(
          id: 'relay_${DateTime.now().microsecondsSinceEpoch}',
          name: '云端中继 (${uri.host})',
          url: base,
        ));
        changed = true;
      }
    }
    if (changed) await _persist();
  }

  Future<void> upsert(RelayServer server) async {
    final idx = _relays.indexWhere((r) => r.id == server.id);
    if (idx >= 0) {
      _relays[idx] = server;
    } else {
      _relays.insert(0, server);
    }
    await _persist();
  }

  Future<void> remove(String id) async {
    _relays.removeWhere((r) => r.id == id);
    await _persist();
  }

  Future<void> _persist() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_storageKey, jsonEncode(_relays.map((e) => e.toJson()).toList()));
    notifyListeners();
  }

  static Future<RelayProbeResult> probe(RelayServer server) async {
    final base = server.normalizedUrl;
    if (base.isEmpty) return const RelayProbeResult(online: false, error: '地址为空');
    final sw = Stopwatch()..start();
    try {
      final hResp = await http
          .get(Uri.parse('$base/_relay/health'))
          .timeout(const Duration(seconds: 6));
      sw.stop();
      if (hResp.statusCode != 200) {
        return RelayProbeResult(online: false, error: 'HTTP ${hResp.statusCode}');
      }
      final h = jsonDecode(hResp.body) as Map<String, dynamic>;
      final ver = h['version'] as String? ?? '';
      final up = (h['uptimeSec'] as num?)?.toInt() ?? 0;
      final onlineCnt = (h['onlineNodes'] as num?)?.toInt() ?? 0;
      final nodes = <RelayNodeItem>[];
      if (server.secret.trim().isNotEmpty) {
        final nResp = await http
            .get(Uri.parse('$base/_relay/nodes'), headers: {'X-Relay-Secret': server.secret.trim()})
            .timeout(const Duration(seconds: 5));
        if (nResp.statusCode == 200) {
          final nd = jsonDecode(nResp.body) as Map<String, dynamic>;
          for (final raw in (nd['nodes'] as List<dynamic>? ?? const [])) {
            if (raw is Map<String, dynamic>) {
              nodes.add(RelayNodeItem(
                id: raw['id'] as String? ?? '',
                connectedAt: raw['connectedAt'] as String? ?? '',
              ));
            }
          }
        }
      }
      return RelayProbeResult(
        online: true,
        latencyMs: sw.elapsedMilliseconds,
        version: ver,
        uptimeSec: up,
        onlineCount: nodes.isNotEmpty ? nodes.length : onlineCnt,
        nodes: nodes,
      );
    } catch (e) {
      return RelayProbeResult(online: false, error: e.toString());
    }
  }

  static Future<String> remoteUpdate(RelayServer server) async {
    if (server.secret.trim().isEmpty) {
      throw Exception('请先编辑并填写该中继的通道口令（Secret）');
    }
    final resp = await http
        .post(
          Uri.parse('${server.normalizedUrl}/_relay/update'),
          headers: {
            'Content-Type': 'application/json',
            'X-Relay-Secret': server.secret.trim(),
          },
          body: jsonEncode({'ghProxy': server.ghProxy.trim()}),
        )
        .timeout(const Duration(seconds: 90));
    if (resp.statusCode != 200) {
      throw Exception('更新失败 (HTTP ${resp.statusCode})');
    }
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    return data['message'] as String? ?? '已指令云端中继更新并重启';
  }
}
