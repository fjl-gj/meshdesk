import 'package:flutter_test/flutter_test.dart';
import 'package:meshdesk_mobile/models/bridge_models.dart';
import 'package:meshdesk_mobile/models/remote_device.dart';
import 'package:meshdesk_mobile/services/direct_bridge_client.dart';
import 'package:meshdesk_mobile/services/session_stream_manager.dart';

void main() {
  group('SessionStreamManager', () {
    ChatMessage msg(String id, String role, String content) => ChatMessage(
          id: id,
          role: role,
          content: content,
          createdAt: DateTime(2026, 12, 3),
        );

    test('mergeTailHistory preserves optimistic messages until server flushes, then replaces without duplicates', () {
      final mgr = SessionStreamManager.instance;
      const sid = 'test_dedup_session';
      mgr.seedHistory(
        sid,
        [msg('u_1', 'user', 'hi'), msg('a_2', 'assistant', 'hello')],
        const [],
        startIndex: 0,
        totalMessages: 2,
        hasMore: false,
      );

      final st = mgr.stateOf(sid);
      st.messages.addAll([
        msg('opt_u_999', 'user', 'next'),
        msg('opt_a_999', 'assistant', 'reply'),
      ]);

      // Before server writes to disk, tail still has only old IDs: keep optimistic messages (no flicker).
      mgr.mergeTailHistory(
        sid,
        [msg('u_1', 'user', 'hi'), msg('a_2', 'assistant', 'hello')],
        const [],
        totalMessages: 2,
      );
      expect(st.messages.length, 4);

      // Once server flushes real IDs u_3 / a_4, optimistic placeholders are replaced cleanly.
      mgr.mergeTailHistory(
        sid,
        [
          msg('u_1', 'user', 'hi'),
          msg('a_2', 'assistant', 'hello'),
          msg('u_3', 'user', 'next'),
          msg('a_4', 'assistant', 'reply'),
        ],
        const [],
        totalMessages: 4,
      );
      expect(st.messages.map((m) => m.id).toList(), ['u_1', 'a_2', 'u_3', 'a_4']);
    });

    test('prependOlderHistory inserts older messages without duplicating existing IDs', () {
      final mgr = SessionStreamManager.instance;
      const sid = 'test_prepend_session';
      mgr.seedHistory(
        sid,
        [msg('u_3', 'user', 'm3'), msg('a_4', 'assistant', 'm4')],
        const [],
        startIndex: 2,
        totalMessages: 4,
        hasMore: true,
      );

      mgr.prependOlderHistory(
        sid,
        [msg('u_1', 'user', 'm1'), msg('a_2', 'assistant', 'm2'), msg('u_3', 'user', 'm3')],
        startIndex: 0,
        totalMessages: 4,
        hasMore: false,
      );

      final st = mgr.stateOf(sid);
      expect(st.messages.map((m) => m.id).toList(), ['u_1', 'a_2', 'u_3', 'a_4']);
      expect(st.startIndex, 0);
      expect(st.hasMore, isFalse);
    });

    test('enqueueOrSend queues prompts while streaming and supports remove/clear', () async {
      final mgr = SessionStreamManager.instance;
      const sid = 'test_queue_fifo_1';
      final st = mgr.stateOf(sid);
      st.streaming = true;
      st.queue.clear();

      final client = DirectBridgeClient(RemoteDevice(
        id: 'dev_test',
        name: 'Test Host',
        mode: ConnectionMode.directBridge,
        endpoint: 'http://127.0.0.1:1',
        createdAt: DateTime.now(),
      ));
      final session = AgentSession(
        id: sid,
        providerId: 'codex',
        projectName: 'demo',
        title: 'Queue Test',
        workdir: '/tmp',
        model: 'gpt-5',
        running: true,
        updatedAt: DateTime.now(),
      );

      final q1 = await mgr.enqueueOrSend(client: client, session: session, rawText: 'first queued');
      final q2 = await mgr.enqueueOrSend(client: client, session: session, rawText: 'second queued');
      expect(q1, isTrue);
      expect(q2, isTrue);
      expect(st.queue.map((e) => e.rawText).toList(), ['first queued', 'second queued']);

      mgr.removeQueued(sid, st.queue.first.id);
      expect(st.queue.map((e) => e.rawText).toList(), ['second queued']);

      mgr.clearQueue(sid);
      expect(st.queue, isEmpty);
      st.streaming = false;
    });
  });
}
