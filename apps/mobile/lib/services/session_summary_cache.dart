import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/bridge_models.dart';

/// A host's complete project catalog. Chat bodies stay in the separate chat cache.
abstract final class SessionSummaryCache {
  static String _key(String deviceId) => 'meshdesk_sessions_$deviceId';

  static String _turnKey(String id) => 'meshdesk_turn_cursor_$id';

  // Store only the pairing identity, cursor and results already delivered
  // by SSE since that cursor. No message text or notification bodies.
  static ({int cursor, List<String> delivered})? readTurns(
    SharedPreferences prefs, String host, String client,
  ) {
    try {
      final raw = prefs.getString(_turnKey(host));
      if (raw == null) return null;
      final data = jsonDecode(raw) as Map<String, dynamic>;
      final age = DateTime.now().millisecondsSinceEpoch - (data['saved'] as int);
      if (data['client'] != client || age < 0 || age > const Duration(days: 1).inMilliseconds) {
        return null;
      }
      return (cursor: data['cursor'] as int, delivered: (data['delivered'] as List).whereType<String>().toList());
    } catch (_) {
      return null;
    }
  }

  static Future<void> saveTurns(
    SharedPreferences prefs, String host, String client, int cursor, Set<String> delivered,
  ) async {
    try {
      await prefs.setString(_turnKey(host), jsonEncode({
        'client': client, 'cursor': cursor, 'saved': DateTime.now().millisecondsSinceEpoch,
        'delivered': delivered.toList(),
      }));
    } catch (_) {
      // In-memory deduplication remains available without disk storage.
    }
  }

  static bool _mayRemove(String? raw, String? previousClient) {
    if (raw == null) return false;
    if (previousClient == null) return true;
    try {
      final data = jsonDecode(raw);
      return data is! Map || data['client'] == null || data['client'] == previousClient;
    } on FormatException {
      return true;
    }
  }

  static Future<void> forgetTurns(String host, {String? previousClient}) async {
    final prefs = await SharedPreferences.getInstance();
    final key = _turnKey(host);
    if (_mayRemove(prefs.getString(key), previousClient)) await prefs.remove(key);
  }

  static Future<void> forgetCatalog(String host, {String? previousClient, bool Function()? current}) async {
    final prefs = await SharedPreferences.getInstance();
    if (current?.call() == false) return;
    final key = _key(host);
    if (_mayRemove(prefs.getString(key), previousClient)) await prefs.remove(key);
    await prefs.remove('meshdesk_providers_$host');
  }

  static List<AgentSession> read(SharedPreferences prefs, String deviceId, {String? clientId, String? binding}) {
    final raw = prefs.getString(_key(deviceId));
    if (raw == null || raw.isEmpty) return const [];
    final data = jsonDecode(raw);
    if (data is Map ? data['client'] != clientId : clientId != null) return const [];
    if (data is Map && data['binding'] != null && data['binding'] != binding) return const [];
    final sessions = data is Map ? data['sessions'] : data;
    if (sessions is! List) return const [];
    return sessions
        .whereType<Map<String, dynamic>>()
        // A disk snapshot cannot establish that a host is still running.
        .map((row) => AgentSession.fromJson({...row, 'running': false}))
        .toList();
  }

  static Future<void> save(String deviceId, List<AgentSession> sessions, {
    String? clientId, String? binding, bool Function()? current,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (current?.call() == false) return;
      final key = _key(deviceId);
      final data = jsonEncode({
        'client': clientId,
        'binding': ?binding,
        'sessions': [for (final session in sessions) session.toSummaryJson()],
      });
      if (prefs.getString(key) != data) await prefs.setString(key, data);
    } catch (_) {
      // Storage errors must not prevent a live refresh.
    }
  }
}
