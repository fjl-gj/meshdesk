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

void main() {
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
        manager.syncServerQueue(id, [const ServerQueuedTurn(id: 'pending', prompt: 'demo')]);
        await manager.clearQueue(id, client: client);
        expect(st.serverQueue, hasLength(1));
        queued = true;
        await manager.clearQueue(id, client: client);
        expect(st.serverQueue, isEmpty);
        cancel = true;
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
        if (cancel) return http.Response('{"cancelled":true}', 200);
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
