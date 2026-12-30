import 'package:shared_preferences/shared_preferences.dart';

import '../models/bridge_models.dart';
import '../models/remote_device.dart';
import 'task_outcome.dart';
import 'workspace_identity.dart';

/// A review belongs to one answer on one verified computer. Its evidence
/// comes from the message, never from the session's most recent task.
class TurnReview {
  const TurnReview._(this.answer, this.question, this.execution);

  final ChatMessage answer;
  final ChatMessage? question;
  final TaskOutcome execution;

  static TurnReview? find(List<ChatMessage> history, ChatMessage selected) {
    if (selected.role != 'assistant' || selected.content.trim().isEmpty) return null;
    final index = history.indexWhere(
      (m) =>
          identical(m, selected) ||
          (selected.id.isNotEmpty && m.id == selected.id && m.sameDetails(selected)),
    );
    if (index < 0) return null;
    final answer = history[index];
    final run = ChatMessage.readRunId(answer.runId);
    final unknown = TurnReview._(answer, null, TaskOutcome.unknown);
    if (run.isEmpty || answer.id.trim().isEmpty) return unknown;

    ChatMessage? prompt;
    for (var i = 0; i < history.length; i++) {
      final m = history[i];
      if (i == index) continue;
      if (m.id == answer.id) return unknown;
      if (m.runId != run) continue;
      // Pagination can omit the question. A conflicting or duplicated
      // receipt, however, must not be used for manual sign-off.
      if (m.role != 'user' || i > index || prompt != null) return unknown;
      prompt = m;
    }
    return TurnReview._(answer, prompt, TaskOutcome.parse(answer.outcome));
  }

  /// The optimistic message ID is replaced on sync. Retain an explicit
  /// local mark only for an unchanged answer from the exact successful run.
  String? acceptanceKey(RemoteDevice host, AgentSession session) {
    if (!host.hasE2ee ||
        !session.canSend ||
        session.projectAccess.isEmpty ||
        session.sendTarget.canonicalSessionId.isEmpty ||
        !isProjectDirectory(session.workdir) ||
        execution != TaskOutcome.succeeded) {
      return null;
    }
    final key = workspaceKey([sessionPinKey(pairingKey(host), session), answer.runId, answer.content]);
    return 'meshdesk_turn_review_v1_$key';
  }

  static Future<bool> accepted(String key) async =>
      (await SharedPreferences.getInstance()).getBool(key) == true;

  static Future<bool> setAccepted(String key, bool value, bool Function() current) async {
    final prefs = await SharedPreferences.getInstance();
    if (!current()) return false;
    // This is a reversible phone-local mark. No Tasks or remote writes.
    var saved = false;
    try {
      saved = await (value ? prefs.setBool(key, true) : prefs.remove(key));
      return saved;
    } finally {
      // Failed writes can still change the preferences cache.
      if (!saved) await prefs.reload();
    }
  }
}
