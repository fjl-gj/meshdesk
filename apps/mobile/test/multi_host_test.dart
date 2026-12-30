import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:meshdesk_mobile/app_theme.dart';
import 'package:meshdesk_mobile/models/bridge_models.dart';
import 'package:meshdesk_mobile/models/remote_device.dart';
import 'package:meshdesk_mobile/screens/all_hosts_workspace.dart';
import 'package:meshdesk_mobile/screens/sessions_hub_screen.dart';
import 'package:meshdesk_mobile/services/app_preferences.dart';
import 'package:meshdesk_mobile/services/approval_center.dart';
import 'package:meshdesk_mobile/services/bridge_event_bus.dart';
import 'package:meshdesk_mobile/services/device_repository.dart';
import 'package:meshdesk_mobile/services/direct_bridge_client.dart';
import 'package:meshdesk_mobile/services/dock_alert_center.dart';
import 'package:meshdesk_mobile/services/e2ee_service.dart';
import 'package:meshdesk_mobile/services/endpoint_router.dart';
import 'package:meshdesk_mobile/services/link_parser.dart';
import 'package:meshdesk_mobile/services/native_bridge.dart';
import 'package:meshdesk_mobile/services/session_stream_manager.dart';
import 'package:meshdesk_mobile/services/session_summary_cache.dart';
import 'package:meshdesk_mobile/services/session_watch_service.dart';
import 'package:meshdesk_mobile/services/workspace_prefs.dart';
import 'package:meshdesk_mobile/widgets/approval_banner.dart';
import 'package:meshdesk_mobile/widgets/session_row_tile.dart';

RemoteDevice host(String id) => RemoteDevice(
  id: id,
  name: 'PC $id',
  mode: ConnectionMode.directBridge,
  endpoint: 'https://$id.example.invalid',
  clientDeviceId: 'phone-$id',
  sharedKey: base64Url.encode(List.filled(32, id.codeUnitAt(0))),
  createdAt: DateTime.utc(2026),
);
http.Response unavailable() => http.Response(jsonEncode({'error': "bridge node 'test' is offline"}), 502);
AgentSession task(String pc, {bool running = false, String key = ''}) => AgentSession(
  id: 'same',
  providerId: 'codex',
  title: 'task-$pc',
  projectName: 'work',
  projectKey: key,
  workdir: '/repo/work',
  running: running,
  updatedAt: DateTime.utc(2026),
);

class _StreamClient extends DirectBridgeClient {
  _StreamClient(super.device);
  final stream = StreamController<BridgeStreamEvent>();

  @override
  Stream<BridgeStreamEvent> attachSessionStream(String sessionId) => stream.stream;

  @override
  Stream<BridgeStreamEvent> streamPrompt(
    String sessionId,
    String prompt, {
    SessionTarget? expectedTarget,
    String? model,
    String? reasoningEffort,
  }) => stream.stream;
}

class _HangingProbes extends http.BaseClient {
  final pending = <String>{};
  final cancelled = <String>{};

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final path = request.url.path;
    if (path == '/health' || path == '/api/v1/sessions') {
      pending.add(path);
      await (request as http.AbortableRequest).abortTrigger!;
      cancelled.add(path);
      throw http.RequestAbortedException(request.url);
    }
    return http.StreamedResponse(Stream.value(utf8.encode('{"items":[]}')), 200);
  }
}

class _EventClient extends http.BaseClient {
  final events = StreamController<List<int>>();
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async =>
      http.StreamedResponse(events.stream, 200);

  @override
  void close() {
    if (events.isClosed) return;
    events.addError(http.ClientException('Connection closed while receiving data'));
    unawaited(events.close());
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final watch = SessionWatchService.instance;
  final alerts = DockAlertCenter.instance;
  const channel = MethodChannel('com.meshdesk.app/device_info');
  final calls = <MethodCall>[];
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await WorkspacePrefs.instance.ensureLoaded();
    calls.clear();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
  });
  tearDown(() {
    watch.watchDevices(const []);
    watch.didChangeAppLifecycleState(AppLifecycleState.resumed);
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    DirectBridgeClient.resetConnectionPool();
  });

  test('stable Bridge identity handles a changed address and reused private IP', () async {
    final repo = DeviceRepository();
    await repo.load();
    Future<RemoteDevice> pair(String pub, String ip) => repo.addOrUpdateFromParsed(
      LinkParser.parse('meshdesk-pair://$ip:7890?code=test&pub=$pub&tls=0')!,
      sharedKey: 'shared-$pub',
      clientDeviceId: 'client-$pub',
    );
    final one = await pair('one', '192.168.1.2');
    final two = await pair('two', '192.168.1.2');
    expect(repo.displayDevices.map((d) => d.name).toSet(), hasLength(2));
    expect(repo.devices.map((d) => d.name).toSet(), {'192.168.1.2'});
    expect(repo.exportVaultHosts().map((d) => d['name']).toSet(), {'192.168.1.2'});
    expect(one.id, isNot(two.id));
    final again = await pair('one', '192.168.1.3');
    expect(one.id, again.id);
    expect(repo.devices, hasLength(2));
    expect(repo.devices.firstWhere((e) => e.id == two.id).sharedKey, 'shared-two');
  });

  test('an approval without a session still targets its own PC', () async {
    await NativeBridge.notifyTask('review', 'test', deviceId: 'office', sessionId: '');
    final call = calls.singleWhere((c) => c.method == 'showNotification');
    final link = SessionLink.parse(call.arguments['sessionId'])!;
    expect(link.deviceId, 'office');
    expect(link.sessionId, isEmpty);
  });

  test('only encrypted health identifies old pairs and each decision uses its PC key', () async {
    final devices = [host('a'), host('b')];
    final decided = <String>[];
    var plaintext = true;
    await http.runWithClient(
      () async {
        for (final d in devices) {
          final client = DirectBridgeClient(d);
          plaintext = true;
          expect((await client.checkHealth()).hostId, isNull);
          plaintext = false;
          expect((await client.checkHealth()).hostId, 'public-${d.id}');
          expect(await client.decideApproval('duplicate', approve: d.id == 'a'), isTrue);
        }
        expect(decided, ['a:approve', 'b:reject']);
      },
      () => MockClient((r) async {
        final pc = devices.singleWhere((d) => r.url.host == Uri.parse(d.endpoint).host);
        final path = r.url.path;
        if (path != '/health' && path != '/api/v1/approvals/duplicate/decide') {
          return http.Response('{}', 200);
        }
        final aad = '${pc.clientDeviceId}|${r.headers['X-MeshDesk-Ts']}|${r.method}|$path';
        final payload = <String, dynamic>{'ok': true, 'e2ee': true, 'hostId': 'public-${pc.id}'};
        if (plaintext) return http.Response(jsonEncode(payload), 200);
        if (r.method == 'POST') {
          final body = await E2eeService.decryptJson(
            sharedKeyB64: pc.sharedKey!,
            envelope: jsonDecode(r.body),
            aad: aad,
          );
          decided.add('${pc.id}:${body['decision']}');
        }
        final response = await E2eeService.encryptJson(
          sharedKeyB64: pc.sharedKey!,
          payload: payload,
          aad: aad,
        );
        return http.Response(jsonEncode(response), 200);
      }),
    );
  });

  test('only a matching git origin joins projects on two PCs', () {
    expect(
      HostedSession(host('a'), task('a')).project,
      isNot(HostedSession(host('b'), task('b')).project),
    );
    expect(
      HostedSession(host('a'), task('a', key: 'origin')).project,
      HostedSession(host('b'), task('b', key: 'origin')).project,
    );
  });

  test('pins, watch sync and hide are host scoped even with identical session IDs', () async {
    final a = WorkspacePrefs.instance.forDevice('alpha');
    final b = WorkspacePrefs.instance.forDevice('beta');
    await a.togglePinSession('same');
    await a.mergeWatchedFromSync(['same']);
    expect(a.watchedSessions, {'same'});
    expect(b.watchedSessions, isEmpty);
    expect(b.pinnedSessions, isEmpty);
    await b.hideSession('same');
    expect(a.isSessionHidden('same'), isFalse);
    expect(b.isSessionHidden('same'), isTrue);
    await b.restoreAllHidden();
    expect(b.hiddenSessions, isEmpty);
  });

  test('approval notifications follow confirmed decisions, refresh and host removal', () async {
    final center = ApprovalCenter.forDevice('notify');
    addTearDown(() => ApprovalCenter.release('notify'));
    final expires = DateTime.now().toUtc().add(const Duration(minutes: 3));
    var pending = ['one', 'two'];
    var success = false;
    final snapshots = calls.where((c) => c.method == 'syncApprovalNotifications');
    await http.runWithClient(() async {
      center.attachDevice(host('notify'));
      for (var i = 0; i < 100 && center.items.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      final posted = calls.where((c) => c.method == 'showNotification');
      expect(posted.map((c) => c.arguments['approvalId']), ['one', 'two']);
      expect(posted.first.arguments['expiresAt'], expires.millisecondsSinceEpoch);
      expect(snapshots.single.arguments['pending'], pending);
      calls.clear();
      expect(await center.decide('one', approve: true), isFalse);
      await center.refresh();
      expect(snapshots, isEmpty, reason: 'failed decisions and polls must keep existing alerts');
      success = true;
      expect(await center.decide('one', approve: true), isTrue);
      expect(snapshots.single.arguments['deviceId'], 'notify');
      expect(snapshots.single.arguments['pending'], ['two']);
      pending = [];
      await center.refresh();
      expect(snapshots.last.arguments['pending'], isEmpty);
      expect(posted, isEmpty);
      calls.clear();
      center.attachDevice(null);
      expect(snapshots.single.arguments['pending'], isEmpty);
    }, () => MockClient((r) async {
      if (r.method == 'POST') return http.Response(jsonEncode({'ok': success}), 200);
      if (!success && center.items.isNotEmpty) return http.Response('{}', 503);
      return http.Response(jsonEncode({
        'items': [
          for (final id in pending)
            {'id': id, 'sessionId': 'same', 'expiresAt': expires.toIso8601String()},
        ],
      }), 200);
    }));
  });

  test('two active PCs, independent decisions, notifications and offline state', () async {
    final machines = [host('a'), host('b')];
    final running = {'a': true, 'b': true};
    final approvals = {'a', 'b'};
    final decisions = <String>[];
    bool offline = false;
    final notifications = <SessionLink>[];
    http.Client mock() => MockClient((r) async {
      final id = r.url.host.split('.').first;
      final path = r.url.path;
      http.Response ok(Object data) => http.Response(jsonEncode(data), 200);
      if (path == '/health') {
        return id == 'a' && offline
            ? unavailable()
            : ok({'e2ee': true, 'deviceName': id});
      }
      if (path == '/api/v1/events') return http.Response('', 404);
      if (path == '/api/v1/sessions') {
        return ok({
          'sessions': [task(id, running: running[id]!).toSummaryJson()],
        });
      }
      if (path == '/api/v1/approvals') {
        return ok({
          'items': [
            if (approvals.contains(id))
              {'id': 'same-approval', 'sessionId': 'same', 'title': 'Review $id', 'reason': 'test'},
          ],
        });
      }
      if (path == '/api/v1/approvals/same-approval/decide') {
        decisions.add(id);
        approvals.remove(id);
        return ok({'ok': true});
      }
      return ok({});
    });
    await http.runWithClient(() async {
      watch.watchDevices(machines);
      await watch.pollNow();
      expect(alerts.runningSessionCount, 2);
      for (final id in ['a', 'b']) {
        expect(watch.sessionsOf(id)!.single.title, 'task-$id');
        expect(ApprovalCenter.forDevice(id).items.single.id, 'same-approval');
      }
      expect(calls.where((c) => c.method == 'showNotification').map((c) => c.arguments['deviceId']),
          unorderedEquals(['a', 'b']));
      calls.clear();
      expect(await ApprovalCenter.forDevice('b').decide('same-approval', approve: false), isTrue);
      final updated = calls.where((c) => c.method == 'syncApprovalNotifications');
      expect(updated.last.arguments['deviceId'], 'b');
      expect(updated.last.arguments['pending'], isEmpty);
      expect(decisions, ['b']);
      expect(ApprovalCenter.forDevice('a').items, hasLength(1));
      expect(ApprovalCenter.forDevice('b').items, isEmpty);
      calls.clear();
      running['b'] = false;
      await watch.pollNow();
      expect(alerts.runningSessionCount, 1);
      expect(alerts.isSessionUnread('same', deviceId: 'b'), isTrue);
      expect(alerts.isSessionUnread('same', deviceId: 'a'), isFalse);
      running['a'] = false;
      await watch.pollNow();
      await watch.pollNow();
      expect(alerts.unreadDoneCount, 2);
      alerts.markSessionRead('same', deviceId: 'a');
      expect(alerts.unreadDoneCount, 1);
      await Future<void>.delayed(Duration.zero);
      for (final call in calls.where((e) => e.method == 'showNotification')) {
        notifications.add(SessionLink.parse(call.arguments['sessionId'] as String)!);
      }
      expect(notifications.map((n) => n.deviceId), ['b', 'a']);
      expect(notifications.map((n) => n.clientDeviceId), ['phone-b', 'phone-a']);
      expect(notifications.every((n) => n.sessionId == 'same'), isTrue);
      offline = true;
      await watch.pollNow();
      await watch.pollNow();
      expect(alerts.hasHostWarning, isTrue);
      expect(watch.healthOf('b')!.reachable, isTrue);
      expect(watch.sessionsOf('a')!.single.title, 'task-a');
      final previousNetwork = NativeBridge.networkTransportNotifier.value;
      NativeBridge.networkTransportNotifier.value = 'none';
      offline = false;
      running['a'] = true;
      NativeBridge.networkTransportNotifier.value = 'wifi';
      await watch.pollNow();
      expect(watch.healthOf('a')!.reachable, isTrue);
      expect(alerts.hasHostWarning, isFalse);
      expect(watch.sessionsOf('a')!.single.running, isTrue);
      expect(watch.sessionsOf('b')!.single.running, isFalse);
      expect(alerts.runningSessionCount, 1);
      watch.watchDevices([machines.last]);
      expect(watch.sessionsOf('a'), isNull);
      expect(alerts.runningSessionCount, 0);
      expect(alerts.hasHostWarning, isFalse);
      watch.watchDevices([]);
      NativeBridge.networkTransportNotifier.value = previousNetwork;
    }, mock);
  });

  test('host events update only their source, and a removed PC ignores late replies', () async {
    final started = Completer<void>();
    final late = Completer<http.Response>();
    var hold = false;
    await http.runWithClient(
      () async {
        final a = host('old'), b = host('stay');
        watch.watchDevices([a, b]);
        await watch.pollNow();
        hold = true;
        BridgeEventBus.forDevice(a.id)
            .emitForTest(const BridgeHubEvent(type: 'session_started', sessionId: 'same'));
        await started.future.timeout(const Duration(seconds: 3));
        expect(watch.isRemoteRunning('same', deviceId: a.id), isTrue);
        expect(watch.isRemoteRunning('same', deviceId: b.id), isFalse);
        watch.watchDevices([b]);
        late.complete(http.Response('{"sessions":[]}', 200));
        await Future<void>.delayed(Duration.zero);
        expect(watch.sessionsOf(a.id), isNull);
        expect(alerts.runningSessionCount, 0);
      },
      () => MockClient((r) async {
        if (r.url.path == '/api/v1/sessions') {
          if (hold && r.url.host.startsWith('old.')) {
            if (!started.isCompleted) started.complete();
            return late.future;
          }
          return http.Response(
            jsonEncode({
              'sessions': [task('x').toSummaryJson()],
            }),
            200,
          );
        }
        return http.Response('{}', 200);
      }),
    );
  });

  test(
    'attached and local turns notify once each, removing a PC detaches only its stream',
    () async {
      final pc = _StreamClient(host('desktop'));
      final phone = _StreamClient(host('mobile'));
      var active = true;
      await http.runWithClient(
        () async {
          watch.watchDevices([pc.device, phone.device]);
          await watch.pollNow();
          final desktopStream = SessionStreamManager.forDevice(pc.device.id);
          final phoneStream = SessionStreamManager.forDevice(phone.device.id);
          desktopStream.attachLiveStream(client: pc, session: task('desktop'));
          pc.stream.add(const BridgeStreamEvent(type: 'delta', text: 'reading desktop result'));
          await phoneStream.sendPrompt(client: phone, session: task('mobile'), rawText: 'hello');
          await Future<void>.delayed(Duration.zero);
          expect(pc.stream.hasListener && phone.stream.hasListener, isTrue);
          expect(alerts.runningSessionCount, 2);
          calls.clear();
          active = false;
          await watch.pollNow();
          await Future<void>.delayed(Duration.zero);
          expect(calls.where((c) => c.method == 'showNotification'), hasLength(1));
          watch.watchDevices([phone.device]);
          expect(pc.stream.hasListener, isFalse);
          expect(phone.stream.hasListener, isTrue);
          expect(desktopStream.streamingSessionIds, isEmpty);
          phone.stream.add(const BridgeStreamEvent(type: 'done'));
          await phone.stream.close();
          await pc.stream.close();
          await watch.pollNow();
          await Future<void>.delayed(Duration.zero);
          final notifications = calls.where((c) => c.method == 'showNotification');
          expect(notifications.map((c) => SessionLink.parse(c.arguments['sessionId'])?.deviceId), [
            'desktop',
            'mobile',
          ]);
          expect(alerts.runningSessionCount, 0);
        },
        () => MockClient((r) async {
          if (r.url.path == '/api/v1/sessions') {
            return http.Response(
              jsonEncode({
                'sessions': [task(r.url.host, running: active).toSummaryJson()],
              }),
              200,
            );
          }
          return http.Response('{}', 200);
        }),
      );
    },
  );

  test('reconnect catches missing whole turns but never replays old history', () async {
    final d = host('reconnect');
    var cursor = 7;
    final requests = <String?>[];
    await http.runWithClient(
      () async {
        watch.watchDevices([d]);
        await watch.pollNow();
        expect(calls.where((c) => c.method == 'showNotification'), isEmpty);
        watch.watchDevices([]);
        cursor = 9;
        watch.watchDevices([d]);
        await watch.pollNow();
        expect(requests, ['-1', '7']);
        await watch.pollNow();
        expect(requests.last, '9');
        expect(calls.where((c) => c.method == 'showNotification'), hasLength(2));
        calls.clear();
        final bus = BridgeEventBus.forDevice(d.id);
        for (var i = 0; i < 2; i++) {
          bus.emitForTest(
            const BridgeHubEvent(
              type: 'session_finished',
              sessionId: 'same',
              runId: 'ten',
              outcome: 'failed',
            ),
          );
        }
        await Future<void>.delayed(Duration.zero);
        await watch.pollNow();
        expect(calls.where((c) => c.method == 'showNotification'), hasLength(1));
        expect(alerts.unreadOutcome(d.id, 'same')?.name, 'failed');
      },
      () => MockClient((r) async {
        if (r.url.path != '/api/v1/sessions') return http.Response('{}', 200);
        final after = r.url.queryParameters['afterTurn'];
        requests.add(after);
        return http.Response(
          jsonEncode({
            'turnCursor': cursor,
            'sessions': [
              {...task('pc').toSummaryJson(), 'runId': 'turn-$cursor', 'outcome': 'succeeded'},
            ],
            if (after == '7')
              'completedTurns': [
                for (final n in [8, 9]) {'sessionId': 'same', 'runId': 'turn-$n', 'outcome': 'succeeded'},
              ],
          }),
          200,
        );
      }),
    );
  });

  test('an offline catalog never claims success when the PC lost its running state', () async {
    final d = host('restart');
    var phase = 0;
    await http.runWithClient(
      () async {
        watch.watchDevices([d]);
        await watch.pollNow();
        expect(alerts.runningSessionCount, 1);
        phase = 1;
        await watch.pollNow();
        await watch.pollNow();
        expect(alerts.runningSessionCount, 0);
        phase = 2;
        await watch.pollNow();
        expect(alerts.runningSessionCount, 0);
        expect(alerts.unreadDoneCount, 0);
        expect(calls.where((c) => c.method == 'showNotification'), isEmpty);
      },
      () => MockClient((r) async {
        if (phase == 1 && r.url.path == '/api/v1/sessions') return http.Response('bad', 200);
        return http.Response(
          jsonEncode({
            'sessions': [
              {...task('pc', running: phase == 0).toSummaryJson(), if (phase == 0) 'runId': 'old'},
            ],
          }),
          200,
        );
      }),
    );
  });

  test('idle watch waits for the first approval and returns to idle without a gap', () async {
    final prefs = AppPreferences.instance;
    await prefs.update(keepWatching: true);
    addTearDown(() => prefs.update(keepWatching: false));
    final a = host('idle-one'), b = host('idle-two');
    final starts = calls.where((c) => c.method == 'startWatchService');
    final stops = calls.where((c) => c.method == 'stopWatchService');
    var pending = false;
    var running = false;
    var finished = false;
    await http.runWithClient(() async {
      watch.didChangeAppLifecycleState(AppLifecycleState.paused);
      expect(starts, isEmpty);
      watch.watchDevices([a, b]);
      await watch.pollNow();
      expect(starts.single.arguments['sessionId'], isNull);
      expect(alerts.runningSessionCount, 0);
      watch.didChangeAppLifecycleState(AppLifecycleState.paused);
      await watch.pollNow();
      expect(starts, hasLength(1));

      pending = true;
      BridgeEventBus.forDevice(b.id).emitForTest(const BridgeHubEvent(type: 'approval_requested'));
      for (var i = 0; i < 100 && ApprovalCenter.forDevice(b.id).items.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      final approvals = calls.where((c) => c.method == 'showNotification' && c.arguments['approvalId'] != null);
      expect(approvals.single.arguments['deviceId'], b.id);
      expect(approvals.single.arguments['approvalId'], 'first');
      pending = false;
      running = true;
      await watch.pollNow();
      expect(alerts.runningSessionCount, 1);
      expect(SessionLink.parse(starts.last.arguments['sessionId'])?.deviceId, b.id);
      expect(SessionLink.parse(starts.last.arguments['sessionId'])?.clientDeviceId, b.clientDeviceId);
      running = false;
      finished = true;
      await watch.pollNow();
      await watch.pollNow();
      expect(starts, hasLength(3));
      expect(starts.last.arguments, starts.first.arguments);
      expect(alerts.runningSessionCount, 0);
      expect(stops, isEmpty);
      expect(calls.where((c) => c.method == 'showNotification'), hasLength(2));
      watch.didChangeAppLifecycleState(AppLifecycleState.resumed);
      expect(stops, hasLength(1));
    }, () => MockClient((r) async {
      final second = r.url.host.startsWith('idle-two.');
      return http.Response(jsonEncode({
        'items': [
          if (second && pending) {'id': 'first', 'sessionId': 'same'},
        ],
        'sessions': [
          {
            ...task('task', running: second && running).toSummaryJson(),
            if (second && (running || finished)) 'runId': 'one',
            if (second && finished) 'outcome': 'succeeded',
          },
        ],
      }), 200);
    }));
  });

  test('idle watch survives offline without a stale link and stops on opt-out or unpair', () async {
    final prefs = AppPreferences.instance;
    await prefs.update(keepWatching: true);
    addTearDown(() => prefs.update(keepWatching: false));
    final d = host('idle-loss');
    final starts = calls.where((c) => c.method == 'startWatchService');
    final stops = calls.where((c) => c.method == 'stopWatchService');
    var down = false;
    await http.runWithClient(() async {
      watch.watchDevices([d]);
      await watch.pollNow();
      expect(starts, isEmpty);
      watch.didChangeAppLifecycleState(AppLifecycleState.paused);
      final idle = starts.single.arguments;
      down = true;
      await watch.pollNow();
      await watch.pollNow();
      expect(watch.healthOf(d.id)?.reachable, isFalse);
      expect(starts.last.arguments['body'], isNot(idle['body']));
      expect(starts.last.arguments['sessionId'], isNull);
      expect(stops, isEmpty);
      down = false;
      await watch.pollNow();
      expect(starts.last.arguments, idle);
      expect(calls.where((c) => c.method == 'showNotification'), isEmpty);
      await prefs.update(keepWatching: false);
      expect(stops, hasLength(1));
      await prefs.update(keepWatching: true);
      watch.watchDevices([]);
      expect(stops, hasLength(2));
    }, () => MockClient((r) async =>
        down ? http.Response('{}', 403) : http.Response('{"sessions":[],"items":[]}', 200)));
  });

  test('a second PC can finish short turns after the phone backgrounds', () async {
    final a = host('anchor'), b = host('idle');
    var run = 'baseline';
    var history = <Map<String, dynamic>>[];
    await http.runWithClient(
      () async {
        watch.watchDevices([a, b]);
        await watch.pollNow();
        watch.didChangeAppLifecycleState(AppLifecycleState.paused);
        calls.clear();
        run = 'short';
        await watch.pollNow();
        await watch.pollNow();
        expect(alerts.unreadOutcome(b.id, 'same')?.name, 'failed');
        expect(alerts.runningSessionCount, 1);
        history = [
          for (final turn in ['short', 'two', 'three', 'four'])
            {'sessionId': 'same', 'runId': turn, 'outcome': turn == 'four' ? 'cancelled' : 'succeeded'},
        ];
        run = 'four';
        await watch.pollNow();
        await watch.pollNow();
        await Future<void>.delayed(Duration.zero);
        final notices = calls.where((c) => c.method == 'showNotification');
        expect(notices.map((c) => SessionLink.parse(c.arguments['sessionId'])?.deviceId), [
          'idle',
          'idle',
          'idle',
        ]);
        expect(alerts.runningSessionCount, 1);
      },
      () => MockClient((r) async {
        final active = r.url.host.startsWith('anchor.');
        return http.Response(
          jsonEncode({
            'sessions': [
              {
                ...task('task', running: active).toSummaryJson(),
                'runId': active ? 'long' : run,
                if (!active) 'outcome': run == 'four' ? 'cancelled' : 'failed',
              },
            ],
            if (!active && history.isNotEmpty) 'completedTurns': history,
          }),
          200,
        );
      }),
    );
  });

  test('confirmed offline suspends a live turn without an invented completion', () async {
    final d = host('lost');
    var down = false;
    var live = true;
    await http.runWithClient(
      () async {
        watch.watchDevices([d]);
        await watch.pollNow();
        watch.didChangeAppLifecycleState(AppLifecycleState.paused);
        calls.clear();
        down = true;
        await watch.pollNow();
        expect(alerts.runningSessionCount, 1);
        await watch.pollNow();
        expect(alerts.runningSessionCount, 0);
        expect(watch.sessionsOf(d.id)!.single.running, isFalse);
        expect(alerts.hasHostWarning, isTrue);
        expect(calls.where((c) => c.method == 'stopWatchService'), hasLength(1));
        expect(calls.where((c) => c.method == 'showNotification'), isEmpty);
        down = false;
        await watch.pollNow();
        expect(alerts.runningSessionCount, 1);
        expect(alerts.hasHostWarning, isFalse);
        expect(calls.where((c) => c.method == 'startWatchService'), hasLength(1));
        live = false;
        await watch.pollNow();
        await watch.pollNow();
        expect(alerts.runningSessionCount, 0);
        expect(calls.where((c) => c.method == 'showNotification'), hasLength(1));
      },
      () => MockClient((r) async {
        if (down) return unavailable();
        return http.Response(
          jsonEncode({
            'sessions': [
              {
                ...task('lost', running: live).toSummaryJson(),
                'runId': 'one',
                if (!live) 'outcome': 'succeeded',
              },
            ],
          }),
          200,
        );
      }),
    );
  });

  test('unstarred background turns finish once and only actionable outcomes alert', () async {
    const results = {'one': 'rejected', 'two': 'cancelled', 'three': 'failed', 'four': 'succeeded'};
    final active = results.keys.toSet();
    await http.runWithClient(
      () async {
        watch.watchDevices(results.keys.map(host));
        await watch.pollNow();
        expect(alerts.runningSessionCount, 4);
        calls.clear();
        watch.didChangeAppLifecycleState(AppLifecycleState.paused);
        await Future<void>.delayed(Duration.zero);
        expect(calls.where((c) => c.method == 'startWatchService'), hasLength(1));
        for (final id in results.keys) {
          active.remove(id);
          await watch.pollNow();
          expect(alerts.runningSessionCount, active.length);
        }
        watch.didChangeAppLifecycleState(AppLifecycleState.resumed);
        await watch.pollNow();
        await Future<void>.delayed(Duration.zero);
        final notifications = calls.where((c) => c.method == 'showNotification');
        expect(notifications.map((c) => SessionLink.parse(c.arguments['sessionId'])?.deviceId),
            ['three', 'four']);
        expect(calls.where((c) => c.method == 'stopWatchService'), hasLength(1));
        expect(alerts.isSessionUnread('same', deviceId: 'one'), isFalse);
        expect(alerts.isSessionUnread('same', deviceId: 'two'), isFalse);
        expect(alerts.unreadOutcome('three', 'same')?.name, 'failed');
        expect(alerts.unreadOutcome('four', 'same')?.name, 'succeeded');
      },
      () => MockClient((r) async {
        final id = r.url.host.split('.').first;
        if (r.url.path == '/api/v1/sessions') {
          return http.Response(jsonEncode({
            'sessions': [
              {
                ...task(id, running: active.contains(id)).toSummaryJson(),
                'runId': 'run-$id',
                if (!active.contains(id)) 'outcome': results[id],
              }
            ],
          }), 200);
        }
        return http.Response('{"items":[]}', 200);
      }),
    );
  });

  test('background watch follows both PCs and stops after the last important turn', () async {
    final devices = [host('first'), host('second')];
    final active = {'first', 'second'};
    for (final d in devices) {
      await WorkspacePrefs.instance.forDevice(d.id).mergeWatchedFromSync(['same']);
    }
    await http.runWithClient(
      () async {
        watch.watchDevices(devices);
        await watch.pollNow();
        expect(alerts.runningSessionCount, 2);
        watch.didChangeAppLifecycleState(AppLifecycleState.paused);
        await Future<void>.delayed(Duration.zero);
        String target() => SessionLink.parse(
          calls.lastWhere((c) => c.method == 'startWatchService').arguments['sessionId'],
        )!.deviceId!;
        expect(target(), 'first');
        active.remove('first');
        await watch.pollNow();
        expect(target(), 'second');
        expect(alerts.runningSessionCount, 1);
        expect(calls.where((c) => c.method == 'stopWatchService'), isEmpty);
        active.clear();
        await watch.pollNow();
        await Future<void>.delayed(Duration.zero);
        expect(alerts.runningSessionCount, 0);
        expect(calls.where((c) => c.method == 'stopWatchService'), hasLength(1));
        expect(
          calls.where((c) => c.method == 'showNotification' && c.arguments['important'] == true),
          hasLength(2),
        );
      },
      () => MockClient((r) async {
        final id = r.url.host.split('.').first;
        if (r.url.path == '/api/v1/sessions') {
          return http.Response(
            jsonEncode({
              'sessions': [task(id, running: active.contains(id)).toSummaryJson()],
            }),
            200,
          );
        }
        return http.Response('{"items":[]}', 200);
      }),
    );
  });

  test(
    'catalog fan-out stays bounded and a malformed refresh preserves the last good snapshot',
    () async {
      final pcs = List.generate(9, (i) => host('host$i'));
      int concurrent = 0, peak = 0;
      bool broken = false;
      await http.runWithClient(
        () async {
          watch.watchDevices(pcs);
          await watch.pollNow();
          expect(peak, inInclusiveRange(2, 4));
          expect(pcs.every((pc) => watch.sessionsOf(pc.id)?.length == 1), isTrue);
          broken = true;
          await watch.pollNow();
          expect(pcs.every((pc) => watch.sessionsOf(pc.id)?.length == 1), isTrue);
          watch.watchDevices([pcs.last]);
          expect(watch.sessionsOf(pcs.first.id), isNull);
          expect(watch.singleHost, pcs.last.id);
        },
        () => MockClient((r) async {
          if (r.url.path == '/api/v1/sessions') {
            concurrent++;
            if (concurrent > peak) peak = concurrent;
            await Future<void>.delayed(const Duration(milliseconds: 20));
            concurrent--;
            if (broken) return http.Response('bad body', 200);
            return http.Response(
              jsonEncode({
                'sessions': [task('demo').toSummaryJson()],
              }),
              200,
            );
          }
          return http.Response('{"items":[]}', 200);
        }),
      );
    },
  );

  Future<void> until(bool Function() ready) async {
    final timer = Stopwatch()..start();
    while (!ready() && timer.elapsed < const Duration(seconds: 5)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(ready(), isTrue);
  }

  test('project policy events reject stale catalog replies, including empty project directories', () async {
    final d = host('policy');
    final old = Completer<void>();
    var catalogs = 0;
    await http.runWithClient(() async {
      watch.watchDevices([d]);
      await Future.wait([watch.pollNow(), watch.pollNow()]);
      expect(catalogs, 1);
      expect(watch.projectsOf(d.id)?.single.dir, '/empty');
      final pending = watch.pollNow();
      await until(() => catalogs == 2);
      BridgeEventBus.forDevice(d.id).emitForTest(const BridgeHubEvent(type: 'project_access_changed'));
      await until(() => watch.catalogStale(d.id));
      expect(watch.projectsOf(d.id), isEmpty);
      expect(watch.sessionsOf(d.id), isEmpty);
      old.complete();
      await pending;
      await until(() => !watch.catalogStale(d.id));
      expect(watch.projectsOf(d.id)?.single.dir, '/new');
      expect(watch.sessionsOf(d.id)?.single.title, 'task-current');
      expect(catalogs, 3);
      final accepted = watch.sessionsOf(d.id);
      await watch.pollNow();
      expect(watch.sessionsOf(d.id), same(accepted), reason: 'unchanged catalogs reuse the ordered rows');
      expect(watch.matchesBinding(d), isTrue);
      final other = d.copyWith(clientDeviceId: 'different-client');
      watch.watchDevices([other]);
      expect(watch.matchesBinding(d), isFalse);
      expect(watch.matchesBinding(other), isTrue);
      expect(watch.sessionsOf(d.id), isNull);
      await watch.pollNow();
    }, () => MockClient((r) async {
      if (r.url.path != '/api/v1/sessions') return http.Response('{"items":[]}', 200);
      final n = ++catalogs;
      if (n == 2) await old.future;
      return http.Response(jsonEncode({
        'sessions': [task(n < 3 ? 'old' : 'current').toSummaryJson()],
        'projects': [{'dir': n < 3 ? '/empty' : '/new', 'access': 'chat'}],
      }), 200);
    }));
  });

  test('a rejected health or catalog request clears old titles and project choices immediately', () async {
    final d = host('auth-expiry');
    var deny = '';
    final prefs = await SharedPreferences.getInstance();
    await http.runWithClient(() async {
      watch.watchDevices([d]);
      for (final endpoint in ['/health', '/api/v1/sessions']) {
        deny = '';
        await watch.pollNow();
        expect(watch.sessionsOf(d.id)?.single.title, 'task-private');
        expect(watch.projectsOf(d.id)?.single.dir, '/work');
        final center = ApprovalCenter.forDevice(d.id);
        await until(() => center.items.isNotEmpty);
        deny = endpoint;
        await watch.pollNow();
        expect(watch.healthOf(d.id)?.failure, BridgeFailure.auth);
        expect(watch.sessionsOf(d.id), isEmpty);
        expect(watch.projectsOf(d.id), isEmpty);
        expect(center.items, isEmpty);
        await until(() => !prefs.containsKey('meshdesk_sessions_${d.id}'));
      }
    }, () => MockClient((r) async {
      if (r.url.path == deny) return http.Response('{}', deny == '/health' ? 401 : 403);
      return http.Response(jsonEncode({
        'sessions': [task('private').toSummaryJson()],
        'projects': [{'dir': '/work', 'access': 'chat'}],
        'items': [{'id': 'pending', 'sessionId': 'same', 'title': 'Check'}],
      }), 200);
    }));
  });

  test('only unique, verified Antigravity bookmarks migrate and late replies cannot rebind them', () async {
    final d = host('old-bookmarks');
    final local = WorkspacePrefs.instance.forDevice(d.id);
    final other = WorkspacePrefs.instance.forDevice('different');
    await local.togglePinSession('agy_pin');
    await local.toggleWatchSession('agy_watch');
    await local.hideSession('agy_hidden');
    await other.togglePinSession('agy_pin');
    for (final key in ['both', 'filtered', 'moved', 'late']) {
      await local.togglePinSession('agy_$key');
    }
    final requests = <String>[];
    final delayed = Completer<void>();
    final returned = Completer<void>();
    Map<String, dynamic> row(String key, [String form = 'cli']) => {
      'id': key == 'watch' ? 'bridge-id' : 'agy_~$form~$key',
      'providerId': 'antigravity', 'remoteSessionId': key,
      'workdir': '/repo', 'originForm': form, 'projectAccess': 'view',
      'updatedAt': DateTime.utc(2026).toIso8601String(),
    };
    await http.runWithClient(() async {
      watch.watchDevices([d]);
      await watch.pollNow();
      await until(() => requests.contains('late'));
      expect(local.isSessionPinned('agy_~cli~pin'), isTrue);
      expect(local.isSessionPinned('agy_pin'), isFalse);
      expect(other.isSessionPinned('agy_pin'), isTrue);
      expect(local.isSessionWatched('bridge-id'), isTrue);
      expect(local.isSessionHidden('agy_~cli~hidden'), isTrue);
      expect(local.isSessionPinned('agy_both'), isTrue);
      expect(local.isSessionPinned('agy_filtered'), isTrue);
      expect(local.isSessionPinned('agy_moved'), isTrue);
      await watch.pollNow();
      expect(requests, ['pin', 'watch', 'hidden', 'filtered', 'moved', 'late']);
      watch.watchDevices([]);
      delayed.complete();
      await returned.future;
      await Future<void>.delayed(Duration.zero);
      expect(local.isSessionPinned('agy_late'), isTrue);
      expect(local.isSessionPinned('agy_~cli~late'), isFalse);
    }, () => MockClient((r) async {
      if (r.url.path == '/api/v1/sessions') {
        return http.Response(jsonEncode({'sessions': [
          for (final name in ['pin', 'watch', 'hidden', 'both', 'filtered', 'moved', 'unused', 'late']) row(name),
          row('both', 'desktop'),
        ]}), 200);
      }
      if (!r.url.path.startsWith('/api/v1/sessions/agy_')) return http.Response('{}', 200);
      expect(r.url.queryParameters['resolveOnly'], '1');
      expect(r.url.queryParameters['limit'], '1');
      final key = r.url.pathSegments.last.substring(4);
      requests.add(key);
      if (key == 'filtered') return http.Response('{}', 409);
      if (key == 'late') {
        await delayed.future;
        returned.complete();
      }
      return http.Response(jsonEncode({
        'canonicalSessionId': row(key)['id'],
        'session': {...row(key), 'id': 'agy_$key', if (key == 'moved') 'workdir': '/wrong'},
      }), 200);
    }));
  });

  test('session failure classes never mistake a timeout or a missing session for a denial', () async {
    final d = host('failure');
    final client = DirectBridgeClient(d);
    var status = 0;
    await http.runWithClient(() async {
      for (final code in [0, 401, 403, 404, 409, 429, 503]) {
        status = code;
        if (code == 403) {
          await expectLater(client.getSession('s'), throwsA(isA<SessionAccessDenied>()
              .having((e) => e.reason, 'unsigned reason', isNull)));
        } else {
          await expectLater(client.getSession('s'), throwsA(isA<SessionRequestException>()
              .having((e) => e.statusCode, 'status', code == 0 ? null : code)));
        }
      }
    }, () => MockClient((_) async {
      if (status == 0) throw TimeoutException('mock timeout');
      return http.Response('{"error":"unsigned"}', status);
    }));
    DirectBridgeClient.resetConnectionPool(d.id);
  });

  group('relay recovery', () {
    final d = host('usa').copyWith(endpoint: 'https://relay.meshdeskai.com/qa');
    Future<http.Response> catalog(http.Request r, String title) async {
      final stamp = r.headers['X-MeshDesk-Ts'];
      final data = await E2eeService.encryptJson(
        sharedKeyB64: d.sharedKey!,
        payload: {
          'sessions': [task(title).toSummaryJson()],
        },
        aad: '${d.clientDeviceId}|$stamp|GET|/api/v1/sessions',
      );
      return http.Response(jsonEncode(data), 200);
    }

    for (final cold in [true, false]) {
      test('a slow health check cannot discard a verified relay catalog, cold=$cold', () async {
        var slow = cold;
        var publicChecks = 0;
        await http.runWithClient(() async {
          watch.watchDevices([d]);
          await watch.pollNow();
          if (!cold) {
            expect(watch.healthOf(d.id)?.reachable, isTrue);
            slow = true;
            await watch.pollNow();
            await watch.pollNow();
          }
          expect(watch.healthOf(d.id)?.failure, isNull);
          expect(watch.healthOf(d.id)?.reachable, isTrue);
          expect(watch.sessionsOf(d.id)?.single.title, 'task-live');
          expect(watch.lastCatalogSync(d), isNotNull);
          expect(watch.lastCatalogSync(d.copyWith(clientDeviceId: 'obsolete')), isNull);
          expect(watch.syncing(d.id), isFalse);
          expect(publicChecks, 0);
          slow = false;
          await watch.pollNow();
          expect(watch.healthOf(d.id)?.remoteDeviceName, 'QA');
        }, () => MockClient((r) async {
          if (r.method == 'HEAD') {
            publicChecks++;
            throw TimeoutException('public probe');
          }
          if (r.url.path.endsWith('/health') && slow) throw TimeoutException('health');
          if (r.url.path.endsWith('/sessions')) return catalog(r, slow ? 'live' : 'normal');
          return http.Response('{"deviceName":"QA","items":[]}', 200);
        }));
      });
    }

    test('a denied parallel catalog wins over a health timeout and clears stale titles', () async {
      await SessionSummaryCache.save(d.id, [task('cached')], clientId: d.clientDeviceId);
      await http.runWithClient(() async {
        watch.watchDevices([d]);
        await watch.pollNow();
        expect(watch.healthOf(d.id)?.failure, BridgeFailure.auth);
        expect(watch.sessionsOf(d.id), isEmpty);
      }, () => MockClient((r) async {
        if (r.url.path.endsWith('/health')) throw TimeoutException('health');
        if (r.url.path.endsWith('/sessions')) return http.Response('{}', 403);
        return http.Response('{"items":[]}', 200);
      }));
    });

    test('a cached or unsigned catalog never proves relay connectivity', () async {
      await SessionSummaryCache.save(d.id, [task('cached')], clientId: d.clientDeviceId);
      await http.runWithClient(() async {
        watch.watchDevices([d]);
        await watch.pollNow();
        expect(watch.healthOf(d.id)?.failure, BridgeFailure.connectivity);
        expect(watch.sessionsOf(d.id)?.single.title, 'task-cached');
        expect(watch.lastCatalogSync(d), isNull);
      }, () => MockClient((r) async {
        if (r.url.path.endsWith('/health') || r.method == 'HEAD') throw TimeoutException('network');
        return http.Response('{"sessions":[],"items":[]}', 200);
      }));
    });

    test('retry preempts a stalled read only on the chosen host and coalesces taps', () async {
      final other = host('other-pc');
      final waiting = Completer<void>();
      final next = Completer<void>();
      var checks = 0, otherChecks = 0;
      await http.runWithClient(() async {
        watch.watchDevices([d, other]);
        await watch.pollNow(overrideDevice: other);
        await until(() => checks == 1);
        final one = watch.retryHost(d);
        final two = watch.retryHost(d);
        await until(() => checks == 2);
        next.complete();
        await Future.wait([one, two]).timeout(const Duration(seconds: 2));
        expect(otherChecks, 1);
        expect(checks, 2);
        expect(watch.healthOf(d.id)?.remoteDeviceName, 'fresh');
        waiting.complete();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(watch.healthOf(d.id)?.remoteDeviceName, 'fresh');
        await watch.retryHost(d.copyWith(clientDeviceId: 'obsolete'));
        expect(checks, 2);
      }, () => MockClient((r) async {
        if (r.url.path.endsWith('/health')) {
          if (r.url.host == 'relay.meshdeskai.com') {
            final first = ++checks == 1;
            await (first ? waiting : next).future;
            return http.Response(first ? '{"deviceName":"old"}' : '{"deviceName":"fresh"}', 200);
          }
          otherChecks++;
        }
        return http.Response('{"items":[],"sessions":[]}', 200);
      }));
    });

    test('verified recovery is automatic after both relay reads initially fail', () async {
      var reads = 0;
      await http.runWithClient(() async {
        watch.watchDevices([d]);
        await watch.pollNow();
        expect(watch.healthOf(d.id)?.failure, BridgeFailure.connectivity);
        await until(() => watch.healthOf(d.id)?.reachable == true);
        expect(watch.sessionsOf(d.id)?.single.title, 'task-restored');
        expect(reads, 2);
      }, () => MockClient((r) async {
        if (r.url.path.endsWith('/sessions') && ++reads > 1) return catalog(r, 'restored');
        throw TimeoutException('relay');
      }));
    });

    test('a delayed verified response cannot resurrect an unpaired host', () async {
      final delayed = Completer<void>();
      var reading = false;
      await http.runWithClient(() async {
        watch.watchDevices([d]);
        await until(() => reading);
        watch.watchDevices(const []);
        delayed.complete();
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(watch.healthOf(d.id), isNull);
        expect(watch.sessionsOf(d.id), isNull);
      }, () => MockClient((r) async {
        if (r.url.path.endsWith('/sessions')) {
          reading = true;
          await delayed.future;
          return catalog(r, 'late');
        }
        throw TimeoutException('health');
      }));
    });

    test('unpairing aborts both in-flight watch reads', () async {
      final probes = _HangingProbes();
      await http.runWithClient(() async {
        watch.watchDevices([host('abort-read')]);
        await until(() => probes.pending.length == 2);
        watch.watchDevices(const []);
        await until(() => probes.cancelled.length == 2);
        expect(probes.cancelled, probes.pending);
      }, () => probes);
    });

    test('an interrupted route cannot vouch for a replacement endpoint', () async {
      final arrived = Completer<void>();
      final old = host('reroute');
      final router = EndpointRouter.instance;
      const next = 'https://another.example.invalid';
      await http.runWithClient(() async {
        watch.watchDevices([old]);
        await arrived.future;
        router.markActive(old.id, next);
        await watch.pollNow();
        expect(watch.healthOf(old.id)?.reachable, isFalse);
        expect(watch.sessionsOf(old.id), isNull);
      }, () => MockClient((r) async {
        if (r.url.path == '/health') {
          await arrived.future;
          throw TimeoutException('health');
        }
        if (r.url.path == '/api/v1/sessions') {
          arrived.complete();
          final data = await E2eeService.encryptJson(
            sharedKeyB64: old.sharedKey!,
            payload: {'sessions': [task('wrong').toSummaryJson()]},
            aad: '${old.clientDeviceId}|${r.headers['X-MeshDesk-Ts']}|GET|/api/v1/sessions',
          );
          return http.Response(jsonEncode(data), 200);
        }
        return http.Response('{"items":[]}', 200);
      }));
    });

    test('closing a live event socket during reconnect or removal handles cancellation errors', () async {
      final clients = <_EventClient>[];
      await http.runWithClient(() async {
        final bus = BridgeEventBus.forDevice(d.id);
        bus.connect(d);
        await until(() => clients.single.events.hasListener);
        bus.reconnectNow();
        await until(() => clients.length == 2 && clients.last.events.hasListener);
        BridgeEventBus.release(d.id);
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(clients.every((client) => client.events.isClosed), isTrue);
      }, () {
        final client = _EventClient();
        clients.add(client);
        return client;
      });
    });

    for (final status in [401, 502]) {
      test('explicit health rejection $status wins over a racing catalog', () async {
        await http.runWithClient(() async {
          watch.watchDevices([d]);
          await watch.pollNow();
          expect(watch.healthOf(d.id)?.failure, status == 401 ? BridgeFailure.auth : BridgeFailure.offline);
          expect(watch.sessionsOf(d.id) ?? [], isEmpty);
        }, () => MockClient((r) async {
          if (r.url.path.endsWith('/health')) return status == 401 ? http.Response('{}', 401) : unavailable();
          if (r.url.path.endsWith('/sessions')) return catalog(r, 'old');
          return http.Response('{"items":[]}', 200);
        }));
      });
    }
  });

  test('a slow PC starts its catalog immediately and retains its own cache until verified', () async {
    final a = host('fast'), b = host('delayed');
    await SessionSummaryCache.save(b.id, [task('cached')], clientId: b.clientDeviceId);
    final slow = Completer<void>();
    var early = false;
    await http.runWithClient(() async {
      watch.watchDevices([a, b]);
      await watch.pollNow(overrideDevice: a);
      await until(() => early);
      expect(watch.syncing(a.id), isFalse);
      expect(watch.syncing(b.id), isTrue);
      expect(watch.sessionsOf(a.id)?.single.title, 'task-fast');
      expect(watch.sessionsOf(b.id)?.single.title, 'task-cached');
      slow.complete();
      await watch.pollNow();
      expect(watch.syncing(b.id), isFalse);
      expect(watch.sessionsOf(b.id)?.single.title, 'task-delayed');
    }, () => MockClient((r) async {
      final pc = r.url.host.split('.').first;
      if (pc == b.id && r.url.path == '/health') await slow.future;
      if (pc == b.id && r.url.path == '/api/v1/sessions') early = true;
      return http.Response(jsonEncode({
        'items': [],
        'sessions': [task(pc).toSummaryJson()],
      }), 200);
    }));
  });

  test('a stale LAN read cannot delay or overwrite a healthy relay snapshot', () async {
    final d = host('route-change');
    final oldRead = Completer<void>();
    final router = EndpointRouter.instance;
    const lan = 'http://192.168.4.2:7890';
    router.markActive(d.id, lan);
    var started = false;
    await http.runWithClient(() async {
      watch.watchDevices([d]);
      await watch.pollNow().timeout(const Duration(seconds: 3));
      expect(started, isTrue);
      expect(watch.sessionsOf(d.id)?.single.title, 'task-relay');
      oldRead.complete();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(watch.sessionsOf(d.id)?.single.title, 'task-relay');
    }, () => MockClient((r) async {
      final old = r.url.host == '192.168.4.2';
      if (r.url.path == '/api/v1/sessions' && old) {
        started = true;
        await oldRead.future;
      }
      return http.Response(jsonEncode({
        'items': [],
        'sessions': [task(old ? 'old' : 'relay').toSummaryJson()],
      }), 200);
    }));
  });

  test('transient transport failure recovers without a network callback or foregrounding', () async {
    final d = host('auto-retry');
    var checks = 0;
    await http.runWithClient(() async {
      watch.didChangeAppLifecycleState(AppLifecycleState.paused);
      watch.watchDevices([d]);
      await watch.pollNow();
      expect(watch.healthOf(d.id)?.failure, BridgeFailure.transport);
      await until(() => watch.healthOf(d.id)?.reachable == true);
      expect(checks, 2);
      expect(watch.sessionsOf(d.id)?.single.title, 'task-new');
    }, () => MockClient((r) async {
      if (r.url.path == '/health' && ++checks == 1) throw TimeoutException('TLS');
      return http.Response(jsonEncode({
        'items': [],
        'sessions': [task('new').toSummaryJson()],
      }), 200);
    }));
  });

  test('only an explicit relay node failure means PC offline', () async {
    final down = http.Response(jsonEncode({'error': "bridge node 'test' is offline"}), 502);
    expect(BridgeFailure.response(down, relay: true), BridgeFailure.offline);
    expect(BridgeFailure.response(down, relay: false), BridgeFailure.transport);
    expect(BridgeFailure.response(http.Response('bad gateway', 502), relay: true), BridgeFailure.relay);
    expect(BridgeFailure.response(http.Response('', 403), relay: true), BridgeFailure.auth);
    var reachable = false;
    final probes = <http.Request>[];
    await http.runWithClient(() async {
      final diagnosis = RelayReachability();
      final results = await Future.wait(List.generate(5, (_) => diagnosis.diagnose()));
      expect(results, everyElement(BridgeFailure.connectivity));
      expect(await diagnosis.diagnose(), BridgeFailure.connectivity);
      expect(probes, hasLength(2));
      expect(probes.every((r) => r.method == 'HEAD' && r.url.scheme == 'https' &&
          r.url.query.isEmpty && !r.followRedirects && r.headers.isEmpty), isTrue);
      reachable = true;
      diagnosis.reset();
      expect(await diagnosis.diagnose(), BridgeFailure.relay);
      expect(probes, hasLength(4));
    }, () => MockClient((r) async {
      probes.add(r);
      if (reachable && r.url.host.startsWith('dl.')) return http.Response('', 404);
      throw TimeoutException('TLS');
    }));
  });

  test('background recovery supersedes stale reads on both PCs and deduplicates approvals per PC', () async {
    final pcs = [host('recover-a'), host('recover-b')];
    final prefs = AppPreferences.instance;
    final transport = NativeBridge.networkTransportNotifier;
    final initial = transport.value;
    await prefs.update(keepWatching: true);
    addTearDown(() async {
      watch.watchDevices(const []);
      transport.value = initial;
      await prefs.update(keepWatching: false);
    });
    final blocked = Completer<void>();
    final waiting = <String>{};
    final streams = <String, int>{};
    var online = false;
    var decisions = 0;
    final notices = calls.where((c) => c.method == 'showNotification' && c.arguments['approvalId'] != null);
    await http.runWithClient(() async {
      transport.value = 'wifi';
      watch.didChangeAppLifecycleState(AppLifecycleState.paused);
      watch.watchDevices(pcs);
      await until(() => waiting.length == 4);
      transport.value = 'none';
      expect(watch.commonFailure(pcs.map((d) => d.id)), BridgeFailure.network);
      expect(notices, isEmpty);
      online = true;
      transport.value = 'wifi';
      await until(() => notices.length == 2 && pcs.every((d) => watch.healthOf(d.id)?.reachable == true));
      final before = Map.of(streams);
      NativeBridge.networkPathNotifier.value++;
      await until(() => pcs.every((d) => (streams[d.id] ?? 0) > (before[d.id] ?? 0)));
      await watch.pollNow();
      blocked.complete();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(notices.map((c) => c.arguments['deviceId']), unorderedEquals(pcs.map((d) => d.id)));
      for (final d in pcs) {
        expect(watch.sessionsOf(d.id)?.single.title, 'task-current');
        expect(ApprovalCenter.forDevice(d.id).items.single.id, 'same');
      }
      expect(decisions, 0);
    }, () => MockClient((r) async {
      final pc = r.url.host.split('.').first;
      if (r.method == 'POST' && r.url.path.endsWith('/decide')) decisions++;
      if (r.url.path == '/api/v1/events') streams[pc] = (streams[pc] ?? 0) + 1;
      final fresh = online;
      if (!fresh && ['/api/v1/sessions', '/api/v1/approvals'].contains(r.url.path)) {
        waiting.add(r.url.toString());
        await blocked.future;
      }
      return http.Response(jsonEncode({
        'sessions': [task(fresh ? 'current' : 'stale').toSummaryJson()],
        'items': [
          {'id': fresh ? 'same' : 'stale'},
          {'id': 'same'},
          {'id': 'expired', 'expiresAt': '2000-01-01T00:00:00Z'},
        ],
      }), 200);
    }));
  });

  test('resolution during a stale read suppresses the old approval and waits for a new snapshot', () async {
    final d = host('resolved');
    final center = ApprovalCenter.forDevice(d.id);
    addTearDown(() {
      ApprovalCenter.release(d.id);
      BridgeEventBus.release(d.id);
    });
    final old = Completer<void>();
    final latest = Completer<void>();
    var count = 0;
    await http.runWithClient(() async {
      center.attachDevice(d);
      await until(() => count == 1);
      BridgeEventBus.forDevice(d.id).emitForTest(const BridgeHubEvent(type: 'approval_resolved'));
      await Future<void>.delayed(Duration.zero);
      var finished = false;
      final refresh = center.refresh().then((_) => finished = true);
      old.complete();
      await until(() => count == 2);
      expect(finished, isFalse);
      latest.complete();
      await refresh;
      expect(center.items, isEmpty);
      expect(calls.where((c) => c.method == 'showNotification'), isEmpty);
      expect(count, 2);
    }, () => MockClient((r) async {
      if (++count == 1) {
        await old.future;
        return http.Response('{"items":[{"id":"old"}]}', 200);
      }
      await latest.future;
      return http.Response('{"items":[]}', 200);
    }));
  });

  test('missed approvals retry independently, survive bad reads and expire even offline', () async {
    final d = host('retry-approval');
    final center = ApprovalCenter.forDevice(d.id);
    addTearDown(() {
      ApprovalCenter.release(d.id);
      BridgeEventBus.release(d.id);
    });
    var gets = 0, posts = 0;
    final notices = calls.where((c) => c.method == 'showNotification');
    await http.runWithClient(() async {
      center.attachDevice(d);
      await until(() => center.items.isNotEmpty);
      expect(gets, 2);
      expect(notices, hasLength(1));
      await center.refresh();
      expect(center.items.single.id, 'once');
      expect(await center.decide('once', approve: true), isFalse);
      await until(() => gets >= 4);
      center.setPaused(true);
      await until(() => center.items.isEmpty);
      expect(posts, 1);
      expect(notices, hasLength(1));
      expect(calls.lastWhere((c) => c.method == 'syncApprovalNotifications').arguments['pending'], isEmpty);
    }, () => MockClient((r) async {
      if (r.method == 'POST') {
        posts++;
        throw TimeoutException('lost response');
      }
      gets++;
      if (gets == 1) throw TimeoutException('unreachable');
      if (gets > 2) return http.Response('{"items":[{}]}', 200);
      return http.Response(jsonEncode({
        'items': [
          {'id': 'once', 'expiresAt': DateTime.now().add(const Duration(milliseconds: 700)).toIso8601String()},
        ],
      }), 200);
    }));
  });

  testWidgets('two restored approval cards route taps by PC even with the same approval ID', (tester) async {
    final pcs = [host('top'), host('bottom')];
    final decisions = <String>[];
    addTearDown(() {
      for (final d in pcs) {
        ApprovalCenter.release(d.id);
        BridgeEventBus.release(d.id);
      }
    });
    await http.runWithClient(() async {
      for (final d in pcs) {
        ApprovalCenter.forDevice(d.id).attachDevice(d);
      }
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Column(children: [
            for (final pc in pcs) ApprovalBanner(deviceId: pc.id, showHost: true),
          ]),
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.byType(OutlinedButton), findsNWidgets(2));
      await tester.tap(find.byType(OutlinedButton).last);
      await tester.pumpAndSettle();
      expect(decisions, ['bottom']);
      expect(ApprovalCenter.forDevice('bottom').items, isEmpty);
      expect(ApprovalCenter.forDevice('top').items.single.id, 'same-approval');
      await tester.tap(find.byType(FilledButton));
      await tester.pumpAndSettle();
      expect(decisions, ['bottom', 'top']);
      expect(find.byType(FilledButton), findsNothing);
      await tester.pumpWidget(const SizedBox());
    }, () => MockClient((r) async {
      if (r.method == 'POST') {
        decisions.add(r.url.host.split('.').first);
        return http.Response('{"ok":true}', 200);
      }
      return http.Response('{"items":[{"id":"same-approval","reason":"review"}]}', 200);
    }));
  });

  testWidgets('all hosts shows both copies of a session, filters by PC and retains routing', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final repo = DeviceRepository();
    await repo.load();
    for (final id in ['office', 'home']) {
      final d = await repo.addOrUpdateFromParsed(
        LinkParser.parse('meshdesk-pair://$id.example.invalid?code=c&pub=$id')!,
        sharedKey: host(id).sharedKey,
        clientDeviceId: id,
      );
      await SessionSummaryCache.save(d.id, [task(id)], clientId: d.clientDeviceId);
    }
    expect(repo.devices.map((d) => d.id).toSet(), hasLength(2));
    final slow = Completer<void>();
    await http.runWithClient(() async {
      watch.watchDevices(repo.devices);
      await tester.pumpWidget(
        ShadApp.custom(
          themeMode: ThemeMode.dark,
          darkTheme: AppTheme.shadDark(),
          appBuilder: (_) => MaterialApp(
            theme: AppTheme.dark(),
            home: Scaffold(
              body: SessionsHubScreen(repo: repo, onScanTap: () {}, onHostSelected: (_) {}),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(AllHostsWorkspace), findsOneWidget);
      expect(find.byType(SessionRowTile), findsNWidgets(2));
      expect(find.textContaining(RegExp(r'(Syncing|正在同步).*1/2')), findsOneWidget);
      slow.complete();
      await tester.pump();
      await tester.pump();
      expect(find.textContaining(RegExp(r'Syncing|正在同步')), findsNothing);
      expect(find.textContaining(RegExp(r'Offline|离线')), findsWidgets);
      expect(
        tester.widgetList<SessionRowTile>(find.byType(SessionRowTile)).map((t) => t.session.title),
        unorderedEquals(['task-home', 'task-office']),
      );
      await tester.tap(find.byKey(const ValueKey('catalog_search')));
      await tester.pump();
      await tester.enterText(find.byType(EditableText).first, 'office');
      await tester.pumpAndSettle();
      expect(find.text('task-office'), findsOneWidget);
      expect(find.text('task-home'), findsNothing);
      final tile = tester.widget<SessionRowTile>(find.byType(SessionRowTile));
      expect(tile.deviceId, repo.devices.firstWhere((d) => d.instanceId == 'office').id);
      await tester.pumpWidget(const SizedBox());
      watch.watchDevices(const []);
      await tester.pump(const Duration(seconds: 1));
    }, () => MockClient((r) async {
      if (r.url.host == 'office.example.invalid' && r.url.path == '/health') await slow.future;
      return unavailable();
    }));
  });
}
