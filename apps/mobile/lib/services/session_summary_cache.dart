import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/bridge_models.dart';

/// A host's complete project catalog. Chat bodies stay in the separate chat cache.
abstract final class SessionSummaryCache {
  static String _key(String deviceId) => 'meshdesk_sessions_$deviceId';

  static List<AgentSession> read(SharedPreferences prefs, String deviceId) {
    final raw = prefs.getString(_key(deviceId));
    if (raw == null || raw.isEmpty) return const [];
    return (jsonDecode(raw) as List<dynamic>)
        .whereType<Map<String, dynamic>>()
        .map(AgentSession.fromJson)
        .toList();
  }

  static Future<void> save(String deviceId, List<AgentSession> sessions) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final key = _key(deviceId);
      final data = jsonEncode([for (final session in sessions) session.toSummaryJson()]);
      if (prefs.getString(key) != data) await prefs.setString(key, data);
    } catch (_) {
      // Storage errors must not prevent a live refresh.
    }
  }
}
