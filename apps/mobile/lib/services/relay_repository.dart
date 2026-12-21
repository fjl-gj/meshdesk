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
    final raw = prefs.get(_storageKey);
    if (raw is String && raw.isNotEmpty) {
      var damaged = false;
      _relays.clear();
      try {
        for (final row in jsonDecode(raw) as List) {
          try {
            final relay = RelayServer.fromJson(row as Map<String, dynamic>);
            if (relay.id.isEmpty || relay.normalizedUrl.isEmpty) throw const FormatException();
            _relays.add(relay);
          } catch (_) {
            damaged = true;
          }
        }
      } catch (_) {
        damaged = true;
      }
      if (damaged && !prefs.containsKey('${_storageKey}_recovery')) {
        await prefs.setString('${_storageKey}_recovery', raw);
      }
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

  Future<int> mergeFromBridge(List<Map<String, dynamic>> rawItems) async {
    var addedOrUpdated = 0;
    for (final raw in rawItems) {
      final url = (raw['url'] as String? ?? '').trim();
      if (url.isEmpty) continue;
      final norm = url.endsWith('/') ? url.substring(0, url.length - 1) : url;
      final name = (raw['name'] as String? ?? '').trim();
      final secret = (raw['secret'] as String? ?? '').trim();
      final proxy = (raw['ghProxy'] as String? ?? '').trim();
      final idx = _relays.indexWhere((r) => r.normalizedUrl.toLowerCase() == norm.toLowerCase());
      if (idx >= 0) {
        final cur = _relays[idx];
        _relays[idx] = cur.copyWith(
          name: name.isNotEmpty ? name : cur.name,
          secret: secret.isNotEmpty ? secret : cur.secret,
          ghProxy: proxy.isNotEmpty ? proxy : cur.ghProxy,
        );
      } else {
        _relays.add(RelayServer(
          id: 'relay_${DateTime.now().microsecondsSinceEpoch}_$addedOrUpdated',
          name: name.isNotEmpty ? name : norm,
          url: norm,
          secret: secret,
          ghProxy: proxy.isNotEmpty ? proxy : 'https://dl.meshdeskai.com/',
        ));
      }
      addedOrUpdated++;
    }
    if (addedOrUpdated > 0) await _persist();
    return addedOrUpdated;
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
    if (base.isEmpty) {
      return const RelayProbeResult(online: false, code: 'empty_url', diagnosis: '中继地址不能为空');
    }
    final uri = Uri.tryParse(base);
    if (uri == null || uri.host.isEmpty || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return const RelayProbeResult(online: false, code: 'invalid_url', diagnosis: '地址格式错误，需以 http:// 或 https:// 开头');
    }
    final sw = Stopwatch()..start();
    try {
      final hResp = await http
          .get(Uri.parse('$base/_relay/health'))
          .timeout(const Duration(seconds: 6));
      sw.stop();
      if (hResp.statusCode != 200) {
        return RelayProbeResult(
          online: false,
          code: 'not_relay',
          latencyMs: sw.elapsedMilliseconds,
          diagnosis: '目标端口响应异常 (HTTP ${hResp.statusCode})',
        );
      }
      final h = jsonDecode(utf8.decode(hResp.bodyBytes, allowMalformed: true))
          as Map<String, dynamic>;
      if (h['zeroKnowledge'] != true) {
        return RelayProbeResult(
          online: false,
          code: 'not_relay',
          latencyMs: sw.elapsedMilliseconds,
          diagnosis: '目标端口不是 MeshDesk Relay 服务',
        );
      }
      final ver = h['version'] as String? ?? '';
      final updEnabled = h['remoteUpdateEnabled'] is bool ? h['remoteUpdateEnabled'] as bool : true;
      final up = (h['uptimeSec'] as num?)?.toInt() ?? 0;
      final onlineCnt = (h['onlineNodes'] as num?)?.toInt() ?? 0;
      final nodes = <RelayNodeItem>[];
      var code = 'ok';
      var diag = '连接正常，口令校验通过';
      var ok = true;

      final sec = server.secret.trim();
      if (sec.isEmpty) {
        code = 'no_secret';
        diag = '服务在线（未填口令，填写 Secret 可查节点并远程升级）';
      } else {
        if (sec.startsWith('mdk1.')) {
          final vResp = await http
              .get(Uri.parse('$base/_relay/token/verify'), headers: {'X-Relay-Secret': sec})
              .timeout(const Duration(seconds: 5));
          final vj = jsonDecode(utf8.decode(vResp.bodyBytes, allowMalformed: true))
              as Map<String, dynamic>;
          if (vResp.statusCode != 200 || vj['valid'] != true) {
            return RelayProbeResult(
              online: false,
              code: (vj['code'] as String?) ?? 'bad_secret',
              latencyMs: sw.elapsedMilliseconds,
              version: ver,
              diagnosis: (vj['error'] as String?) ?? '官方中继凭证校验失败',
            );
          }
          final plan = ((vj['plan'] as String?) ?? 'pro').toUpperCase();
          final maxN = (vj['maxNodes'] as num?)?.toInt() ?? 0;
          final expSec = (vj['exp'] as num?)?.toInt() ?? 0;
          final expStr = expSec > 0
              ? ' · 到期 ${DateTime.fromMillisecondsSinceEpoch(expSec * 1000).toLocal().toString().substring(0, 10)}'
              : '';
          diag = '官方云中继已验证 · $plan（上限 $maxN 台$expStr）';
        }
        final nResp = await http
            .get(Uri.parse('$base/_relay/nodes'), headers: {'X-Relay-Secret': sec})
            .timeout(const Duration(seconds: 5));
        if (nResp.statusCode == 403) {
          ok = false;
          code = 'bad_secret';
          diag = '口令（Secret）错误，服务器拒绝鉴权 (HTTP 403)';
        } else if (nResp.statusCode == 404) {
          code = 'legacy_relay';
          diag = '中继在线但版本偏旧（建议升级至 v0.7.0+）';
        } else if (nResp.statusCode == 200) {
          final nd = jsonDecode(utf8.decode(nResp.bodyBytes, allowMalformed: true))
              as Map<String, dynamic>;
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
        online: ok,
        code: code,
        diagnosis: diag,
        latencyMs: sw.elapsedMilliseconds,
        version: ver,
        remoteUpdateEnabled: updEnabled,
        uptimeSec: up,
        onlineCount: nodes.isNotEmpty ? nodes.length : onlineCnt,
        nodes: nodes,
      );
    } catch (e) {
      return RelayProbeResult(
        online: false,
        code: 'unreachable',
        diagnosis: '无法连接中继（请检查 IP、端口与云服务器防火墙）',
        error: e.toString(),
      );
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
      String msg = '更新失败 (HTTP ${resp.statusCode})';
      try {
        final errBody = jsonDecode(utf8.decode(resp.bodyBytes, allowMalformed: true));
        if (errBody is Map<String, dynamic> && (errBody['error'] as String? ?? '').isNotEmpty) {
          msg = errBody['error'] as String;
        }
      } catch (_) {}
      throw Exception(msg);
    }
    final data = jsonDecode(utf8.decode(resp.bodyBytes, allowMalformed: true))
        as Map<String, dynamic>;
    return data['message'] as String? ?? '已指令云端中继更新并重启';
  }
}
