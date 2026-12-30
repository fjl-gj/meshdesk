import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import '../l10n/app_strings.dart';
import '../models/bridge_models.dart';
import '../models/remote_device.dart';
import '../models/remote_qr_models.dart';
import 'device_info_service.dart';
import 'e2ee_http.dart';
import 'e2ee_service.dart';
import 'endpoint_router.dart';
import 'prompt_delivery.dart';
import 'workspace_identity.dart';

typedef SessionSnapshot = ({
  List<AgentSession> sessions,
  List<BridgeProject>? projects,
  List<BridgeHubEvent> completed,
  int? cursor,
  String? verifiedEndpoint,
  int latencyMs,
});

typedef _SignedRead = ({http.Response resp, SignedContext ctx, String endpoint});

class PairOutcome {
  const PairOutcome({required this.clientDeviceId, required this.sharedKey});
  final String clientDeviceId;
  final String sharedKey;
}

// Only the relay's explicit node-offline response is evidence about a PC.
// A timeout (including TLS), a gateway failure and a revoked key are distinct.
enum BridgeFailure {
  network, connectivity, transport, relay, auth, offline, catalog;

  String get label => switch (this) {
    network => S.t('手机网络不可用', 'Phone offline'),
    connectivity => S.t('网络异常，正在重连', 'Network unavailable · Retrying'),
    transport => S.t('连接中断，正在重连', 'Reconnecting'),
    relay => S.t('中继暂不可用', 'Relay unavailable'),
    auth => S.t('验证失败，请核对设备时间和配对状态', 'Check device clocks and pairing status'),
    offline => S.t('离线', 'Offline'),
    catalog => S.t('会话同步重试中', 'Retrying session sync'),
  };

  static BridgeFailure response(http.Response response, {required bool relay}) {
    if (response.statusCode == 401 || response.statusCode == 403) return auth;
    if (!relay) return transport;
    if (response.statusCode == 502) {
      try {
        final body = jsonDecode(utf8.decode(response.bodyBytes));
        if (body is Map && RegExp(r"^bridge node '[^']+' is offline$").hasMatch('${body['error']}')) {
          return offline;
        }
      } on FormatException {
        // The upstream proxy may have returned HTML instead of relay JSON.
      }
    }
    return BridgeFailure.relay;
  }
}

// Only diagnose transport failures on the official relay. No pairing data,
// cookies or custom host addresses are sent to these public HTTPS endpoints.
class RelayReachability {
  Future<BridgeFailure>? _probe;
  final _age = Stopwatch();

  void reset() {
    _probe = null;
    _age.reset();
  }

  Future<BridgeFailure> diagnose() {
    if (_probe == null || _age.elapsed >= const Duration(seconds: 20)) {
      _age..reset()..start();
      _probe = Future.wait([
        _reachable('https://account.meshdeskai.com/'),
        _reachable('https://dl.meshdeskai.com/health'),
      ]).then((ok) => ok.contains(true) ? BridgeFailure.relay : BridgeFailure.connectivity);
    }
    return _probe!;
  }

  Future<bool> _reachable(String url) async {
    final client = http.Client();
    try {
      // Any HTTP status, including a redirect, proves TLS succeeded.
      final request = http.Request('HEAD', Uri.parse(url))..followRedirects = false;
      final response = await client.send(request).timeout(const Duration(seconds: 3));
      unawaited(response.stream.listen(null).cancel());
      return true;
    } catch (_) {
      return false;
    } finally {
      client.close();
    }
  }
}

class BridgeHealthResult {
  const BridgeHealthResult({
    required this.reachable,
    required this.message,
    this.failure,
    this.e2eeVerified = false,
    this.latencyMs,
    this.remoteDeviceName,
    this.hostId,
    this.defaultWorkdir,
    this.version,
    this.providers = const [],
    this.routeKind = '',
    this.activeEndpoint = '',
  });

  final bool reachable;
  final BridgeFailure? failure;
  final String message;
  final bool e2eeVerified;
  final int? latencyMs;
  final String? remoteDeviceName;
  final String? hostId;
  final String? defaultWorkdir;
  final String? version;
  final List<AgentProviderInfo> providers;
  final String routeKind;
  final String activeEndpoint;
}

/// Never retry an indeterminate or partially applied Git write as a rejection.
class GitReviewRequired implements Exception {
  const GitReviewRequired(this.message);
  GitReviewRequired.unconfirmed() : message = S.t(
    '无法确认操作结果，请先在电脑上核对 Git 状态和提交记录。',
    'Result unknown. Check Git status and commit history on the computer first.',
  );
  final String message;

  @override
  String toString() => message;
}

class GitPartialWrite extends GitReviewRequired {
  const GitPartialWrite(super.message);
}

/// A conflict can also mean that the session target has changed.
class GitWriteRejected implements Exception {
  const GitWriteRejected(this.message);
  final String message;

  @override
  String toString() => message;
}

class SessionAccessDenied implements Exception {
  const SessionAccessDenied([this.reason]);
  final String? reason;
  @override
  String toString() => reason ?? AgentSession.accessHint;
}

class SessionRequestException implements Exception {
  const SessionRequestException(this.statusCode, this.failure);
  final int? statusCode;
  final BridgeFailure failure;

  /// Preserve known access errors. A transport exception may contain a host,
  /// local path or request URL that does not belong in a preview.
  static String readMessage(Object error, String fallback) {
    if (error is SessionRequestException) {
      if (error.statusCode == 403) {
        return S.t('无法访问此内容，请核对项目权限。', 'Cannot access this content. Check project permissions.');
      }
      if (error.failure == BridgeFailure.offline) {
        return S.t('电脑暂时离线，恢复连接后请重试。', 'Computer offline. Retry after it reconnects.');
      }
      if (error.failure == BridgeFailure.relay && const {502, 503, 504}.contains(error.statusCode)) {
        return S.t('中继暂不可用，请稍后重试。', 'Relay unavailable. Try again shortly.');
      }
      return error.toString();
    }
    if (error is SessionAccessDenied) return error.toString();
    if (error is IOException || error is TimeoutException || error is http.ClientException) {
      return const SessionRequestException(null, BridgeFailure.transport).toString();
    }
    return fallback;
  }

  @override
  String toString() => switch (statusCode) {
    401 => S.t('身份验证失败，请核对两端时间和配对状态。', 'Check both device clocks and pairing status.'),
    404 || 409 || 410 => S.t('此会话已不可用，请返回列表重新选择。', 'Session unavailable. Choose it again in the list.'),
    429 => S.t('请求过于频繁，请稍后重试。', 'Too many requests. Try again shortly.'),
    _ => failure == BridgeFailure.transport
        ? S.t('电脑暂时没有响应，请检查连接后重试。', 'Computer not responding. Check the connection and retry.')
        : failure.label,
  };
}

class DirectBridgeClient {
  DirectBridgeClient(this.device, {this.cancelWatch});
  final RemoteDevice device;
  final Future<void>? cancelWatch;

  static final _pools = <String, http.Client>{};
  // Keep original display names only in this process, scoped to a verified
  // pairing, session and project. Old uploads fall back to their basename.
  static final _uploadNames = <String, String>{};

  String _uploadKey(String id, String workdir, String path) =>
      workspaceKey([pairingKey(device), id, workdir, path]);

  String? uploadedName(String id, String workdir, String path) =>
      _uploadNames[_uploadKey(id, workdir, path)];
  http.Client get _http => _pools.putIfAbsent(device.id, http.Client.new);
  static final Set<String> _reportedEndpoints = {};

  /// A retry on one PC must not interrupt requests to another PC.
  static void resetConnectionPool([String? deviceId]) {
    if (deviceId != null) {
      _pools.remove(deviceId)?.close();
      return;
    }
    for (final client in _pools.values) {
      client.close();
    }
    _pools.clear();
  }

  String get _base => EndpointRouter.instance.activeBaseFor(device);

  // Abort only the timed-out read. Closing a shared pool to retry a GET can
  // also drop an unrelated upload, queue operation or a new route's probes.
  Future<http.Response> _timedGet(http.Client pool, Uri uri, SignedContext ctx, Duration timeout) {
    final abort = Completer<void>();
    final cancel = cancelWatch;
    final request = http.AbortableRequest(
      'GET',
      uri,
      abortTrigger: cancel == null ? abort.future : Future.any([abort.future, cancel]),
    )..headers.addAll(ctx.headers);
    return pool.send(request).then(http.Response.fromStream).timeout(timeout, onTimeout: () {
      abort.complete();
      throw TimeoutException('Bridge read timed out', timeout);
    });
  }

  static Future<PairOutcome> pairDevice({
    required String endpoint,
    required String bridgePub,
    required String pairCode,
    String deviceName = 'Android Phone',
  }) async {
    final base = endpoint.endsWith('/')
        ? endpoint.substring(0, endpoint.length - 1)
        : endpoint;
    final meta = await DeviceInfoService.getMeta();
    final realName = (deviceName == 'Android Phone' || deviceName.trim().isEmpty)
        ? meta.displayName
        : deviceName;
    final devId = 'mob_${E2eeService.randomHex(8)}';
    final mat = await E2eeService.preparePairing(
      bridgePubB64: bridgePub,
      pairCode: pairCode,
      deviceId: devId,
    );
    final resp = await http
        .post(
          Uri.parse('$base/api/v1/pair'),
          headers: const {'Content-Type': 'application/json'},
          body: jsonEncode({
            'deviceId': devId,
            'deviceName': realName,
            'clientPub': mat.clientPubB64,
            'pairCode': pairCode,
            'proof': mat.proofB64,
            'meta': meta.toJson(),
          }),
        )
        .timeout(const Duration(seconds: 8));
    if (resp.statusCode != 200) {
      String msg = S.t('配对失败 (HTTP ${resp.statusCode})', 'Pairing failed (HTTP ${resp.statusCode})');
      try {
        final j = jsonDecode(utf8.decode(resp.bodyBytes, allowMalformed: true))
            as Map<String, dynamic>;
        if (j['error'] is String) msg = j['error'] as String;
      } catch (_) {}
      throw Exception(msg);
    }
    return PairOutcome(clientDeviceId: devId, sharedKey: mat.sharedKeyB64);
  }

  Future<SignedContext> _sign(String method, String path, {bool body = false, bool sse = false}) {
    if (!device.hasE2ee) {
      throw Exception(S.t(
        '该主机未完成 E2EE 安全配对，请重新扫描电脑端 meshdesk-pair:// 配对码',
        'Host not E2EE paired yet. Scan the desktop meshdesk-pair:// QR code.',
      ));
    }
    return E2eeHttp.sign(
      deviceId: device.clientDeviceId!,
      sharedKey: device.sharedKey!,
      method: method,
      path: path,
      jsonBody: body,
      sse: sse,
    );
  }

  Future<BridgeHealthResult> checkHealth({bool retry = true, bool Function()? current}) async {
    final result = await _checkOnce(current);
    if (retry && (result.failure == BridgeFailure.relay || result.failure == BridgeFailure.transport)) {
      await Future<void>.delayed(const Duration(milliseconds: 350));
      return _checkOnce(current);
    }
    return result;
  }

  Future<BridgeHealthResult> _checkOnce(bool Function()? current) async {
    if (!device.hasE2ee) {
      return BridgeHealthResult(
        reachable: false,
        message: S.t(
          '未完成 E2EE 配对，请在电脑启动 MeshDesk 后重新扫码配对',
          'Not E2EE paired. Launch MeshDesk on desktop and scan the pairing QR.',
        ),
      );
    }
    await EndpointRouter.instance.ensureLoaded();
    final cands = EndpointRouter.instance.candidatesFor(device);
    if (cands.length <= 1) {
      final res = await _probeEndpoint(cands.first, const Duration(seconds: 6), current);
      if (res.reachable && (current?.call() ?? true)) {
        EndpointRouter.instance.markActive(device.id, res.activeEndpoint);
      }
      return res;
    }
    final lanCands = cands.where(EndpointRouter.isLanEndpoint).take(2).toList();
    final relayCands = cands.where((e) => !EndpointRouter.isLanEndpoint(e)).take(3).toList();
    // Race LAN (fast 900ms) and Relay (6s) concurrently; prefer reachable LAN.
    final lanFutures = [for (final u in lanCands) _probeEndpoint(u, const Duration(milliseconds: 900), current)];
    final relayFutures = [for (final u in relayCands) _probeEndpoint(u, const Duration(seconds: 6), current)];
    final lanResults = await Future.wait(lanFutures);
    for (final r in lanResults) {
      if (r.reachable) {
        if (current?.call() ?? true) EndpointRouter.instance.markActive(device.id, r.activeEndpoint);
        return r;
      }
    }
    if (relayFutures.isEmpty) return lanResults.first;
    // A stale secondary relay must not delay a working primary.
    final result = Completer<BridgeHealthResult>();
    final failures = <BridgeHealthResult>[];
    for (final probe in relayFutures) {
      unawaited(probe.then((r) {
        if (result.isCompleted) return;
        if (r.reachable) {
          result.complete(r);
        } else {
          failures.add(r);
          if (failures.length == relayFutures.length) {
            result.complete(failures.firstWhere(
              (f) => f.failure != BridgeFailure.offline, orElse: () => failures.first,
            ));
          }
        }
      }));
    }
    final best = await result.future;
    if (best.reachable && (current?.call() ?? true)) EndpointRouter.instance.markActive(device.id, best.activeEndpoint);
    return best;
  }

  Future<BridgeHealthResult> _probeEndpoint(
    String base,
    Duration timeout,
    bool Function()? current,
  ) async {
    final sw = Stopwatch()..start();
    final routeKind = EndpointRouter.isLanEndpoint(base) ? 'lan' : 'relay';
    // Closing the shared pool here can cancel a concurrent catalog or approval.
    try {
      final ctx = await _sign('GET', '/health');
      final resp = await _timedGet(_http, Uri.parse('$base/health'), ctx, timeout);
      sw.stop();
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final data = await E2eeHttp.decodeResponse(
          resp: resp,
          sharedKey: device.sharedKey!,
          aad: ctx.aad,
        );
        final rawProvs = (data['providers'] as List<dynamic>?) ?? const [];
        final lans = (data['lanEndpoints'] as List<dynamic>?)
                ?.whereType<String>()
                .toList() ??
            const <String>[];
        final relayEp = (data['relayEndpoint'] as String?) ?? '';
        final relayEps = (data['relayEndpoints'] as List<dynamic>?)
                ?.whereType<String>()
                .toList() ??
            const <String>[];
        if (current?.call() ?? true) {
          unawaited(EndpointRouter.instance.recordDiscoveredRoutes(
            device.id,
            lanEndpoints: lans,
            relayEndpoint: relayEp,
            relayEndpoints: relayEps,
          ));
        }
        if ((current?.call() ?? true) && _reportedEndpoints.add('${device.id}|$base')) {
          unawaited(reportDeviceMeta());
        }
        return BridgeHealthResult(
          reachable: true,
          e2eeVerified: (data['e2ee'] as bool?) ?? true,
          message: S.t('E2EE 加密通道已验证', 'E2EE tunnel verified'),
          latencyMs: sw.elapsedMilliseconds,
          remoteDeviceName: data['deviceName'] as String?,
          // Only an authenticated envelope can identify a legacy pairing.
          hostId: device.instanceId == null && data['hostId'] is String && _encryptedResponse(resp)
              ? data['hostId'] as String : null,
          defaultWorkdir: data['defaultWorkdir'] as String?,
          version: data['version'] as String?,
          providers: rawProvs
              .whereType<Map<String, dynamic>>()
              .map(AgentProviderInfo.fromJson)
              .toList(),
          routeKind: routeKind,
          activeEndpoint: base,
        );
      }
      final failure = BridgeFailure.response(resp, relay: routeKind == 'relay');
      return BridgeHealthResult(
        reachable: false,
        failure: failure,
        message: '${failure.label} (HTTP ${resp.statusCode})',
        latencyMs: sw.elapsedMilliseconds,
        routeKind: routeKind,
        activeEndpoint: base,
      );
    } catch (_) {
      sw.stop();
      return BridgeHealthResult(
        reachable: false,
        failure: BridgeFailure.transport,
        message: BridgeFailure.transport.label,
        routeKind: routeKind,
        activeEndpoint: base,
      );
    }
  }

  Future<_SignedRead> _signedGetWithCtxRetry(
    String path, {
    Map<String, String>? queryParameters,
    Duration timeout = const Duration(seconds: 10),
    int retries = 1,
    bool connectionRetryOnly = false,
  }) async {
    for (var attempt = 0; ; attempt++) {
      final curBase = _base;
      final pool = _http;
      try {
        final ctx = await _sign('GET', path);
        final uri = Uri.parse('$curBase$path').replace(
          queryParameters: (queryParameters == null || queryParameters.isEmpty)
              ? null
              : queryParameters,
        );
        final resp = await _timedGet(pool, uri, ctx, timeout);
        if (connectionRetryOnly || attempt >= retries || !const {502, 503, 504}.contains(resp.statusCode)) {
          return (resp: resp, ctx: ctx, endpoint: curBase);
        }
      } catch (error) {
        if (connectionRetryOnly && error is! HandshakeException && error is! SocketException) rethrow;
        if (attempt >= retries) rethrow;
      }
      // A network callback or health check may already have replaced the
      // failed connection. Its successor must not be penalized for this read.
      if (identical(_pools[device.id], pool) && _base == curBase) {
        EndpointRouter.instance.markFailed(device, curBase);
      }
      await Future<void>.delayed(const Duration(milliseconds: 350));
    }
  }

  static bool _encryptedResponse(http.Response response) {
    final envelope = jsonDecode(utf8.decode(response.bodyBytes));
    return envelope is Map && envelope.containsKey('v') && envelope.containsKey('n') && envelope.containsKey('c');
  }

  Future<List<AgentSession>> listSessions() async =>
      (await listSessionSnapshot()).sessions;

  /// The watcher's first read uses -1 to establish a quiet baseline. Older
  /// Bridges ignore the query and still provide the latest outcome per row.
  Future<SessionSnapshot> listSessionSnapshot({int? afterTurn, bool watcher = false}) async {
    final elapsed = Stopwatch()..start();
    final res = await _signedGetWithCtxRetry('/api/v1/sessions',
      queryParameters: afterTurn == null ? null : {'afterTurn': '$afterTurn'},
      retries: watcher ? 0 : 1,
      timeout: Duration(seconds: watcher ? 6 : 10),
    );
    if (res.resp.statusCode == 401 || res.resp.statusCode == 403) {
      throw SessionRequestException(res.resp.statusCode, BridgeFailure.auth);
    }
    if (res.resp.statusCode != 200) throw Exception('HTTP ${res.resp.statusCode}');
    String? verifiedEndpoint;
    final data = await E2eeHttp.decodeResponse(
      resp: res.resp,
      sharedKey: device.sharedKey!,
      aad: res.ctx.aad,
      onVerified: () => verifiedEndpoint = res.endpoint,
    );
    final raw = data['sessions'];
    if (raw is! List) throw const FormatException('Invalid session catalog');
    final turns = data['completedTurns'];
    return (
      sessions: raw.whereType<Map<String, dynamic>>().map(AgentSession.fromJson).toList(),
      projects: (data['projects'] as List<dynamic>?)
          ?.whereType<Map<String, dynamic>>().map(BridgeProject.fromJson).toList(),
      completed: turns is List
          ? turns.whereType<Map<String, dynamic>>().map(BridgeHubEvent.fromJson).toList()
          : <BridgeHubEvent>[],
      cursor: (data['turnCursor'] as num?)?.toInt(),
      verifiedEndpoint: verifiedEndpoint,
      latencyMs: elapsed.elapsedMilliseconds,
    );
  }

  Future<AgentSession> createSession({
    required String providerId,
    required String title,
    String? originForm,
    String workdir = '',
    String model = '',
  }) async {
    const path = '/api/v1/sessions';
    final ctx = await _sign('POST', path, body: true);
    final env = await E2eeService.encryptJson(
      sharedKeyB64: device.sharedKey!,
      payload: {
        'providerId': providerId,
        'title': title,
        'workdir': workdir,
        if (originForm?.isNotEmpty == true) 'originForm': originForm,
        if (model.isNotEmpty) 'model': model,
      },
      aad: ctx.aad,
    );
    final resp = await _http
        .post(Uri.parse('$_base$path'), headers: ctx.headers, body: jsonEncode(env))
        .timeout(const Duration(seconds: 10));
    final data = await E2eeHttp.decodeResponse(
      resp: resp,
      sharedKey: device.sharedKey!,
      aad: ctx.aad,
    );
    if (resp.statusCode != 201) {
      throw Exception(data['error'] ?? '创建会话失败 (HTTP ${resp.statusCode})');
    }
    return AgentSession.fromJson(data['session'] as Map<String, dynamic>);
  }

  Future<AgentSession> getSession(String id, {int? limit, int? before}) =>
      _readSession(id, limit: limit, before: before);

  /// Resolve a saved bookmark without warming up a native runtime.
  Future<AgentSession> resolveSessionAlias(String id) =>
      _readSession(id, limit: 1, resolveOnly: true);

  Future<AgentSession> _readSession(String id, {int? limit, int? before, bool resolveOnly = false}) async {
    final path = '/api/v1/sessions/$id';
    final qp = <String, String>{};
    if (resolveOnly) qp['resolveOnly'] = '1';
    if (limit != null && limit > 0) qp['limit'] = '$limit';
    if (before != null && before >= 0) qp['before'] = '$before';
    final _SignedRead res;
    try {
      res = await _signedGetWithCtxRetry(path, queryParameters: qp);
    } on TimeoutException {
      throw const SessionRequestException(null, BridgeFailure.transport);
    } on IOException {
      throw const SessionRequestException(null, BridgeFailure.transport);
    } on http.ClientException {
      throw const SessionRequestException(null, BridgeFailure.transport);
    }
    final status = res.resp.statusCode;
    if (status == 403) {
      String? reason;
      try {
        if (_encryptedResponse(res.resp)) {
          final body = await E2eeHttp.decodeResponse(
            resp: res.resp, sharedKey: device.sharedKey!, aad: res.ctx.aad,
          );
          final message = body['error'];
          if (message is String && message.trim().isNotEmpty) reason = message.trim();
        }
      } catch (_) {
        // Only the authenticated Bridge may supply the reason for a denial.
      }
      throw SessionAccessDenied(reason);
    }
    if (status != 200) {
      throw SessionRequestException(status, BridgeFailure.response(res.resp,
          relay: !EndpointRouter.isLanEndpoint(_base)));
    }
    final data = await E2eeHttp.decodeResponse(
      resp: res.resp,
      sharedKey: device.sharedKey!,
      aad: res.ctx.aad,
    );
    final session = data['session'] as Map<String, dynamic>;
    return AgentSession.fromJson({
      ...session,
      for (final key in ['hasLiveRun', 'canCancel', 'runId', 'canonicalSessionId', 'taskControlVersion'])
        if (data.containsKey(key)) key: data[key],
    }, rawQueue: data['queue'] as List<dynamic>?,
        imageName: (path) => uploadedName(id, session['workdir'] as String? ?? '', path));
  }

  Future<List<ServerQueuedTurn>> deleteServerQueue(
    String sessionId, {
    String? qid,
  }) async {
    if (qid == null || qid.trim().isEmpty) {
      throw ArgumentError('A specific queued message is required');
    }
    final path = '/api/v1/sessions/$sessionId/queue';
    final ctx = await _sign('DELETE', path);
    final uri = Uri.parse('$_base$path').replace(
      queryParameters: {'qid': qid},
    );
    final resp = await _http
        .delete(uri, headers: ctx.headers)
        .timeout(const Duration(seconds: 8));
    if (resp.statusCode != 200) throw Exception('未能确认队列变化');
    final data = await E2eeHttp.decodeResponse(
      resp: resp,
      sharedKey: device.sharedKey!,
      aad: ctx.aad,
    );
    if (!data.containsKey('queue')) throw Exception('队列响应不完整');
    return ((data['queue'] as List<dynamic>?) ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(ServerQueuedTurn.fromJson)
        .toList();
  }

  Future<bool> _confirmedPost(String path, String flag, {String runId = '', String? qid}) async {
    if (runId.trim().isEmpty && qid?.trim().isNotEmpty != true) return false;
    try {
      final ctx = await _sign('POST', path);
      final uri = Uri.parse('$_base$path').replace(
        queryParameters: runId.isNotEmpty ? {'runId': runId}
            : qid == null ? null : {'qid': qid},
      );
      final resp = await _http.post(uri, headers: ctx.headers)
          .timeout(const Duration(seconds: 6));
      if (resp.statusCode != 200) return false;
      final data = await E2eeHttp.decodeResponse(
        resp: resp, sharedKey: device.sharedKey!, aad: ctx.aad,
      );
      return data[flag] == true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> flushServerQueue(String sessionId, {String? qid}) =>
      _confirmedPost('/api/v1/sessions/$sessionId/queue/flush', 'ok', qid: qid);

  Future<void> deleteSession(String id) async {
    final path = '/api/v1/sessions/$id';
    final ctx = await _sign('DELETE', path);
    await _http
        .delete(Uri.parse('$_base$path'), headers: ctx.headers)
        .timeout(const Duration(seconds: 8));
  }

  Future<bool> cancelSession(String id, {String runId = ''}) =>
      _confirmedPost('/api/v1/sessions/$id/cancel', 'cancelled', runId: runId);

  Future<void> reportDeviceMeta() async {
    try {
      final meta = await DeviceInfoService.getMeta();
      const path = '/api/v1/device/meta';
      final ctx = await _sign('POST', path, body: true);
      final env = await E2eeService.encryptJson(
        sharedKeyB64: device.sharedKey!,
        payload: {'name': meta.displayName, 'meta': meta.toJson()},
        aad: ctx.aad,
      );
      await _http
          .post(Uri.parse('$_base$path'), headers: ctx.headers, body: jsonEncode(env))
          .timeout(const Duration(seconds: 5));
    } catch (_) {}
  }

  Future<String> uploadImage({
    required String sessionId,
    required String fileName,
    required List<int> bytes,
    required String workdir,
    SessionTarget? expectedTarget,
  }) async {
    final path = '/api/v1/sessions/$sessionId/upload';
    final ctx = await _sign('POST', path, body: true);
    final env = await E2eeService.encryptJson(
      sharedKeyB64: device.sharedKey!,
      payload: {
        'fileName': fileName,
        'dataB64': base64Encode(bytes),
        'workdir': workdir,
        if (expectedTarget != null) 'expectedTarget': expectedTarget.toJson(),
      },
      aad: ctx.aad,
    );
    // Creating a file is itself a write. Retry only a dial that never
    // consumed the encrypted body, with the original total time budget.
    final request = http.Request('POST', Uri.parse('$_base$path'))
      ..headers.addAll(ctx.headers)
      ..body = jsonEncode(env);
    const budget = Duration(seconds: 25);
    final clock = Stopwatch()..start();
    final opened = await PromptDelivery.image(device).open(request, timeout: budget);
    final http.Response resp;
    try {
      resp = await http.Response.fromStream(opened.response).timeout(budget - clock.elapsed);
    } finally {
      opened.client.close();
    }
    final data = await E2eeHttp.decodeResponse(
      resp: resp,
      sharedKey: device.sharedKey!,
      aad: ctx.aad,
    );
    if (resp.statusCode != 200) {
      throw Exception(data['error'] ?? '图片上传失败 (HTTP ${resp.statusCode})');
    }
    final remote = data['path'] as String? ?? '';
    if (remote.trim().isEmpty || remote.contains(RegExp(r'[\r\n\x00]'))) {
      throw const FormatException('Invalid image upload receipt');
    }
    _uploadNames[_uploadKey(sessionId, workdir, remote)] = fileName;
    if (_uploadNames.length > 64) _uploadNames.remove(_uploadNames.keys.first);
    return remote;
  }

  Future<List<Map<String, dynamic>>> listRelays() async {
    const path = '/api/v1/relays';
    final ctx = await _sign('GET', path);
    final resp = await _http
        .get(Uri.parse('$_base$path'), headers: ctx.headers)
        .timeout(const Duration(seconds: 8));
    final data = await E2eeHttp.decodeResponse(
      resp: resp,
      sharedKey: device.sharedKey!,
      aad: ctx.aad,
    );
    if (resp.statusCode != 200) {
      throw Exception(data['error'] ?? '同步中继失败 (HTTP ${resp.statusCode})');
    }
    return ((data['items'] as List<dynamic>?) ?? const [])
        .whereType<Map<String, dynamic>>()
        .toList();
  }

  // Only for preview reads. A gateway error on a write cannot establish
  // whether the operation ran, so it must retain its own outcome handling.
  void _checkPreviewResponse(http.Response resp, String endpoint) {
    if (const {401, 403, 408, 429, 502, 503, 504}.contains(resp.statusCode)) {
      final failure = resp.statusCode == 408
          ? BridgeFailure.transport
          : BridgeFailure.response(resp, relay: !EndpointRouter.isLanEndpoint(endpoint));
      throw SessionRequestException(resp.statusCode, failure);
    }
  }

  Future<List<int>> downloadArtifactBytes(
    String sessionId,
    String relPath, {
    void Function(int received, int total)? onProgress,
  }) async {
    final path = '/api/v1/sessions/$sessionId/artifact';
    final out = <int>[];
    var offset = 0;
    const chunk = 512 * 1024;
    while (true) {
      final ctx = await _sign('POST', path, body: true);
      final env = await E2eeService.encryptJson(
        sharedKeyB64: device.sharedKey!,
        payload: {'path': relPath, 'offset': offset, 'limit': chunk},
        aad: ctx.aad,
      );
      final endpoint = _base;
      final resp = await _http
          .post(Uri.parse('$endpoint$path'), headers: ctx.headers, body: jsonEncode(env))
          .timeout(const Duration(seconds: 20));
      _checkPreviewResponse(resp, endpoint);
      final data = await E2eeHttp.decodeResponse(
        resp: resp,
        sharedKey: device.sharedKey!,
        aad: ctx.aad,
      );
      if (resp.statusCode != 200) {
        throw Exception(data['error'] ?? '读取产物失败 (HTTP ${resp.statusCode})');
      }
      final bytes = base64Decode(data['dataB64'] as String? ?? '');
      out.addAll(bytes);
      final total = (data['size'] as num?)?.toInt() ?? out.length;
      onProgress?.call(out.length, total);
      if ((data['eof'] as bool?) == true || bytes.isEmpty) break;
      offset += bytes.length;
    }
    return out;
  }

  static bool _isRetryableConnectError(Object error) {
    if (error is HandshakeException || error is TlsException || error is SocketException) {
      return true;
    }
    final msg = error.toString().toLowerCase();
    return msg.contains('handshake') ||
        msg.contains('connection terminated') ||
        msg.contains('connection reset') ||
        msg.contains('connection closed before full header');
  }

  Future<({http.Client client, http.StreamedResponse response, SignedContext ctx})>
      _openSignedStream({
    required String method,
    required String path,
    Map<String, dynamic>? payload,
    Duration timeout = const Duration(seconds: 20),
    int maxAttempts = 3,
    PromptDelivery? delivery,
  }) async {
    Object? lastErr;
    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      http.Client? client;
      try {
        final hasBody = payload != null;
        final ctx = await _sign(method, path, body: hasBody, sse: true);
        final req = http.Request(method, Uri.parse('$_base$path'));
        req.headers.addAll(ctx.headers);
        if (hasBody) {
          final env = await E2eeService.encryptJson(
            sharedKeyB64: device.sharedKey!,
            payload: payload,
            aad: ctx.aad,
          );
          req.body = jsonEncode(env);
        }
        if (delivery != null) {
          final opened = await delivery.open(req, timeout: timeout);
          return (client: opened.client, response: opened.response, ctx: ctx);
        }
        client = http.Client();
        final streamed = await client.send(req).timeout(timeout);
        return (client: client, response: streamed, ctx: ctx);
      } catch (e) {
        client?.close();
        lastErr = e;
        if (delivery == null && attempt < maxAttempts && _isRetryableConnectError(e)) {
          await Future<void>.delayed(Duration(milliseconds: 350 * attempt));
          continue;
        }
        rethrow;
      }
    }
    throw lastErr ?? Exception('Stream connection failed');
  }

  // Both POST and reattach GET must reconcile missing or unreadable frames.
  // Older Bridges omit sequence numbers. Never silently downgrade mid-stream.
  Stream<BridgeStreamEvent> _sessionEvents(http.StreamedResponse response, String aad) async* {
    var next = 1;
    await for (final line in response.stream
        .timeout(const Duration(seconds: 45))
        .transform(utf8.decoder)
        .transform(const LineSplitter())) {
      if (!line.startsWith('data:')) continue;
      final payload = line.substring(5).trim();
      if (payload.isEmpty) continue;
      final plain = await E2eeService.decryptJson(
        sharedKeyB64: device.sharedKey!,
        envelope: jsonDecode(payload) as Map<String, dynamic>,
        aad: aad,
      );
      final seq = plain['seq'];
      if (seq != null || next > 1 || plain.containsKey('through')) {
        final through = plain['through'] ?? seq;
        if (seq is! int || seq != next || through is! int || through < seq) {
          yield const BridgeStreamEvent(type: 'transport_lost');
          return;
        }
        next = through + 1;
      }
      final event = BridgeStreamEvent.fromJson(plain);
      yield event;
      if (const {'done', 'error', 'idle', 'queued'}.contains(event.type)) return;
    }
    yield const BridgeStreamEvent(type: 'transport_lost');
  }

  Stream<BridgeStreamEvent> streamPrompt(
    String sessionId,
    String prompt, {
    SessionTarget? expectedTarget,
    String? model,
    String? reasoningEffort,
  }) async* {
    http.Client? client;
    final delivery = PromptDelivery(device);
    try {
      final path = '/api/v1/sessions/$sessionId/messages';
      final opened = await _openSignedStream(
        method: 'POST',
        path: path,
        // Only the guarded body can retry a dial. Never replay this POST.
        delivery: delivery,
        maxAttempts: 1,
        payload: {
          'prompt': prompt,
          if (expectedTarget != null) 'expectedTarget': expectedTarget.toJson(),
          if (model != null && model.isNotEmpty) 'model': model,
          if (reasoningEffort != null && reasoningEffort.isNotEmpty)
            'reasoningEffort': reasoningEffort,
        },
        timeout: const Duration(seconds: 20),
      );
      client = opened.client;
      final streamed = opened.response;
      final ctx = opened.ctx;
      if (streamed.statusCode != 200) {
        var detail = S.t('请求被拒绝 (HTTP ${streamed.statusCode})', 'Request rejected (HTTP ${streamed.statusCode})');
        try {
          final bodyBytes = await streamed.stream.toBytes().timeout(const Duration(seconds: 6));
          final resp = http.Response.bytes(bodyBytes, streamed.statusCode);
          final dec = await E2eeHttp.decodeResponse(
            resp: resp,
            sharedKey: device.sharedKey!,
            aad: ctx.aad,
          );
          if (dec['error'] is String && (dec['error'] as String).trim().isNotEmpty) {
            detail = dec['error'] as String;
          }
        } catch (_) {}
        yield BridgeStreamEvent(type: 'error', text: detail, httpStatus: streamed.statusCode);
        return;
      }

      var first = true;
      await for (final event in _sessionEvents(streamed, ctx.aad)) {
        if (event.deliveryUncertain) {
          delivery.lost();
        } else if (first) {
          delivery.firstFrame(event.type == 'queued');
        }
        first = false;
        yield event;
      }
    } catch (_) {
      if (!delivery.handedOff) {
        yield BridgeStreamEvent(type: 'error', beforeBody: true, text: S.t(
          '消息未发出，请检查连接后重试。', 'Message not sent. Check the connection and retry.',
        ));
      } else {
        delivery.lost();
        yield const BridgeStreamEvent(type: 'transport_lost');
      }
    } finally {
      client?.close();
    }
  }

  /// Subscribes to an already-running detached turn on the Bridge Session Hub,
  /// replaying buffered events and streaming subsequent deltas live.
  Stream<BridgeStreamEvent> attachSessionStream(String sessionId) async* {
    http.Client? client;
    try {
      final path = '/api/v1/sessions/$sessionId/stream';
      final opened = await _openSignedStream(
        method: 'GET',
        path: path,
        timeout: const Duration(seconds: 15),
      );
      client = opened.client;
      final streamed = opened.response;
      final ctx = opened.ctx;
      if (streamed.statusCode != 200) {
        yield BridgeStreamEvent(
          type: 'transport_lost',
          text: 'HTTP ${streamed.statusCode}',
          httpStatus: streamed.statusCode,
        );
        return;
      }
      await for (final event in _sessionEvents(streamed, ctx.aad)) {
        yield event;
      }
    } catch (e) {
      yield BridgeStreamEvent(type: 'transport_lost', text: '$e');
    } finally {
      client?.close();
    }
  }

  Future<GitStatusSnapshot> getSessionGitStatus(String sessionId) async {
    final path = '/api/v1/sessions/$sessionId/git/status';
    // A status read can also follow an uncertain write. Retry a failed
    // connection once, but keep HTTP failures visible for explicit review.
    final read = await _signedGetWithCtxRetry(
      path,
      timeout: const Duration(seconds: 12),
      connectionRetryOnly: true,
    );
    final resp = read.resp;
    _checkPreviewResponse(resp, read.endpoint);
    _checkGitAccess(resp);
    final data = await E2eeHttp.decodeResponse(
      resp: resp,
      sharedKey: device.sharedKey!,
      aad: read.ctx.aad,
    );
    if (resp.statusCode != 200) {
      throw Exception(data['error'] ?? '读取 Git 状态失败 (HTTP ${resp.statusCode})');
    }
    return GitStatusSnapshot.fromJson(data);
  }

  Future<({String diff, bool truncated})> getSessionGitDiff(
    String sessionId,
    String relPath, {
    String version = '',
    bool untracked = false,
  }) async {
    final path = '/api/v1/sessions/$sessionId/git/diff';
    final ctx = await _sign('POST', path, body: true);
    final env = await E2eeService.encryptJson(
      sharedKeyB64: device.sharedKey!,
      payload: {'path': relPath, 'untracked': untracked, if (version.isNotEmpty) 'version': version},
      aad: ctx.aad,
    );
    final endpoint = _base;
    final resp = await _http
        .post(Uri.parse('$endpoint$path'), headers: ctx.headers, body: jsonEncode(env))
        .timeout(const Duration(seconds: 15));
    _checkPreviewResponse(resp, endpoint);
    _checkGitAccess(resp);
    final data = await E2eeHttp.decodeResponse(
      resp: resp,
      sharedKey: device.sharedKey!,
      aad: ctx.aad,
    );
    if (resp.statusCode != 200) {
      throw Exception(data['error'] ?? '读取 Diff 失败 (HTTP ${resp.statusCode})');
    }
    return (
      diff: data['diff'] as String? ?? '',
      truncated: data['truncated'] == true,
    );
  }

  void _checkGitAccess(http.Response resp) {
    if (const {401, 403, 404, 410}.contains(resp.statusCode)) {
      throw SessionRequestException(resp.statusCode, BridgeFailure.response(resp,
          relay: !EndpointRouter.isLanEndpoint(_base)));
    }
  }

  Future<T> _postGitWrite<T>(
    String path, SignedContext ctx, Map<String, dynamic> env, {
    required Duration timeout,
    required String fallback,
    required T Function(Map<String, dynamic>) read,
  }) async {
    final http.Response resp;
    final Map<String, dynamic> data;
    try {
      resp = await _http
          .post(Uri.parse('$_base$path'), headers: ctx.headers, body: jsonEncode(env))
          .timeout(timeout);
      _checkGitAccess(resp);
      data = await E2eeHttp.decodeResponse(resp: resp, sharedKey: device.sharedKey!, aad: ctx.aad);
      if (resp.statusCode == 200 && data['error'] == null) return read(data);
    } on SessionRequestException {
      rethrow;
    } on TypeError {
      // A malformed success response cannot establish that nothing changed.
      throw GitReviewRequired.unconfirmed();
    } on Exception {
      throw GitReviewRequired.unconfirmed();
    }
    final code = resp.statusCode;
    if (code == 409 && data['status'] == 'partial') {
      final reason = data['error'];
      throw GitPartialWrite(reason is String && reason.trim().isNotEmpty
          ? reason
          : S.t('操作已部分完成，请在电脑上核对 Git 状态，避免重复操作。',
              'Operation partially applied. Check Git on the computer before continuing.'));
    }
    if (code == 400 || code == 409 || code == 429) {
      throw GitWriteRejected(data['error']?.toString() ?? '$fallback (HTTP $code)');
    }
    throw GitReviewRequired.unconfirmed();
  }

  Future<GitStatusSnapshot> discardSessionGitFile(
    String sessionId,
    String relPath, {
    required SessionTarget expectedTarget,
    required String version,
    bool untracked = false,
  }) async {
    final path = '/api/v1/sessions/$sessionId/git/discard';
    final ctx = await _sign('POST', path, body: true);
    final env = await E2eeService.encryptJson(
      sharedKeyB64: device.sharedKey!,
      payload: {'path': relPath, 'untracked': untracked, 'version': version, 'expectedTarget': expectedTarget.toJson()},
      aad: ctx.aad,
    );
    return _postGitWrite(path, ctx, env,
      timeout: const Duration(seconds: 15),
      fallback: '回退文件失败',
      read: GitStatusSnapshot.fromJson,
    );
  }

  Future<({String commitHash, GitStatusSnapshot status})> commitSessionGitChanges(
    String sessionId, {
    required SessionTarget expectedTarget,
    required String message,
    required List<String> paths,
    required Map<String, String> versions,
    bool stageAll = false,
  }) async {
    final path = '/api/v1/sessions/$sessionId/git/commit';
    final ctx = await _sign('POST', path, body: true);
    final env = await E2eeService.encryptJson(
      sharedKeyB64: device.sharedKey!,
      payload: {
        'message': message,
        'paths': paths,
        'versions': versions,
        'stageAll': stageAll,
        'expectedTarget': expectedTarget.toJson(),
      },
      aad: ctx.aad,
    );
    return _postGitWrite(path, ctx, env,
      timeout: const Duration(seconds: 20),
      fallback: '提交失败',
      read: (data) => (
        commitHash: data['commitHash'] as String? ?? '',
        status: GitStatusSnapshot.fromJson(data['status'] as Map<String, dynamic>? ?? const {}),
      ),
    );
  }

  /// Opens a persistent E2EE SSE connection to Bridge's global event bus.
  Stream<BridgeHubEvent> streamEvents({int since = 0, http.Client? connection}) async* {
    final client = connection ?? http.Client();
    try {
      const path = '/api/v1/events';
      final ctx = await _sign('GET', path, sse: true);
      final req = http.Request('GET', Uri.parse('$_base$path'));
      if (since > 0) req.headers['Last-Event-ID'] = '$since';
      req.headers.addAll(ctx.headers);
      final streamed = await client.send(req).timeout(const Duration(seconds: 15));
      if (streamed.statusCode != 200) return;
      // Bridge sends a heartbeat every 25s. Reconnect a silent half-open socket.
      await for (final line in streamed.stream.timeout(const Duration(seconds: 60))
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter())) {
        if (!line.startsWith('data:')) continue;
        final payload = line.substring(5).trim();
        if (payload.isEmpty) continue;
        try {
          final outer = jsonDecode(payload) as Map<String, dynamic>;
          final plain = await E2eeService.decryptJson(
            sharedKeyB64: device.sharedKey!,
            envelope: outer,
            aad: ctx.aad,
          );
          yield BridgeHubEvent.fromJson(plain);
        } catch (_) {}
      }
    } finally {
      client.close();
    }
  }

  Future<List<PendingApproval>> listPendingApprovals() async {
    const path = '/api/v1/approvals';
    final ctx = await _sign('GET', path);
    final resp = await _http
        .get(Uri.parse('$_base$path'), headers: ctx.headers)
        .timeout(const Duration(seconds: 8));
    final data = await E2eeHttp.decodeResponse(
      resp: resp,
      sharedKey: device.sharedKey!,
      aad: ctx.aad,
    );
    final items = data['items'];
    if (resp.statusCode != 200 || items is! List ||
        items.any((item) => item is! Map || item['id'] is! String || (item['id'] as String).isEmpty)) {
      throw Exception('审批列表暂不可用');
    }
    return items
        .whereType<Map<String, dynamic>>()
        .map(PendingApproval.fromJson)
        .toList();
  }

  Future<bool> decideApproval(String id, {required bool approve}) async {
    final path = '/api/v1/approvals/$id/decide';
    final ctx = await _sign('POST', path, body: true);
    final env = await E2eeService.encryptJson(
      sharedKeyB64: device.sharedKey!,
      payload: {'decision': approve ? 'approve' : 'reject'},
      aad: ctx.aad,
    );
    final resp = await _http
        .post(Uri.parse('$_base$path'), headers: ctx.headers, body: jsonEncode(env))
        .timeout(const Duration(seconds: 10));
    final data = await E2eeHttp.decodeResponse(
      resp: resp,
      sharedKey: device.sharedKey!,
      aad: ctx.aad,
    );
    return resp.statusCode == 200 && data['ok'] == true;
  }

  Future<BridgeDiagnosticsSnapshot> getDiagnostics() async {
    const path = '/api/v1/diagnostics';
    final ctx = await _sign('GET', path);
    final resp = await _http
        .get(Uri.parse('$_base$path'), headers: ctx.headers)
        .timeout(const Duration(seconds: 10));
    final data = await E2eeHttp.decodeResponse(
      resp: resp,
      sharedKey: device.sharedKey!,
      aad: ctx.aad,
    );
    if (resp.statusCode != 200) {
      throw Exception(
        data['error'] ??
            S.t('读取诊断日志失败 (HTTP ${resp.statusCode})', 'Failed to load diagnostics (HTTP ${resp.statusCode})'),
      );
    }
    return BridgeDiagnosticsSnapshot.fromJson(data);
  }

  Stream<TerminalStreamEvent> execTerminalStream({
    required String runId,
    required String command,
    String cwd = '',
  }) async* {
    http.Client? client;
    try {
      const path = '/api/v1/terminal/exec';
      final opened = await _openSignedStream(
        method: 'POST',
        path: path,
        maxAttempts: 1,
        payload: {'runId': runId, 'command': command, 'cwd': cwd},
        timeout: const Duration(seconds: 20),
      );
      client = opened.client;
      final streamed = opened.response;
      final ctx = opened.ctx;
      if (streamed.statusCode != 200) {
        final bytes = await streamed.stream.toBytes();
        String detail = '';
        if (streamed.statusCode != 404) {
          try {
            final decoded = await E2eeHttp.decodeResponse(
              resp: http.Response.bytes(bytes, streamed.statusCode),
              sharedKey: device.sharedKey!,
              aad: ctx.aad,
            );
            detail = (decoded['error'] as String? ?? '').trim();
          } catch (_) {
            detail = utf8.decode(bytes, allowMalformed: true).trim();
          }
        }
        yield TerminalStreamEvent(
          type: 'error',
          text: streamed.statusCode == 404
              ? S.t('电脑端 Bridge 版本过旧，请升级至 v0.10.35+ 后使用穿透终端', 'Desktop Bridge is too old; update to v0.10.35+ to use E2EE terminal')
              : S.t(
                  '终端请求失败 (HTTP ${streamed.statusCode})${detail.isNotEmpty ? '：$detail' : ''}',
                  'Terminal request failed (HTTP ${streamed.statusCode})${detail.isNotEmpty ? ': $detail' : ''}',
                ),
        );
        return;
      }
      await for (final line in streamed.stream.timeout(const Duration(seconds: 45))
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter())) {
        if (!line.startsWith('data:')) continue;
        final payload = line.substring(5).trim();
        if (payload.isEmpty) continue;
        try {
          final outer = jsonDecode(payload) as Map<String, dynamic>;
          final plain = await E2eeService.decryptJson(
            sharedKeyB64: device.sharedKey!,
            envelope: outer,
            aad: ctx.aad,
          );
          final event = TerminalStreamEvent.fromJson(plain);
          yield event;
          if (event.type == 'exit') return;
        } catch (_) {}
      }
      yield TerminalStreamEvent(type: 'error',
        text: S.t('未收到命令退出状态，请在主机核实后再重试', 'Command outcome unknown. Check the host before retrying.'));
    } catch (e) {
      yield TerminalStreamEvent(
        type: 'error',
        text: S.t('终端连接中断：$e', 'Terminal connection interrupted: $e'),
      );
    } finally {
      client?.close();
    }
  }

  Future<bool> cancelTerminalRun(String runId) async {
    try {
      const path = '/api/v1/terminal/cancel';
      final ctx = await _sign('POST', path, body: true);
      final env = await E2eeService.encryptJson(
        sharedKeyB64: device.sharedKey!,
        payload: {'runId': runId},
        aad: ctx.aad,
      );
      final resp = await _http
          .post(Uri.parse('$_base$path'), headers: ctx.headers, body: jsonEncode(env))
          .timeout(const Duration(seconds: 6));
      final data = await E2eeHttp.decodeResponse(
        resp: resp,
        sharedKey: device.sharedKey!,
        aad: ctx.aad,
      );
      return resp.statusCode == 200 && data['cancelled'] == true;
    } catch (_) {
      return false;
    }
  }

  Future<Map<String, dynamic>?> getWorkspaceSync() async {
    try {
      const path = '/api/v1/sync';
      final ctx = await _sign('GET', path);
      final resp = await _http
          .get(Uri.parse('$_base$path'), headers: ctx.headers)
          .timeout(const Duration(seconds: 6));
      if (resp.statusCode != 200) return null;
      return await E2eeHttp.decodeResponse(
        resp: resp,
        sharedKey: device.sharedKey!,
        aad: ctx.aad,
      );
    } catch (_) {
      return null;
    }
  }

  Future<bool> putWorkspaceSync(Map<String, dynamic> patch) async {
    try {
      const path = '/api/v1/sync';
      final ctx = await _sign('PUT', path, body: true);
      final env = await E2eeService.encryptJson(
        sharedKeyB64: device.sharedKey!,
        payload: patch,
        aad: ctx.aad,
      );
      final resp = await _http
          .put(Uri.parse('$_base$path'), headers: ctx.headers, body: jsonEncode(env))
          .timeout(const Duration(seconds: 6));
      return resp.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  Future<bool> flushBridgeCache() async {
    try {
      const path = '/api/v1/cache/flush';
      final ctx = await _sign('POST', path, body: true);
      final env = await E2eeService.encryptJson(
        sharedKeyB64: device.sharedKey!,
        payload: const <String, dynamic>{},
        aad: ctx.aad,
      );
      final resp = await _http
          .post(Uri.parse('$_base$path'), headers: ctx.headers, body: jsonEncode(env))
          .timeout(const Duration(seconds: 10));
      return resp.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  Future<PreviewProxyResponse> proxyLocalHttp({
    required int port,
    required String method,
    required String path,
    Map<String, String> headers = const {},
    String bodyBase64 = '',
  }) async {
    const apiPath = '/api/v1/preview/http';
    final ctx = await _sign('POST', apiPath, body: true);
    final env = await E2eeService.encryptJson(
      sharedKeyB64: device.sharedKey!,
      payload: {
        'port': port,
        'method': method,
        'path': path,
        if (headers.isNotEmpty) 'headers': headers,
        if (bodyBase64.isNotEmpty) 'bodyBase64': bodyBase64,
      },
      aad: ctx.aad,
    );
    final resp = await _http
        .post(Uri.parse('$_base$apiPath'), headers: ctx.headers, body: jsonEncode(env))
        .timeout(const Duration(seconds: 20));
    if (resp.statusCode != 200) {
      String msg = 'HTTP ${resp.statusCode}';
      try {
        final j = jsonDecode(utf8.decode(resp.bodyBytes, allowMalformed: true))
            as Map<String, dynamic>;
        if (j['error'] is String && (j['error'] as String).isNotEmpty) {
          msg = j['error'] as String;
        }
      } catch (_) {}
      throw Exception(msg);
    }
    final data = await E2eeHttp.decodeResponse(
      resp: resp,
      sharedKey: device.sharedKey!,
      aad: ctx.aad,
    );
    final rawHeaders = (data['headers'] as Map<String, dynamic>?) ?? const {};
    return PreviewProxyResponse(
      status: (data['status'] as num?)?.toInt() ?? 200,
      headers: rawHeaders.map((k, v) => MapEntry(k, v?.toString() ?? '')),
      bodyBytes: base64Decode((data['bodyBase64'] as String?) ?? ''),
    );
  }

  Future<ScreenQRScanResult> scanScreenQRs() async {
    const path = '/api/v1/screen/qr-scan';
    final ctx = await _sign('POST', path);
    final resp = await _http
        .post(Uri.parse('$_base$path'), headers: ctx.headers)
        .timeout(const Duration(seconds: 20));
    final data = await E2eeHttp.decodeResponse(
      resp: resp,
      sharedKey: device.sharedKey!,
      aad: ctx.aad,
    );
    if (resp.statusCode != 200) {
      throw Exception(data['error'] ?? 'HTTP ${resp.statusCode}');
    }
    return ScreenQRScanResult.fromJson(data);
  }

  Future<WeixinRemoteStatus> getWeixinStatus() async {
    const path = '/api/v1/weixin/status';
    final ctx = await _sign('GET', path);
    final resp = await _http
        .get(Uri.parse('$_base$path'), headers: ctx.headers)
        .timeout(const Duration(seconds: 12));
    final data = await E2eeHttp.decodeResponse(
      resp: resp,
      sharedKey: device.sharedKey!,
      aad: ctx.aad,
    );
    if (resp.statusCode != 200) {
      throw Exception(data['error'] ?? 'HTTP ${resp.statusCode}');
    }
    return WeixinRemoteStatus.fromJson(data);
  }

  Future<WeixinRemoteStatus> startWeixinQR() async {
    const path = '/api/v1/weixin/qr';
    final ctx = await _sign('POST', path);
    final resp = await _http
        .post(Uri.parse('$_base$path'), headers: ctx.headers)
        .timeout(const Duration(seconds: 20));
    final data = await E2eeHttp.decodeResponse(
      resp: resp,
      sharedKey: device.sharedKey!,
      aad: ctx.aad,
    );
    if (resp.statusCode != 200) {
      throw Exception(data['error'] ?? 'HTTP ${resp.statusCode}');
    }
    return WeixinRemoteStatus.fromJson(data);
  }

  Future<WeixinRemoteStatus> disconnectWeixin() async {
    const path = '/api/v1/weixin/disconnect';
    final ctx = await _sign('POST', path);
    final resp = await _http
        .post(Uri.parse('$_base$path'), headers: ctx.headers)
        .timeout(const Duration(seconds: 12));
    final data = await E2eeHttp.decodeResponse(
      resp: resp,
      sharedKey: device.sharedKey!,
      aad: ctx.aad,
    );
    if (resp.statusCode != 200) {
      throw Exception(data['error'] ?? 'HTTP ${resp.statusCode}');
    }
    return WeixinRemoteStatus.fromJson(data);
  }
}

class PreviewProxyResponse {
  const PreviewProxyResponse({
    required this.status,
    required this.headers,
    required this.bodyBytes,
  });

  final int status;
  final Map<String, String> headers;
  final List<int> bodyBytes;
}
