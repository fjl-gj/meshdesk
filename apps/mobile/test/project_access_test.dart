import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshdesk_mobile/models/bridge_models.dart';
import 'package:meshdesk_mobile/models/remote_device.dart';
import 'package:meshdesk_mobile/services/direct_bridge_client.dart';
import 'package:meshdesk_mobile/services/native_bridge.dart';
import 'package:meshdesk_mobile/services/session_stream_manager.dart';

class _DelayedUpload extends DirectBridgeClient {
  _DelayedUpload() : super(RemoteDevice(
    id: 'fixture-upload',
    name: 'Test',
    mode: ConnectionMode.directBridge,
    endpoint: 'https://example.invalid',
    createdAt: DateTime.utc(2026),
  ));

  final upload = Completer<String>();
  int sends = 0;

  @override
  Future<String> uploadImage({
    required String sessionId,
    required String fileName,
    required List<int> bytes,
    required String workdir,
    SessionTarget? expectedTarget,
  }) => upload.future;

  @override
  Stream<BridgeStreamEvent> streamPrompt(
    String sessionId,
    String prompt, {
    SessionTarget? expectedTarget,
    String? model,
    String? reasoningEffort,
  }) {
    sends++;
    return const Stream.empty();
  }
}

class _DelayedHistory extends _DelayedUpload {
  final requested = Completer<void>();
  final response = Completer<AgentSession>();

  @override
  Stream<BridgeStreamEvent> attachSessionStream(String sessionId) =>
      Stream.value(const BridgeStreamEvent(type: 'idle'));

  @override
  Future<AgentSession> getSession(String id, {int? limit, int? before}) {
    requested.complete();
    return response.future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final change in ['revoke', 'release', 'regrant', 'revoked-error']) {
    test('discard late history and callbacks after $change', () async {
      final client = _DelayedHistory();
      final host = client.device.id;
      final manager = SessionStreamManager.forDevice(host);
      addTearDown(() => SessionStreamManager.release(host));
      final session = AgentSession.fromJson({
        'id': 'old', 'providerId': 'codex', 'workdir': '/a',
        'projectAccess': 'chat',
      });
      var calls = 0;
      final st = manager.stateOf(session.id);
      manager.attachLiveStream(client: client, session: session,
          recoverAttempt: 1, onSettled: () { calls++; });
      await client.requested.future.timeout(const Duration(seconds: 3));
      if (change == 'release') {
        SessionStreamManager.release(host);
      } else {
        manager.revokeSession(session.id);
      }
      if (change == 'regrant') {
        manager.syncServerQueue(session.id,
            [const ServerQueuedTurn(id: 'new', prompt: 'fresh', source: 'mobile')]);
      }
      if (change == 'revoked-error') {
        client.response.completeError(StateError('late'));
      } else {
        client.response.complete(AgentSession.fromJson({
          'id': 'old', 'providerId': 'codex', 'workdir': '/a',
          'projectAccess': 'chat',
          'messages': [{'role': 'assistant', 'content': 'stale'}],
          'queue': [{'id': 'stale', 'prompt': 'old'}],
        }));
      }
      await Future<void>.delayed(Duration.zero);
      expect(st.loadedOnce, isFalse);
      expect(st.messages, isEmpty);
      expect(st.artifacts, isEmpty);
      expect(st.serverQueue.map((e) => e.id), change == 'regrant' ? ['new'] : <String>[]);
      expect(st.statusHint, isNull);
      expect(calls, 0);
    });
  }

  test('permission loss while uploading never posts a follow-up prompt', () async {
    final client = _DelayedUpload();
    final manager = SessionStreamManager.forDevice(client.device.id);
    addTearDown(() => SessionStreamManager.release(client.device.id));
    final session = AgentSession.fromJson({
      'id': 'pending',
      'providerId': 'codex',
      'workdir': '/project',
      'projectAccess': 'control',
    });
    final pending = manager.sendPrompt(
      client: client,
      session: session,
      rawText: 'should not be sent',
      image: PickedImage(name: 'fixture.png', bytes: Uint8List(8)),
    );
    expect(manager.stateOf('pending').streaming, isTrue);
    manager.revokeSession('pending');
    client.upload.complete('/project/fixture.png');
    await pending;
    expect(client.sends, 0);
    expect(manager.stateOf('pending').messages, isEmpty);
    expect(manager.stateOf('pending').streaming, isFalse);
  });

  test('session permissions survive cached summaries and reject unknown levels', () {
    for (final pair in {
      'control': (true, true, true),
      'chat': (true, true, false),
      'view': (true, false, false),
      'hidden': (false, false, false),
      'locked': (false, false, false),
      'unknown': (false, false, false),
      '': (true, true, true),
    }.entries) {
      final s = AgentSession.fromJson({
        'id': 'example',
        'projectAccess': pair.key,
        'title': 'example',
      });
      final restored = AgentSession.fromJson(s.toSummaryJson());
      expect((restored.canView, restored.canSend, restored.canControl), pair.value);
    }
  });

  test('Telegram queue labels preserve the original prompt and device', () {
    final a = SessionStreamManager.forDevice('tg-device-a');
    final b = SessionStreamManager.forDevice('tg-device-b');
    const task = ServerQueuedTurn(id: 'tg-task', prompt: 'hello', source: 'telegram');
    a.syncServerQueue('session', [task]);
    expect(a.stateOf('session').combinedQueue.single.rawText, '[Telegram] hello');
    expect(b.stateOf('session').combinedQueue, isEmpty);
    expect(task.prompt, 'hello');
  });

  test('revocation clears only the selected session and host', () {
    final a = SessionStreamManager.forDevice('fixture-a');
    final b = SessionStreamManager.forDevice('fixture-b');
    for (final st in [a.stateOf('one'), a.stateOf('two'), b.stateOf('one')]) {
      st.loadedOnce = true;
      st.serverQueue.add(const ServerQueuedTurn(id: 'fixture', prompt: 'text'));
    }
    a.revokeSession('one');
    expect(a.stateOf('one').loadedOnce, isFalse);
    expect(a.stateOf('one').combinedQueue, isEmpty);
    expect(a.stateOf('two').combinedQueue, hasLength(1));
    expect(b.stateOf('one').combinedQueue, hasLength(1));
  });
}
