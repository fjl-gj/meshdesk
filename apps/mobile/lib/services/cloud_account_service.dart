import 'dart:convert';
import 'dart:math';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

class CloudAccountService extends ChangeNotifier {
  CloudAccountService._();
  static final CloudAccountService instance = CloudAccountService._();

  static const _kTokenKey = 'meshdesk_cloud_session_token_v1';
  static const _kApiBase = 'https://account.meshdeskai.com/account-api';
  static const int vaultKdfIters = 210000;

  bool _loaded = false;
  bool loading = false;
  String? _sessionToken;
  Map<String, dynamic>? user;
  List<Map<String, dynamic>> tokens = const [];
  int vaultVersion = 0;
  String relayUrl = 'https://relay.meshdeskai.com';

  bool get isLoggedIn => _sessionToken != null && user != null;

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    final prefs = await SharedPreferences.getInstance();
    _sessionToken = prefs.getString(_kTokenKey);
    if (_sessionToken != null && _sessionToken!.isNotEmpty) {
      await refresh();
    }
  }

  Future<Map<String, dynamic>> _req(
    String path, {
    String method = 'GET',
    Map<String, dynamic>? body,
  }) async {
    final uri = Uri.parse('$_kApiBase$path');
    final headers = <String, String>{
      'Accept': 'application/json',
      if (body != null) 'Content-Type': 'application/json',
      if (_sessionToken != null && _sessionToken!.isNotEmpty)
        'Authorization': 'Bearer $_sessionToken',
    };
    final client = http.Client();
    try {
      final req = http.Request(method, uri)..headers.addAll(headers);
      if (body != null) req.body = jsonEncode(body);
      final streamed =
          await client.send(req).timeout(const Duration(seconds: 12));
      final resp = await http.Response.fromStream(streamed);
      final data = resp.body.isNotEmpty
          ? (jsonDecode(resp.body) as Map<String, dynamic>? ?? {})
          : <String, dynamic>{};
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw Exception(
          (data['error'] as String?) ?? '请求失败 (${resp.statusCode})',
        );
      }
      return data;
    } finally {
      client.close();
    }
  }

  Future<void> _saveToken(String? tok) async {
    _sessionToken = (tok != null && tok.isNotEmpty) ? tok : null;
    final prefs = await SharedPreferences.getInstance();
    if (_sessionToken == null) {
      await prefs.remove(_kTokenKey);
    } else {
      await prefs.setString(_kTokenKey, _sessionToken!);
    }
  }

  Future<void> refresh() async {
    if (_sessionToken == null || _sessionToken!.isEmpty) {
      user = null;
      tokens = const [];
      vaultVersion = 0;
      notifyListeners();
      return;
    }
    loading = true;
    notifyListeners();
    try {
      final me = await _req('/auth/me');
      if (me['authenticated'] == true && me['user'] is Map<String, dynamic>) {
        user = Map<String, dynamic>.from(me['user'] as Map);
        vaultVersion = (me['vaultVersion'] as num?)?.toInt() ?? 0;
        final tRes = await _req('/tokens');
        relayUrl = (tRes['relayUrl'] as String?) ?? relayUrl;
        final rawToks = tRes['tokens'] as List<dynamic>? ?? const [];
        tokens = rawToks
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
      } else {
        await _saveToken(null);
        user = null;
        tokens = const [];
        vaultVersion = 0;
      }
    } catch (_) {
      // Keep cached session if offline
    } finally {
      loading = false;
      notifyListeners();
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
    await _finishAuth(res);
  }

  Future<void> register(String email, String code, String password) async {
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
    await _finishAuth(res);
  }

  Future<void> resetPassword(String email, String code, String password) async {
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
    await _finishAuth(res);
  }

  Future<void> _finishAuth(Map<String, dynamic> res) async {
    final tok = (res['sessionToken'] as String?)?.trim() ?? '';
    if (tok.isEmpty) throw Exception('账号服务未返回会话令牌');
    await _saveToken(tok);
    await refresh();
  }

  Future<Map<String, dynamic>> redeemCode(String code) async {
    final res = await _req(
      '/tokens/redeem',
      method: 'POST',
      body: {'code': code.trim()},
    );
    await refresh();
    return res;
  }

  Future<void> logout() async {
    try {
      if (_sessionToken != null) {
        await _req('/auth/logout', method: 'POST', body: const {});
      }
    } catch (_) {}
    await _saveToken(null);
    user = null;
    tokens = const [];
    vaultVersion = 0;
    notifyListeners();
  }

  static String _b64UrlEncode(List<int> bytes) =>
      base64Url.encode(bytes).replaceAll('=', '');

  static Uint8List _b64UrlDecode(String input) {
    final norm = base64Url.normalize(input.trim());
    return Uint8List.fromList(base64Url.decode(norm));
  }

  static Future<SecretKey> _deriveVaultKey(
    String passphrase,
    List<int> salt,
    int iterations,
  ) {
    final kdf = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: iterations,
      bits: 256,
    );
    return kdf.deriveKeyFromPassword(password: passphrase, nonce: salt);
  }

  static List<int> _randBytes(int len) {
    final rng = Random.secure();
    return List<int>.generate(len, (_) => rng.nextInt(256));
  }

  Future<int> uploadVault(
    String passphrase,
    List<Map<String, dynamic>> hosts,
  ) async {
    final uid = (user?['id'] as String?) ?? '';
    if (uid.isEmpty) throw Exception('请先登录账号');
    if (passphrase.length < 8) throw Exception('同步口令至少需要 8 位字符');
    final nextVer = vaultVersion + 1;
    final salt = _randBytes(16);
    final nonce = _randBytes(12);
    final key = await _deriveVaultKey(passphrase, salt, vaultKdfIters);
    final aad = utf8.encode('meshdesk-vault-v1|$uid|$nextVer');
    final pt = utf8.encode(jsonEncode({'hosts': hosts}));
    final box = await AesGcm.with256bits().encrypt(
      pt,
      secretKey: key,
      nonce: nonce,
      aad: aad,
    );
    final combined = <int>[...box.cipherText, ...box.mac.bytes];
    final res = await _req(
      '/vault',
      method: 'PUT',
      body: {
        'baseVersion': vaultVersion,
        'kdfSalt': _b64UrlEncode(salt),
        'kdfParams': jsonEncode({
          'alg': 'PBKDF2-SHA256',
          'iterations': vaultKdfIters,
        }),
        'nonce': _b64UrlEncode(nonce),
        'ciphertext': _b64UrlEncode(combined),
      },
    );
    vaultVersion = (res['version'] as num?)?.toInt() ?? nextVer;
    notifyListeners();
    return vaultVersion;
  }

  Future<List<Map<String, dynamic>>> restoreVault(String passphrase) async {
    final uid = (user?['id'] as String?) ?? '';
    if (uid.isEmpty) throw Exception('请先登录账号');
    final res = await _req('/vault');
    if (res['exists'] != true || res['vault'] is! Map) {
      throw Exception('云端尚无加密备份');
    }
    final blob = Map<String, dynamic>.from(res['vault'] as Map);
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
    vaultVersion = ver;
    notifyListeners();
    final rawHosts = decoded['hosts'] as List<dynamic>? ?? const [];
    return rawHosts
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }
}
