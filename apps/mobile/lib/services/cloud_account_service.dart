import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

typedef VaultData = ({
  int version,
  List<Map<String, dynamic>> hosts,
  Map<String, dynamic> extra,
  Map<String, dynamic> encrypted,
});

class VaultChanges {
  const VaultChanges(this.added, this.updated, this.removed);
  final int added;
  final int updated;
  final int removed;

  static VaultChanges compare(List<Map<String, dynamic>> before, List<Map<String, dynamic>> after) {
    final left = [...before];
    int added = 0, updated = 0;
    for (final host in after) {
      final i = left.indexWhere(
        (old) =>
            old['baseUrl'] == host['baseUrl'] &&
            (old['deviceId'] == host['deviceId'] ||
                (host['id'] != null && old['id'] == host['id'])),
      );
      if (i < 0) {
        added++;
      } else if (!mapEquals(left.removeAt(i), host)) {
        updated++;
      }
    }
    return VaultChanges(added, updated, left.length);
  }
}

class CloudAccountService extends ChangeNotifier {
  CloudAccountService._();
  @visibleForTesting
  CloudAccountService.forTest();
  static final CloudAccountService instance = CloudAccountService._();

  static const _kTokenKey = 'meshdesk_cloud_session_token_v1';
  static const _kApiBase = 'https://account.meshdeskai.com/account-api';
  static const int vaultKdfIters = 210000;

  Future<void>? _initializing;
  Future<void>? _refreshing;
  int _generation = 0;
  int _vaultRevision = 0;
  bool _loaded = false;
  bool retryPending = false;
  bool get restoring => !_loaded || (loading && !isLoggedIn);
  bool get hasSession => _sessionToken != null;
  int get generation => _generation;
  bool loading = false;
  String? _sessionToken;
  Map<String, dynamic>? user;
  List<Map<String, dynamic>> tokens = const [];
  List<({String id, String name})> hosts = const [];
  int _directoryRevision = 0;

  Future<void>? _directoryFetch;
  bool _directoryPending = false;

  Future<void> refreshHosts({bool afterPairing = false}) {
    if (!isLoggedIn) return Future.value();
    final active = _directoryFetch;
    if (active != null) {
      // A response already in flight can predate the new binding.
      if (afterPairing) {
        _directoryPending = true;
        _directoryRevision++;
      }
      return active;
    }
    final generation = _generation;
    return _directoryFetch = _refreshDirectory(generation).whenComplete(() {
      if (generation == _generation) _directoryFetch = null;
    });
  }

  Future<void> _refreshDirectory(int generation) async {
    do {
      _directoryPending = false;
      await _fetchHosts();
    } while (generation == _generation && _directoryPending && isLoggedIn);
  }

  Future<void> _fetchHosts() async {
    final gen = _generation;
    final revision = ++_directoryRevision;
    try {
      final data = await _req('/hosts', token: _sessionToken);
      if (gen != _generation || revision != _directoryRevision) return;
      final rows = (data['hosts'] as List).whereType<Map<String, dynamic>>();
      final next = [
        for (final row in rows)
          if (row['id'] is String && row['name'] is String && (row['id'] as String).isNotEmpty)
            (id: row['id'] as String, name: row['name'] as String),
      ];
      if (listEquals(hosts, next)) return;
      hosts = next;
      notifyListeners();
    } catch (_) {
      // A directory outage or older account server does not invalidate a login.
    }
  }

  Future<void> unbindHost(String id) async {
    final gen = _generation;
    checkSession(gen);
    final result = await _req('/hosts', method: 'DELETE', token: _sessionToken, body: {'id': id});
    checkSession(gen);
    if (result['ok'] != true) throw const FormatException('Unconfirmed host removal');
    _directoryRevision++;
    hosts = hosts.where((h) => h.id != id).toList();
    notifyListeners();
  }
  int vaultVersion = 0;
  String? _verifiedHosts;
  int? _verifiedVersion;

  bool? matchesBackup(List<Map<String, dynamic>> hosts) {
    if (_verifiedHosts == null) return null;
    return _verifiedVersion == vaultVersion && _verifiedHosts == jsonEncode(hosts);
  }

  String relayUrl = 'https://relay.meshdeskai.com';

  bool get isLoggedIn => _sessionToken != null && user != null;

  // The account credential never leaves this service or follows redirects.
  Future<http.Response> voiceRequest(
    http.Client client, {
    List<int>? wav,
    String? requestId,
    String? digest,
    bool prepare = false,
    bool gzip = false,
  }) async {
    final generation = _generation;
    if (!isLoggedIn) throw StateError('Sign in required');
    final path = digest != null ? 'result' : wav == null ? 'quota' : 'transcribe';
    final abort = Completer<void>();
    final request = http.AbortableRequest(
      wav == null ? 'GET' : 'POST',
      Uri.parse('$_kApiBase/voice/$path'),
      abortTrigger: abort.future,
    )
      ..followRedirects = false
      ..headers['Authorization'] = 'Bearer $_sessionToken'
      ..headers['Accept'] = 'application/json';
    if (prepare) request.headers['X-Voice-Prepare'] = '1';
    if (digest != null) request.headers['X-Voice-SHA256'] = digest;
    if (digest != null || wav != null) request.headers['X-Voice-Request-Id'] = requestId!;
    if (wav != null) {
      request.headers['Content-Type'] = 'audio/wav';
      if (gzip) request.headers['Content-Encoding'] = 'gzip';
      request.bodyBytes = wav;
    }
    final timeout = Duration(seconds: wav == null ? 8 : 60);
    final response = await client.send(request).then(http.Response.fromStream)
        .timeout(timeout, onTimeout: () {
          abort.complete();
          throw TimeoutException('Voice request timed out', timeout);
        });
    checkSession(generation);
    if (response.statusCode == 401) unawaited(refresh());
    return response;
  }

  Future<void> ensureLoaded() {
    if (_initializing != null) return _initializing!;
    if (_loaded) {
      return retryPending || (hasSession && !isLoggedIn) ? refresh() : Future.value();
    }
    return _initializing = _restore(_generation).whenComplete(() {
      _initializing = null;
    });
  }

  Future<void> _restore(int generation) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (generation != _generation) return;
      final stored = prefs.get(_kTokenKey);
      final token = stored is String ? stored.trim() : null;
      _sessionToken = token != null && token.isNotEmpty ? token : null;
      _loaded = true;
      if (hasSession) await refresh();
    } catch (_) {
      if (generation == _generation) retryPending = true;
    } finally {
      if (generation == _generation) notifyListeners();
    }
  }

  void checkSession(int generation) {
    if (generation != _generation || !hasSession) throw Exception('账号已切换，请重试');
  }

  Future<Map<String, dynamic>> _req(
    String path, {
    String method = 'GET',
    String? token,
    Map<String, dynamic>? body,
  }) async {
    final uri = Uri.parse('$_kApiBase$path');
    final headers = <String, String>{
      'Accept': 'application/json',
      if (body != null) 'Content-Type': 'application/json',
      if (token != null) 'Authorization': 'Bearer $token',
    };
    final client = http.Client();
    try {
      final req = http.Request(method, uri)..headers.addAll(headers);
      if (body != null) req.body = jsonEncode(body);
      final resp = await client
          .send(req)
          .then(http.Response.fromStream)
          .timeout(const Duration(seconds: 12));
      if (resp.statusCode == 401 && path == '/auth/me') {
        return {'authenticated': false, 'expired': true};
      }
      if (resp.statusCode == 409 && path == '/vault') {
        throw Exception('云端备份已更新，请先恢复再重试');
      }
      final data = resp.bodyBytes.isNotEmpty
          ? (jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>? ?? {})
          : <String, dynamic>{};
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw Exception((data['error'] as String?) ?? '请求失败 (${resp.statusCode})');
      }
      return data;
    } finally {
      client.close();
    }
  }

  int _reset() {
    _generation++;
    _initializing = null;
    _refreshing = null;
    _directoryFetch = null;
    _directoryPending = false;
    _loaded = true;
    loading = retryPending = false;
    _sessionToken = null;
    user = null;
    tokens = const [];
    hosts = const [];
    vaultVersion = 0;
    _verifiedHosts = null;
    relayUrl = 'https://relay.meshdeskai.com';
    notifyListeners();
    return _generation;
  }

  Future<void> _persist(String? token, int generation) async {
    final prefs = await SharedPreferences.getInstance();
    if (generation != _generation) return;
    final ok = token == null
        ? await prefs.remove(_kTokenKey)
        : await prefs.setString(_kTokenKey, token);
    if (!ok) throw Exception('本地账号状态保存失败，请重试');
  }

  Future<void> refresh() {
    if (!_loaded) return ensureLoaded();
    if (!hasSession) return Future.value();
    final generation = _generation;
    return _refreshing ??= Future.microtask(() => _refresh(generation)).whenComplete(() {
      if (generation != _generation) return;
      _refreshing = null;
      loading = false;
      notifyListeners();
    });
  }

  Future<void> _refresh(int generation) async {
    if (generation != _generation) return;
    final token = _sessionToken;
    final revision = _vaultRevision;
    loading = true;
    notifyListeners();
    try {
      var me = await _req('/auth/me', token: token);
      if (generation != _generation) return;
      // The account endpoint also returns false for transient store failures.
      if (me['authenticated'] == false && me['expired'] != true) {
        me = await _req('/auth/me', token: token);
        if (generation != _generation) return;
      }
      if (me['authenticated'] == false) {
        await _persist(null, _reset());
        return;
      }
      if (me['authenticated'] != true ||
          me['user'] is! Map<String, dynamic> ||
          (me['user'] as Map).isEmpty) {
        throw const FormatException('账号信息不完整');
      }
      user = Map<String, dynamic>.from(me['user'] as Map);
      if (revision == _vaultRevision && me['vaultVersion'] is num) {
        vaultVersion = (me['vaultVersion'] as num).toInt();
      }
      retryPending = false;
      notifyListeners();
      unawaited(refreshHosts());
      final data = await _req('/tokens', token: token);
      if (generation != _generation) return;
      relayUrl = (data['relayUrl'] as String?) ?? relayUrl;
      tokens = (data['tokens'] as List? ?? const []).whereType<Map<String, dynamic>>().toList();
    } catch (_) {
      if (generation == _generation) retryPending = true;
    }
  }

  Future<int> requestCode(String email, {String purpose = 'register'}) async {
    final res = await _req(
      '/auth/request-code',
      method: 'POST',
      body: {'email': email.trim(), 'purpose': purpose},
    );
    return (res['cooldownSec'] as num?)?.toInt() ?? 60;
  }

  Future<void> login(String email, String password) async {
    final generation = _reset();
    final res = await _req(
      '/auth/login',
      method: 'POST',
      body: {
        'email': email.trim(),
        'password': password,
        'clientType': 'mobile',
        'deviceLabel': 'MeshDesk Android',
      },
    );
    await _finishAuth(res, generation);
  }

  Future<void> register(String email, String code, String password) async {
    final generation = _reset();
    final res = await _req(
      '/auth/register',
      method: 'POST',
      body: {
        'email': email.trim(),
        'code': code.trim(),
        'password': password,
        'clientType': 'mobile',
        'deviceLabel': 'MeshDesk Android',
      },
    );
    await _finishAuth(res, generation);
  }

  Future<void> resetPassword(String email, String code, String password) async {
    final generation = _reset();
    final res = await _req(
      '/auth/reset-password',
      method: 'POST',
      body: {
        'email': email.trim(),
        'code': code.trim(),
        'newPassword': password,
        'clientType': 'mobile',
        'deviceLabel': 'MeshDesk Android',
      },
    );
    await _finishAuth(res, generation);
  }

  Future<void> _finishAuth(Map<String, dynamic> res, int generation) async {
    final token = (res['sessionToken'] as String?)?.trim() ?? '';
    if (token.isEmpty) throw Exception('账号服务未返回会话令牌');
    await _persist(token, generation);
    if (generation != _generation) throw Exception('本次登录已取消');
    _sessionToken = token;
    await refresh();
    if (!isLoggedIn || generation != _generation) {
      throw Exception('未能确认账号状态，请检查网络后重试');
    }
  }

  Future<Map<String, dynamic>> redeemCode(String code) async {
    final generation = _generation;
    checkSession(generation);
    final res = await _req(
      '/tokens/redeem',
      token: _sessionToken,
      method: 'POST',
      body: {'code': code.trim()},
    );
    checkSession(generation);
    await refresh();
    checkSession(generation);
    return res;
  }

  Future<void> logout() async {
    final token = _sessionToken;
    final generation = _reset();
    await _persist(null, generation);
    if (token != null) {
      try {
        await _req('/auth/logout', token: token, method: 'POST', body: const {});
      } catch (_) {
        // Local sign-out takes effect even if the service is unreachable.
      }
    }
  }

  static String _b64UrlEncode(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');

  static Uint8List _b64UrlDecode(String input) {
    final norm = base64Url.normalize(input.trim());
    return Uint8List.fromList(base64Url.decode(norm));
  }

  static Future<SecretKey> _deriveVaultKey(String passphrase, List<int> salt, int iterations) {
    final kdf = Pbkdf2(macAlgorithm: Hmac.sha256(), iterations: iterations, bits: 256);
    return kdf.deriveKeyFromPassword(password: passphrase, nonce: salt);
  }

  static List<int> _randBytes(int len) {
    final rng = Random.secure();
    return List<int>.generate(len, (_) => rng.nextInt(256));
  }

  Future<int> uploadVault(
    String passphrase,
    List<Map<String, dynamic>> hosts, {
    required Future<bool> Function(VaultChanges changes) confirm,
    Map<String, dynamic>? preferences,
  }) async {
    final uid = (user?['id'] as String?) ?? '';
    if (uid.isEmpty) throw Exception('请先登录账号');
    if (passphrase.length < 8) throw Exception('同步口令至少需要 8 位字符');
    if (hosts.isEmpty) throw Exception('本机没有可备份的主机');
    final generation = _generation;
    final previous = vaultVersion > 0 ? await readVault(passphrase) : null;
    checkSession(generation);
    final base = previous?.version ?? 0;
    final changes = VaultChanges.compare(previous?.hosts ?? [], hosts);
    if (!await confirm(changes)) return 0;
    checkSession(generation);
    if (previous != null) await _archive(uid, previous.encrypted);
    checkSession(generation);
    final nextVer = base + 1;
    final salt = _randBytes(16);
    final nonce = _randBytes(12);
    final key = await _deriveVaultKey(passphrase, salt, vaultKdfIters);
    final aad = utf8.encode('meshdesk-vault-v1|$uid|$nextVer');
    final pt = utf8.encode(
      jsonEncode({...?previous?.extra, 'hosts': hosts, 'mobilePrefs': ?preferences}),
    );
    final box = await AesGcm.with256bits().encrypt(pt, secretKey: key, nonce: nonce, aad: aad);
    final combined = <int>[...box.cipherText, ...box.mac.bytes];
    checkSession(generation);
    final res = await _req(
      '/vault',
      token: _sessionToken,
      method: 'PUT',
      body: {
        'baseVersion': base,
        'kdfSalt': _b64UrlEncode(salt),
        'kdfParams': jsonEncode({'alg': 'PBKDF2-SHA256', 'iterations': vaultKdfIters}),
        'nonce': _b64UrlEncode(nonce),
        'ciphertext': _b64UrlEncode(combined),
      },
    );
    checkSession(generation);
    _vaultRevision++;
    if (res['version'] != nextVer) throw Exception('备份结果未确认，请刷新后核实');
    vaultVersion = nextVer;
    _verifiedHosts = jsonEncode(hosts);
    _verifiedVersion = nextVer;
    notifyListeners();
    return vaultVersion;
  }

  Future<List<Map<String, dynamic>>> history() async {
    final uid = user?['id'];
    if (uid == null) return [];
    final prefs = await SharedPreferences.getInstance();
    final rows = prefs.getStringList('meshdesk_vault_history_$uid') ?? [];
    final result = <Map<String, dynamic>>[];
    for (final row in rows) {
      try {
        result.add(jsonDecode(row) as Map<String, dynamic>);
      } catch (_) {
        // Ignore individual unreadable archives.
      }
    }
    return result;
  }

  Future<void> _archive(String uid, Map<String, dynamic> blob) async {
    final prefs = await SharedPreferences.getInstance();
    final key = 'meshdesk_vault_history_$uid';
    final saved = prefs.getStringList(key) ?? [];
    final entries = {jsonEncode(blob), ...saved}.take(3).toList();
    if (!await prefs.setStringList(key, entries)) throw Exception('保存本机回退版本失败');
  }

  Future<List<Map<String, dynamic>>> restoreVault(String passphrase) async =>
      (await readVault(passphrase)).hosts;

  Future<VaultData> readVault(String passphrase, {Map<String, dynamic>? archive}) async {
    final uid = (user?['id'] as String?) ?? '';
    if (uid.isEmpty) throw Exception('请先登录账号');
    final generation = _generation;
    final revision = _vaultRevision;
    var blob = archive;
    if (blob == null) {
      final res = await _req('/vault', token: _sessionToken);
      checkSession(generation);
      if (res['exists'] != true || res['vault'] is! Map) {
        throw Exception('云端尚无加密备份');
      }
      blob = Map<String, dynamic>.from(res['vault'] as Map);
    }
    final ver = (blob['version'] as num?)?.toInt() ?? 1;
    var iters = vaultKdfIters;
    try {
      final params = jsonDecode((blob['kdfParams'] as String?) ?? '{}');
      if (params is Map && params['iterations'] is num) {
        final v = (params['iterations'] as num).toInt();
        if (v >= 100000) iters = v;
      }
    } catch (_) {}
    final salt = _b64UrlDecode((blob['kdfSalt'] as String?) ?? '');
    final nonce = _b64UrlDecode((blob['nonce'] as String?) ?? '');
    final ctAll = _b64UrlDecode((blob['ciphertext'] as String?) ?? '');
    if (nonce.length != 12 || ctAll.length < 16) {
      throw Exception('云端密钥库格式无效');
    }
    final cipherText = ctAll.sublist(0, ctAll.length - 16);
    final mac = Mac(ctAll.sublist(ctAll.length - 16));
    final key = await _deriveVaultKey(passphrase, salt, iters);
    final aad = utf8.encode('meshdesk-vault-v1|$uid|$ver');
    final pt = await AesGcm.with256bits().decrypt(
      SecretBox(cipherText, nonce: nonce, mac: mac),
      secretKey: key,
      aad: aad,
    );
    final decoded = jsonDecode(utf8.decode(pt)) as Map<String, dynamic>;
    checkSession(generation);
    final hosts = (decoded.remove('hosts') as List).cast<Map<String, dynamic>>().toList();
    if (archive == null) {
      if (_vaultRevision != revision) throw Exception('云端备份已变更，请重试');
      _vaultRevision++;
      vaultVersion = ver;
      _verifiedHosts = jsonEncode(hosts);
      _verifiedVersion = ver;
      notifyListeners();
    }
    return (version: ver, hosts: hosts, extra: decoded, encrypted: blob);
  }
}
