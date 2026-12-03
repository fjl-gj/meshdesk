import 'dart:convert';
import 'dart:math';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/ssh_host.dart';
import 'e2ee_service.dart';

/// Persists user SSH host profiles locally using AES-256-GCM encryption so
/// passwords and private keys are never stored in plain JSON.
class SshHostRepository extends ChangeNotifier {
  SshHostRepository._();

  static final SshHostRepository instance = SshHostRepository._();

  static const _kDataKey = 'meshdesk_ssh_hosts_enc_v1';
  static const _kVaultKey = 'meshdesk_ssh_vault_key_v1';
  static const _kAad = 'meshdesk_ssh_vault_v1';

  List<SshHostProfile> _hosts = [];
  bool _loaded = false;
  int _seq = 0;

  List<SshHostProfile> get hosts => List.unmodifiable(_hosts);

  Future<String> _ensureVaultKey(SharedPreferences prefs) async {
    var k = prefs.getString(_kVaultKey);
    if (k != null && k.isNotEmpty) return k;
    final rng = Random.secure();
    final bytes = List<int>.generate(32, (_) => rng.nextInt(256));
    k = base64Encode(bytes);
    await prefs.setString(_kVaultKey, k);
    return k;
  }

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_kDataKey);
      if (raw == null || raw.isEmpty) return;
      final key = await _ensureVaultKey(prefs);
      final env = jsonDecode(raw) as Map<String, dynamic>;
      final plain = await E2eeService.decryptJson(
        sharedKeyB64: key,
        envelope: env,
        aad: _kAad,
      );
      _hosts = ((plain['items'] as List<dynamic>?) ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(SshHostProfile.fromJson)
          .where((h) => h.host.trim().isNotEmpty)
          .toList();
      notifyListeners();
    } catch (_) {}
  }

  Future<void> _save() async {
    final prefs = await SharedPreferences.getInstance();
    final key = await _ensureVaultKey(prefs);
    final env = await E2eeService.encryptJson(
      sharedKeyB64: key,
      payload: {'items': _hosts.map((e) => e.toJson()).toList()},
      aad: _kAad,
    );
    await prefs.setString(_kDataKey, jsonEncode(env));
  }

  Future<SshHostProfile> upsert(SshHostProfile profile) async {
    final id = profile.id.isEmpty
        ? 'ssh_${DateTime.now().millisecondsSinceEpoch}_${++_seq}'
        : profile.id;
    final item = SshHostProfile(
      id: id,
      name: profile.name.trim().isEmpty ? profile.host.trim() : profile.name.trim(),
      host: profile.host.trim(),
      port: profile.port <= 0 ? 22 : profile.port,
      username: profile.username.trim().isEmpty ? 'root' : profile.username.trim(),
      authType: profile.authType,
      secret: profile.secret,
      passphrase: profile.passphrase,
      note: profile.note.trim(),
    );
    final idx = _hosts.indexWhere((e) => e.id == id);
    if (idx >= 0) {
      _hosts[idx] = item;
    } else {
      _hosts = [..._hosts, item];
    }
    notifyListeners();
    await _save();
    return item;
  }

  Future<void> remove(String id) async {
    _hosts = _hosts.where((e) => e.id != id).toList();
    notifyListeners();
    await _save();
  }

  @visibleForTesting
  void resetForTest() {
    _loaded = false;
    _hosts = [];
  }
}
