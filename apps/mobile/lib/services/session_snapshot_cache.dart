import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/bridge_models.dart';

class SessionSnapshot {
  const SessionSnapshot({
    required this.messages,
    required this.startIndex,
    required this.totalMessages,
    required this.hasMore,
  });

  final List<ChatMessage> messages;
  final int startIndex;
  final int totalMessages;
  final bool hasMore;
}

/// Lightweight bounded LRU disk cache (max 12 sessions, 25 messages each)
/// so reopening any recent chat renders immediately (0ms) before network sync.
class SessionSnapshotCache {
  SessionSnapshotCache._();
  static final SessionSnapshotCache instance = SessionSnapshotCache._();

  static const _indexKey = 'meshdesk_chat_snap_index_v1';
  static const _prefix = 'meshdesk_chat_snap_v1_';
  static const int _maxSessions = 24;
  static const int _maxMessages = 40;
  static const int _maxContentChars = 8000;

  static String _safeTrim(String raw, int maxRunes) {
    final runes = raw.runes;
    if (runes.length <= maxRunes) return raw;
    return String.fromCharCodes(runes.take(maxRunes));
  }

  Future<SessionSnapshot?> load(String sessionId) async {
    if (sessionId.trim().isEmpty) return null;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('$_prefix$sessionId');
      if (raw == null || raw.isEmpty) return null;
      final map = jsonDecode(raw) as Map<String, dynamic>;
      final rawMsgs = (map['messages'] as List<dynamic>?) ?? const [];
      final msgs = rawMsgs
          .whereType<Map<String, dynamic>>()
          .map(ChatMessage.fromJson)
          .toList();
      if (msgs.isEmpty) return null;
      return SessionSnapshot(
        messages: msgs,
        startIndex: (map['startIndex'] as num?)?.toInt() ?? 0,
        totalMessages: (map['totalMessages'] as num?)?.toInt() ?? msgs.length,
        hasMore: map['hasMore'] == true,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> save(
    String sessionId,
    List<ChatMessage> messages, {
    required int startIndex,
    required int totalMessages,
    required bool hasMore,
  }) async {
    if (sessionId.trim().isEmpty || messages.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final tail = messages.length > _maxMessages
          ? messages.sublist(messages.length - _maxMessages)
          : messages;
      final trimmedStart = startIndex + (messages.length - tail.length);
      final encoded = jsonEncode({
        'startIndex': trimmedStart,
        'totalMessages': totalMessages,
        'hasMore': hasMore || trimmedStart > 0,
        'messages': [
          for (final m in tail)
            {
              'id': m.id,
              'role': m.role,
              'content': _safeTrim(m.content, _maxContentChars),
              if (m.runId.isNotEmpty && m.content.runes.length <= _maxContentChars) ...{
                'runId': m.runId,
                if (m.outcome.isNotEmpty) 'outcome': m.outcome,
              },
              if (m.thought.isNotEmpty)
                'thought': _safeTrim(m.thought, 2000),
              if (m.toolSteps.isNotEmpty)
                'toolSteps': [for (final s in m.toolSteps) s.toJson()],
              'createdAt': m.createdAt.toUtc().toIso8601String(),
            },
        ],
      });
      await prefs.setString('$_prefix$sessionId', encoded);

      final idx = List<String>.from(prefs.getStringList(_indexKey) ?? const []);
      idx.remove(sessionId);
      idx.insert(0, sessionId);
      while (idx.length > _maxSessions) {
        final evicted = idx.removeLast();
        await prefs.remove('$_prefix$evicted');
      }
      await prefs.setStringList(_indexKey, idx);
    } catch (_) {}
  }
}
