import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshdesk_mobile/app_theme.dart';
import 'package:meshdesk_mobile/l10n/app_strings.dart';
import 'package:meshdesk_mobile/models/bridge_models.dart';
import 'package:meshdesk_mobile/models/remote_device.dart';
import 'package:meshdesk_mobile/screens/chat_screen.dart';
import 'package:meshdesk_mobile/screens/workspace_browser.dart';
import 'package:meshdesk_mobile/services/approval_center.dart';
import 'package:meshdesk_mobile/services/bridge_event_bus.dart';
import 'package:meshdesk_mobile/services/direct_bridge_client.dart';
import 'package:meshdesk_mobile/services/dock_alert_center.dart';
import 'package:meshdesk_mobile/services/endpoint_router.dart';
import 'package:meshdesk_mobile/services/native_bridge.dart';
import 'package:meshdesk_mobile/services/session_stream_manager.dart';
import 'package:meshdesk_mobile/services/session_watch_service.dart';
import 'package:meshdesk_mobile/services/task_outcome.dart';
import 'package:meshdesk_mobile/widgets/approval_banner.dart';
import 'package:shared_preferences/shared_preferences.dart';

RemoteDevice paired(String id) => RemoteDevice(
  id: id,
  name: 'Studio',
  mode: ConnectionMode.directBridge,
  endpoint: 'https://$id.example.invalid',
  clientDeviceId: 'test-phone',
  sharedKey: base64Url.encode(List.filled(32, 2)),
  createdAt: DateTime.utc(2026),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final watch = SessionWatchService.instance;
  final transport = NativeBridge.networkTransportNotifier;
  final original = transport.value;
  final router = EndpointRouter.instance;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    transport.value = 'wifi';
  });

  tearDown(() {
    watch.watchDevices(const []);
    watch.didChangeAppLifecycleState(AppLifecycleState.resumed);
    transport.value = original;
    DirectBridgeClient.resetConnectionPool();
  });

  for (final mode in ['timeout', 'gateway']) {
    test('late $mode on old route keeps verified route and current pool', () async {
      final device = paired('switch-$mode');
      final bridge = DirectBridgeClient(device);
      const next = 'https://fresh.example.invalid';
      const backup = 'https://third.example.invalid';
      final waiting = Completer<void>();
      final stalled = Completer<http.Response>();
      final requests = <String>[];
      var clients = 0;
      await router.recordDiscoveredRoutes(device.id, relayEndpoints: [backup, next]);
      await http.runWithClient(
        () async {
          final pending = bridge.listSessions();
          await waiting.future;
          router.markActive(device.id, next);
          DirectBridgeClient.resetConnectionPool(device.id);
          await bridge.listSessions();
          if (mode == 'timeout') {
            stalled.completeError(TimeoutException('old link'));
          } else {
            stalled.complete(http.Response('{}', 503));
          }
          await pending;
          expect(requests, [device.endpoint, next, next]);
          expect(router.activeBaseFor(device), next);
          expect(clients, 2, reason: 'a late read may not close the new shared client');
        },
        () {
          clients++;
          return MockClient((r) async {
            requests.add(r.url.origin);
            if (requests.length == 1) {
              waiting.complete();
              return stalled.future;
            }
            return http.Response('{"sessions":[]}', 200);
          });
        },
      );
    });
  }

  test('unreachable active route still falls back once on a safe read', () async {
    final device = paired('fallback');
    const next = 'https://usable.example.invalid';
    await router.recordDiscoveredRoutes(device.id, relayEndpoint: next);
    final requests = <String>[];
    await http.runWithClient(
      () async {
        await DirectBridgeClient(device).listSessions();
        expect(requests, [device.endpoint, next]);
        expect(router.activeBaseFor(device), next);
      },
      () => MockClient((r) async {
        requests.add(r.url.origin);
        if (requests.length == 1) throw http.ClientException('offline');
        return http.Response('{"sessions":[]}', 200);
      }),
    );
  });

  testWidgets('event stream outage grace spans retry attempts and resets on disconnect', (tester) async {
    final device = paired('events');
    final bus = BridgeEventBus.forDevice(device.id);
    var attempts = 0;
    await http.runWithClient(
      () async {
        try {
          bus.connect(device);
          await tester.pump();
          for (var second = 0; second < 3; second++) {
            await tester.pump(const Duration(seconds: 1));
            expect(bus.disconnectedBannerNotifier.value, isFalse);
          }
          expect(attempts, 3);
          await tester.pump(const Duration(seconds: 1));
          expect(bus.disconnectedBannerNotifier.value, isTrue);
          bus.disconnect();
          expect(bus.disconnectedBannerNotifier.value, isFalse);
          await tester.pump(const Duration(seconds: 30));
          expect(attempts, 3);
        } finally {
          BridgeEventBus.release(device.id);
        }
      },
      () => MockClient((r) async {
        attempts++;
        return http.Response('', 503);
      }),
    );
  });

  testWidgets('returning from background recovers a missed connectivity callback once', (tester) async {
    final device = paired('resumed');
    transport.value = 'none';
    const channel = MethodChannel('com.meshdesk.app/device_info');
    final messenger = tester.binding.defaultBinaryMessenger;
    var reads = 0;
    var catalogs = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'getNetworkTransport') return null;
      reads++;
      return 'wifi';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await http.runWithClient(
      () async {
        try {
          watch.watchDevices([device]);
          await tester.pump();
          expect(watch.healthOf(device.id)?.reachable, isFalse);
          watch.didChangeAppLifecycleState(AppLifecycleState.paused);
          await tester.pump();
          expect(reads, 0);
          watch.didChangeAppLifecycleState(AppLifecycleState.resumed);
          await tester.pump();
          expect(reads, 1);
          expect(transport.value, 'wifi');
          expect(catalogs, 1);
          expect(watch.healthOf(device.id)?.reachable, isTrue);
        } finally {
          watch.watchDevices(const []);
          await tester.pump();
        }
      },
      () => MockClient((r) async {
        if (r.url.path == '/api/v1/events') return http.Response('', 503);
        if (r.url.path == '/api/v1/sessions') {
          catalogs++;
          return http.Response('{"sessions":[]}', 200);
        }
        return http.Response('{"items":[]}', 200);
      }),
    );
  });

  testWidgets('a platform read cannot override a newer network callback', (tester) async {
    const channel = MethodChannel('com.meshdesk.app/device_info');
    final messenger = tester.binding.defaultBinaryMessenger;
    final reply = Completer<String>();
    messenger.setMockMethodCallHandler(channel, (call) async => reply.future);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    transport.value = 'none';
    final pending = NativeBridge.refreshNetworkTransport();
    await tester.pump();
    transport.value = 'cellular';
    reply.complete('wifi');
    await tester.pump();
    await pending;
    expect(transport.value, 'cellular');
  });

  test('a gateway disruption is uncertain delivery, an explicit refusal is final', () async {
    final device = paired('post-gateway');
    final client = DirectBridgeClient(device);
    for (final code in [202, 307, 408, 500, 502, 503, 504, 401, 403, 409, 429]) {
      var calls = 0;
      await http.runWithClient(
        () async {
          final event = await client.streamPrompt('A', 'one request').single;
          expect(event.httpStatus, code);
          expect(event.type, 'error');
          expect(event.deliveryUncertain, const {202, 307, 408, 500, 502, 503, 504}.contains(code),
              reason: 'HTTP $code');
          expect(calls, 1);
        },
        () => MockClient((request) async {
          expect(request.method, 'POST');
          calls++;
          return http.Response('', code);
        }),
      );
    }
  });

  for (final dark in [false, true]) {
    testWidgets('single-host attention follows its exact session and disappears after review, dark=$dark', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final device = paired('review-$dark');
      await AppStrings.instance.setLanguage(AppLanguage.zh);
      addTearDown(() => AppStrings.instance.setLanguage(AppLanguage.system));
      final alerts = DockAlertCenter.instance;
      final manager = SessionStreamManager.forDevice(device.id);
      final approvals = ApprovalCenter.forDevice(device.id);
      final sessions = [
        for (final (id, title) in [('a', '检查构建日志'), ('b', '核对测试结果'), ('c', '整理回归记录')])
          {
            'id': id,
            'title': title,
            'projectName': 'MeshDesk',
            'workdir': '/work/demo',
            'projectAccess': 'control',
            'providerId': 'codex',
            'originForm': 'cli',
          },
      ];
      final opened = <String>[];
      final historyAvailable = Completer<void>();
      await http.runWithClient(
        () async {
          try {
            await tester.pumpWidget(
              MaterialApp(
                theme: dark ? AppTheme.dark() : AppTheme.light(),
                home: WorkspaceBrowser(devices: [device], embedded: true),
              ),
            );
            await tester.pumpAndSettle();
            await tester.tap(find.text('最近').hitTestable());
            await tester.pumpAndSettle();
            final heading = find.byKey(const Key('single-host-attention'));
            expect(heading, findsNothing);
            const first = PendingApproval(
              id: 'p1',
              sessionId: 'a',
              title: 'Review',
              reason: 'Confirm command',
              projectName: 'MeshDesk',
              providerId: 'codex',
            );
            approvals.setItemsForTest([
              first,
              const PendingApproval(id: 'p2', sessionId: 'a', title: 'Second', reason: 'Review two'),
            ]);
            alerts.markSessionCompletedUnread('b', deviceId: device.id, outcome: TaskOutcome.failed);
            await tester.pumpAndSettle();
            expect(heading, findsOneWidget);
            expect(find.text('待审批'), findsOneWidget);
            expect(find.text('失败'), findsOneWidget);
            expect(find.text('检查构建日志'), findsOneWidget);
            expect(find.text('核对测试结果'), findsOneWidget);
            expect(find.byType(ApprovalBanner), findsNothing);
            expect(
              tester.getTopLeft(find.text('检查构建日志')).dy,
              lessThan(tester.getTopLeft(find.text('历史会话')).dy),
            );
            approvals.setItemsForTest([]);
            await tester.pump();
            expect(find.text('待审批'), findsNothing);
            await tester.tap(find.text('核对测试结果'));
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 450));
            expect(alerts.isSessionUnread('b', deviceId: device.id), isTrue);
            historyAvailable.complete();
            await tester.pumpAndSettle();
            expect(alerts.isSessionUnread('b', deviceId: device.id), isFalse);
            final chat = tester.widget<ChatScreen>(find.byType(ChatScreen));
            expect(chat.client.device.id, device.id);
            expect(chat.session.id, 'b');
            expect(opened, ['b']);
            await tester.binding.handlePopRoute();
            await tester.pumpAndSettle();
            expect(heading, findsNothing);
            final selected = AgentSession.fromJson(sessions.last);
            manager.syncDetails(selected);
            manager.syncServerQueue('c', const [
              ServerQueuedTurn(id: 'queue-1', prompt: 'draft', interrupted: true),
            ]);
            await tester.pumpAndSettle();
            expect(find.text('队列中断'), findsOneWidget);
            manager.syncDetails(AgentSession.fromJson({...sessions.last, 'workdir': '/elsewhere'}));
            await tester.pumpAndSettle();
            expect(heading, findsNothing);
            approvals.setItemsForTest([
              const PendingApproval(
                id: 'other',
                sessionId: 'a',
                title: 'Other',
                reason: 'Other project',
                projectName: 'Another',
              ),
            ]);
            await tester.pumpAndSettle();
            expect(find.byType(ApprovalBanner), findsOneWidget);
            expect(heading, findsNothing);
            expect(tester.takeException(), isNull);
          } finally {
            await tester.pumpWidget(const SizedBox());
            watch.watchDevices(const []);
            await tester.pump();
          }
        },
        () => MockClient((r) async {
          expect(r.method, 'GET');
          if (r.url.path == '/api/v1/events') return http.Response('', 503);
          if (r.url.path == '/api/v1/sessions') {
            return http.Response.bytes(utf8.encode(jsonEncode({'sessions': sessions})), 200);
          }
          if (r.url.path.startsWith('/api/v1/sessions/')) {
            final id = r.url.pathSegments.last;
            opened.add(id);
            await historyAvailable.future;
            return http.Response.bytes(
              utf8.encode(jsonEncode({'session': sessions.singleWhere((s) => s['id'] == id)})),
              200,
            );
          }
          return http.Response('{"items":[]}', 200);
        }),
      );
    });

    testWidgets('single-host running state stays unknown until a fresh catalog, dark=$dark', (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final device = paired('workspace-$dark');
      await AppStrings.instance.setLanguage(dark ? AppLanguage.zh : AppLanguage.en);
      addTearDown(() => AppStrings.instance.setLanguage(AppLanguage.system));
      final empty = dark ? '暂无运行中的会话' : 'No running sessions';
      transport.value = 'none';
      await http.runWithClient(
        () async {
          try {
            await tester.pumpWidget(
              MaterialApp(
                theme: dark ? AppTheme.dark() : AppTheme.light(),
                home: WorkspaceBrowser(devices: [device], embedded: false),
              ),
            );
            await tester.pumpAndSettle();
            final tab = find.text(dark ? '运行中' : 'Running');
            await tester.ensureVisible(tab);
            await tester.pumpAndSettle();
            await tester.tap(tab.hitTestable());
            await tester.pumpAndSettle();
            expect(tester.getTopLeft(find.text('Studio').first).dx, greaterThanOrEqualTo(12));
            expect(find.text(empty), findsNothing);
            expect(find.byKey(const Key('workspace-status-unknown')), findsOneWidget);
            expect(find.text(dark ? '重试连接' : 'Retry connection'), findsOneWidget);
            if (dark) {
              transport.value = 'wifi';
            } else {
              const channel = MethodChannel('com.meshdesk.app/device_info');
              final messenger = tester.binding.defaultBinaryMessenger;
              messenger.setMockMethodCallHandler(
                channel,
                (call) async => call.method == 'getNetworkTransport' ? 'wifi' : null,
              );
              addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
              await tester.tap(find.byKey(const Key('workspace-retry')));
            }
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 200));
            expect(watch.healthOf(device.id)?.reachable, isTrue);
            expect(find.byKey(const Key('workspace-status-unknown')), findsNothing);
            expect(find.text(empty), findsOneWidget);
            expect(tester.takeException(), isNull);
          } finally {
            await tester.pumpWidget(const SizedBox());
            watch.watchDevices(const []);
            await tester.pump();
          }
        },
        () => MockClient((r) async {
          if (r.url.path == '/api/v1/events') return http.Response('', 503);
          if (r.url.path == '/api/v1/sessions') return http.Response('{"sessions":[]}', 200);
          return http.Response('{"items":[]}', 200);
        }),
      );
    });
  }
}
