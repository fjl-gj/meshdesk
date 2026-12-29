import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:meshdesk_mobile/services/approval_center.dart';
import 'package:meshdesk_mobile/services/app_updater.dart';
import 'package:meshdesk_mobile/services/native_bridge.dart';
import 'package:meshdesk_mobile/services/direct_bridge_client.dart';
import 'package:meshdesk_mobile/services/e2ee_service.dart';
import 'package:meshdesk_mobile/services/session_stream_manager.dart';
import 'package:meshdesk_mobile/models/bridge_models.dart';
import 'package:meshdesk_mobile/models/remote_device.dart';
import 'package:cryptography/cryptography.dart';
import 'package:shared_preferences/shared_preferences.dart';

RemoteDevice host(String id) => RemoteDevice(
  id: id,
  name: 'test',
  mode: ConnectionMode.directBridge,
  endpoint: 'https://$id.example.invalid',
  createdAt: DateTime.now(),
  clientDeviceId: 'fixture',
  sharedKey: base64.encode(List.filled(32, 1)),
);

class _UploadClient extends DirectBridgeClient {
  _UploadClient() : super(host('upload'));
  final ready = Completer<String>();
  final sent = <String>[];
  final events = StreamController<BridgeStreamEvent>();

  @override
  Future<String> uploadImage({
    required String sessionId,
    required String fileName,
    required List<int> bytes,
    required String workdir,
    SessionTarget? expectedTarget,
  }) => ready.future;

  @override
  Stream<BridgeStreamEvent> streamPrompt(String sessionId, String prompt,
      {SessionTarget? expectedTarget, String? model, String? reasoningEffort}) {
    sent.add(prompt);
    return events.stream;
  }
}

void main() {
  for (final failed in [false, true]) {
    test('mixed text and images stay FIFO during upload (failed=$failed)', () async {
      final client = _UploadClient();
      final session = AgentSession.fromJson({
        'id': 'mixed-$failed',
        'projectAccess': 'chat',
        'taskControlVersion': 2,
      });
      final manager = SessionStreamManager.forDevice(client.device.id);
      final state = manager.stateOf(session.id);
      final image = PickedImage(name: 'A.png', bytes: Uint8List(1));
      final upload = manager.enqueueOrSend(
        client: client, session: session, rawText: 'A', image: image,
      );
      for (final text in ['B', 'C', 'D']) {
        expect(await manager.enqueueOrSend(
          client: client, session: session, rawText: text, image: text == 'C' ? image : null,
        ), isTrue);
      }
      expect(client.sent, isEmpty);
      expect(state.canCancel, isFalse);
      if (failed) {
        client.ready.completeError(Exception('offline'));
      } else {
        client.ready.complete('/a.png');
      }
      await upload;
      expect(state.queue.map((q) => q.rawText), [if (failed) 'A', 'B', 'C', 'D']);
      if (failed) {
        expect(state.queue.first.image, same(image));
        expect(state.queue.first.interrupted, isTrue);
        expect(client.sent, isEmpty);
      } else {
        expect(client.sent.single, contains('/a.png'));
        client.events.add(const BridgeStreamEvent(type: 'status', runId: 'run-A'));
        await Future<void>.delayed(Duration.zero);
        expect(state.canCancel, isTrue);
        expect(state.liveRunId, 'run-A');
      }
      manager.revokeSession(session.id);
      if (!failed) await client.events.close();
    });
  }

  test('a legacy stream status with a run ID cannot enable unscoped Stop', () async {
    final client = _UploadClient();
    final session = AgentSession.fromJson({'id': 'legacy-stream', 'projectAccess': 'chat'});
    final manager = SessionStreamManager.forDevice(client.device.id);
    await manager.enqueueOrSend(client: client, session: session, rawText: 'A');
    client.events.add(const BridgeStreamEvent(type: 'status', runId: 'run-A'));
    await Future<void>.delayed(Duration.zero);
    final state = manager.stateOf(session.id);
    expect(state.liveRunId, 'run-A');
    expect(state.canCancel, isFalse);
    expect(state.needsControlUpgrade, isTrue);
    manager.revokeSession(session.id);
    await client.events.close();
  });

  test('chat stops only an owned run and respects queue management flags', () async {
    final client = DirectBridgeClient(host('chat'));
    final manager = SessionStreamManager.forDevice(client.device.id);
    const id = 'alias';
    final st = manager.stateOf(id);
    var mine = false;
    var posts = 0;
    await http.runWithClient(() async {
      DirectBridgeClient.resetConnectionPool();
      final detail = await client.getSession(id);
      expect(detail.canonicalSessionId, 'canonical');
      expect(await client.cancelSession(id), isFalse);
      expect(await client.flushServerQueue(id), isFalse);
      await expectLater(client.deleteServerQueue(id), throwsArgumentError);
      expect(detail.running, isTrue);
      manager.syncDetails(detail);
      expect(detail.taskControlVersion, isNull);
      expect(st.needsControlUpgrade, isFalse);
      expect(st.combinedQueue.single.canRemove, isFalse);
      expect(st.combinedQueue.single.interrupted, isTrue);
      expect(await manager.stop(id, client: client), isFalse);
      expect(posts, 0);
      mine = true;
      final current = await client.getSession(id);
      expect(current.taskControlVersion, 2);
      manager.syncDetails(current);
      expect(st.combinedQueue.single.canRemove, isTrue);
      expect(await manager.stop(id, client: client), isTrue);
      expect(posts, 1);
    }, () => MockClient((r) async {
      if (r.method == 'GET') {
        return http.Response(jsonEncode({
          'session': {'id': id, 'projectAccess': 'chat'},
          'canonicalSessionId': 'canonical',
          if (mine) 'taskControlVersion': 2,
          'hasLiveRun': true,
          'canCancel': mine,
          'runId': 'run +1',
          'queue': [{'id': 'queued', 'canRemove': mine, 'interrupted': true}],
        }), 200);
      }
      expect(r.url.queryParameters['runId'], 'run +1');
      posts++;
      return http.Response('{"cancelled":true}', 200);
    }));
    manager.revokeSession(id);
  });

  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test('same session ids on different hosts have independent queues and history', () {
    const id = 'same-id';
    final a = SessionStreamManager.forDevice('a');
    final b = SessionStreamManager.forDevice('b');
    a
        .stateOf(id)
        .messages
        .add(ChatMessage(id: 'm', role: 'user', content: 'local only', createdAt: DateTime.now()));
    a.syncServerQueue(id, [const ServerQueuedTurn(id: 'a-task', prompt: 'demo')]);
    expect(b.stateOf(id).messages, isEmpty);
    expect(b.stateOf(id).serverQueue, isEmpty);
    b.stateOf(id).loadedOnce = true;
    SessionStreamManager.clearInactiveHistory();
    expect(b.stateOf(id).loadedOnce, isFalse);
    expect(a.stateOf(id).serverQueue.single.id, 'a-task');
  });
  test('Android intent target preserves host and session, handles legacy links', () {
    const link = SessionLink('session:42', 'office:1/电脑');
    final decoded = SessionLink.parse(link.encode())!;
    expect(decoded.deviceId, link.deviceId);
    expect(decoded.sessionId, link.sessionId);
    expect(SessionLink.parse('older')!.deviceId, isNull);
    expect(SessionLink.parse('md1:bad'), isNull);
  });
  test('approval failure keeps the item, confirmed decision removes it', () async {
    var fail = false;
    final center = ApprovalCenter.instance;
    final ready = Completer<void>();
    void listener() {
      if (!ready.isCompleted) ready.complete();
    }

    await http.runWithClient(
      () async {
        DirectBridgeClient.resetConnectionPool();
        center.addListener(listener);
        center.attachDevice(host('a'));
        await ready.future.timeout(const Duration(seconds: 5));
        center.removeListener(listener);
        center.setItemsForTest([
          PendingApproval.fromJson({'id': 'pending'}),
        ]);
        fail = true;
        expect(await center.decide('pending', approve: false), isFalse);
        await center.refresh();
        expect(center.items.single.id, 'pending');
        fail = false;
        expect(await center.decide('pending', approve: false), isTrue);
        expect(center.items, isEmpty);
        center.attachDevice(null);
      },
      () => MockClient((r) async {
        if (fail) return http.Response('{"error":"offline"}', 502);
        if (r.method == 'POST') return http.Response('{"ok":true}', 200);
        return http.Response('{"items":[]}', 200);
      }),
    );
  });
  test('switching hosts ignores late approval results from the old host', () async {
    final center = ApprovalCenter.instance;
    final ready = Completer<void>();
    final pending = Completer<http.Response>();
    final started = Completer<void>();
    void listener() {
      if (!ready.isCompleted) ready.complete();
    }

    await http.runWithClient(
      () async {
        DirectBridgeClient.resetConnectionPool();
        center.attachDevice(host('a'));
        await started.future;
        center.addListener(listener);
        center.attachDevice(host('b'));
        await ready.future.timeout(const Duration(seconds: 5));
        center.removeListener(listener);
        pending.complete(http.Response('{"items":[{"id":"a"}]}', 200));
        await Future<void>.delayed(Duration.zero);
        expect(center.items, isEmpty);
        center.attachDevice(null);
      },
      () => MockClient((r) async {
        if (r.url.host == 'a.example.invalid') {
          started.complete();
          return pending.future;
        }
        return http.Response('{"items":[]}', 200);
      }),
    );
  });
  test('an interrupted operation must not replay its POST or drop the queue', () async {
    final client = DirectBridgeClient(host('one'));
    final manager = SessionStreamManager.instance;
    const id = 'operation';
    final session = AgentSession(
      id: id,
      providerId: 'test',
      projectName: 'test',
      title: 'test',
      workdir: '/',
      model: 'test',
      running: true,
      updatedAt: DateTime.now(),
    );
    final st = manager.stateOf(id)..streaming = true;
    var messages = 0;
    var terminal = 0;
    var cancel = false;
    var queued = false;
    await http.runWithClient(
      () async {
        DirectBridgeClient.resetConnectionPool();
        await expectLater(
          manager.enqueueOrSend(client: client, session: session, rawText: 'test'),
          throwsException,
        );
        expect(messages, 1);
        expect(st.queue, isEmpty);
        final events = await client.execTerminalStream(runId: 'fake', command: 'fixture').toList();
        expect(terminal, 1);
        expect(events.last.type, 'error');
        expect(await manager.stop(id, client: client), false);
        expect(st.streaming, true);
        manager.syncServerQueue(id, [const ServerQueuedTurn(id: 'pending', prompt: 'demo', canRemove: true)]);
        await manager.clearQueue(id, client: client);
        expect(st.serverQueue, hasLength(1));
        queued = true;
        await manager.clearQueue(id, client: client);
        expect(st.serverQueue, isEmpty);
        cancel = true;
        // Even a successful endpoint must not be called without a run ID.
        expect(await manager.stop(id, client: client), false);
        st.liveRunId = 'owned';
        st.canCancel = true;
        expect(await manager.stop(id, client: client), true);
        expect(st.streaming, false);
      },
      () => MockClient((r) async {
        if (r.url.path.endsWith('/messages')) {
          messages++;
          throw http.ClientException('connection reset');
        }
        if (r.url.path.endsWith('/exec')) {
          terminal++;
          throw http.ClientException('connection reset');
        }
        if (r.method == 'DELETE' && queued) return http.Response('{"queue":[]}', 200);
        if (cancel) {
          expect(r.url.queryParameters['runId'], 'owned');
          return http.Response('{"cancelled":true}', 200);
        }
        return http.Response('{}', 502);
      }),
    );
  });
  test(
    'incomplete message stream and unavailable attachment yield transport loss',
    () => http.runWithClient(() async {
      final client = DirectBridgeClient(host('abc'));
      expect((await client.streamPrompt('id', 'fixture').toList()).single.type, 'transport_lost');
      expect((await client.attachSessionStream('id').toList()).single.type, 'transport_lost');
    }, () => MockClient((r) async => http.Response('', r.method == 'POST' ? 200 : 502))),
  );
  test('mobile requests carry the selected project, access ceiling and canonical origin', () async {
    final device = host('target');
    final session = AgentSession.fromJson({
      'id': 'alias', 'providerId': 'antigravity', 'originForm': 'cli',
      'canonicalSessionId': 'bridge-session', 'projectAccess': 'control', 'workdir': '/A',
    });
    final target = session.sendTarget;
    final requests = <String>[];
    await http.runWithClient(() async {
      DirectBridgeClient.resetConnectionPool();
      final client = DirectBridgeClient(device);
      await client.uploadImage(
        sessionId: session.id, fileName: 'test.png', bytes: [1], workdir: '/A', expectedTarget: target,
      );
      final stream = client.streamPrompt(session.id, 'test', expectedTarget: target);
      expect((await stream.toList()).single.type, 'queued');
      await client.getSessionGitDiff(session.id, ' a.txt', version: 'v1');
      await client.discardSessionGitFile(session.id, ' a.txt', expectedTarget: target, version: 'v1');
      await client.commitSessionGitChanges(session.id, expectedTarget: target,
          message: 'test', paths: [' a.txt'], versions: {' a.txt': 'v2'});
    }, () => MockClient((r) async {
      final path = r.url.path;
      if (!path.startsWith('/api/v1/sessions/alias/')) return http.Response('{}', 200);
      final aad = "${device.clientDeviceId}|${r.headers['X-MeshDesk-Ts']}|${r.method}|$path";
      final body = await E2eeService.decryptJson(
        sharedKeyB64: device.sharedKey!, envelope: jsonDecode(r.body), aad: aad,
      );
      if (path.endsWith('/diff') || path.endsWith('/discard')) {
        expect(body['path'], ' a.txt');
        expect(body['version'], 'v1');
      }
      if (path.endsWith('/commit')) {
        expect(body['paths'], [' a.txt']);
        expect(body['versions'], {' a.txt': 'v2'});
        expect(body['stageAll'], false);
      }
      if (!path.endsWith('/diff')) {
        expect(body['expectedTarget'], {
          'providerId': 'antigravity', 'originForm': 'cli', 'canonicalSessionId': 'bridge-session',
          'projectAccess': 'control', 'workdir': '/A',
        });
      }
      requests.add(path.split('/').last);
      final stream = path.endsWith('/messages');
      final reply = await E2eeService.encryptJson(
        sharedKeyB64: device.sharedKey!,
        payload: stream ? {'type': 'queued'} : {'path': '/A/test.png', 'files': []},
        aad: aad,
      );
      return http.Response(stream ? 'data: ${jsonEncode(reply)}\n\n' : jsonEncode(reply), 200);
    }));
    expect(requests, ['upload', 'messages', 'diff', 'discard', 'commit']);
  });
  test('encrypted prompt and attachment require an uninterrupted event sequence', () async {
    final device = host('stream');
    var end = 4;
    var corrupt = false;
    await http.runWithClient(() async {
      DirectBridgeClient.resetConnectionPool();
      final client = DirectBridgeClient(device);
      for (final stream in [() => client.streamPrompt('id', 'fixture'), () => client.attachSessionStream('id')]) {
        Future<List<String>> types() => stream().map((e) => e.type).toList();
        corrupt = false;
        end = 4;
        expect(await types(), ['delta', 'done']);
        end = 5;
        expect(await types(), ['delta', 'transport_lost']);
        end = 0;
        expect(await types(), ['delta', 'transport_lost']);
        end = 4;
        corrupt = true;
        expect(await types(), ['transport_lost']);
      }
    }, () => MockClient((r) async {
      final h = r.headers;
      final aad = "${h['X-MeshDesk-Device']}|${h['X-MeshDesk-Ts']}|${r.method}|${r.url.path}";
      Future<String> frame(Map<String, dynamic> payload) async {
        final envelope = await E2eeService.encryptJson(
          sharedKeyB64: device.sharedKey!, payload: payload, aad: aad,
        );
        return 'data: ${jsonEncode(envelope)}\n\n';
      }
      final first = await frame({'type': 'delta', 'seq': 1, 'through': 3, 'text': 'ABC'});
      final last = await frame({'type': 'done', if (end > 0) 'seq': end});
      return http.Response((corrupt ? 'data: invalid\n\n' : first) + last, 200);
    }));
  });
  test('download switches source, validates ranges and resumes interrupted transfer', () async {
    final cache = await Directory.systemTemp.createTemp('meshdesk-updater-test-');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('com.meshdesk.app/device_info');
    messenger.setMockMethodCallHandler(
      channel,
      (m) async => m.method == 'getCacheDir' ? cache.path : null,
    );
    addTearDown(() async {
      messenger.setMockMethodCallHandler(channel, null);
      await cache.delete(recursive: true);
    });
    final bytes = utf8.encode('test payload');
    final hash = (await Sha256().hash(bytes)).bytes
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    const origin = 'https://github.com/fjl-gj/meshdesk/releases/download/v2/app.apk';
    final info = AppReleaseInfo(
      tagName: 'v2',
      mobileVersion: '2.0.0',
      bridgeVersion: '',
      relayVersion: '',
      notes: '',
      apkUrl: 'https://mirror.invalid/$origin',
      hasUpdate: true,
      expectedSize: bytes.length,
      expectedSha256: hash,
    );
    int attempts = 0;
    final urls = <String>[];
    final ranges = <String?>[];
    await http.runWithClient(
      () async {
        final path = await AppUpdater.downloadApk(info, onProgress: (_, _) {});
        expect(await File(path).readAsBytes(), bytes);
        expect(urls, [info.apkUrl, origin, origin]);
        expect(ranges, [null, 'bytes=4-', null]);
      },
      () => MockClient((r) async {
        urls.add(r.url.toString());
        ranges.add(r.headers['Range']);
        attempts++;
        if (attempts == 1) return http.Response.bytes(bytes.sublist(0, 4), 200);
        if (attempts == 2) {
          return http.Response.bytes(
            bytes.sublist(1),
            206,
            headers: {'content-range': 'bytes 1-11/12'},
          );
        }
        return http.Response.bytes(bytes, 200);
      }),
    );
  });
}
