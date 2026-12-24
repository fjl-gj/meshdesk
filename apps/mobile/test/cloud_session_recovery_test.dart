import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/widgets.dart';
import 'package:meshdesk_mobile/services/native_bridge.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:meshdesk_mobile/main.dart';
import 'package:meshdesk_mobile/services/device_repository.dart';
import 'package:meshdesk_mobile/services/cloud_account_service.dart';
import 'package:meshdesk_mobile/l10n/app_strings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const key = 'meshdesk_cloud_session_token_v1';
  TestWidgetsFlutterBinding.ensureInitialized();
  late CloudAccountService cloud;
  late SharedPreferences prefs;
  late List<String> calls;
  bool offline = false;
  bool invalid = false;
  Completer<void>? hostHold;
  int hostRevision = 0;
  Completer<void>? hold;
  Completer<void>? started;
  http.Response ok(Map data) => http.Response(jsonEncode(data), 200);
  http.Client client() => MockClient((r) async {
    final route = r.url.path.replaceFirst('/account-api', '');
    calls.add(route);
    final isA = r.headers['Authorization'] == 'Bearer accountA';
    switch (route) {
      case '/auth/login':
        return ok({'sessionToken': 'accountB'});
      case '/auth/logout':
        return ok({'ok': true});
      case '/hosts':
        if (r.method == 'DELETE') return ok({'ok': true});
        final revision = hostRevision;
        if (hostHold != null) await hostHold!.future;
        return ok({'hosts': [
          if (revision > 0) {'id': 'extra', 'name': 'newly bound'},
          {'id': isA ? 'pc-A' : 'pc-B', 'name': 'desktop'},
        ]});
      case '/auth/me':
        if (isA && hold != null) {
          if (!started!.isCompleted) started!.complete();
          await hold!.future;
        }
        if (offline) throw http.ClientException('offline');
        if (invalid && isA) return ok({'authenticated': false});
        return ok({
          'authenticated': true,
          'user': {'id': isA ? 'A' : 'B', 'email': isA ? 'a@example.invalid' : 'b@example.invalid'},
          'vaultVersion': 0,
        });
      case '/tokens':
        return ok({
          'tokens': [
            {'owner': isA ? 'A' : 'B'},
          ],
        });
      default:
        return http.Response('{}', 404);
    }
  });

  setUp(() async {
    hostHold = null;
    hostRevision = 0;
    hold = started = null;
    offline = invalid = false;
    calls = [];
    SharedPreferences.setMockInitialValues({key: 'accountA'});
    prefs = await SharedPreferences.getInstance();
    cloud = CloudAccountService.forTest();
  });

  test('pairing during directory fetch requests one fresh snapshot', () =>
      http.runWithClient(() async {
        await cloud.ensureLoaded();
        await cloud.refreshHosts();
        calls.clear();
        hostHold = Completer<void>();
        final previous = cloud.refreshHosts();
        await Future<void>.delayed(Duration.zero);
        hostRevision++;
        final refresh = cloud.refreshHosts(afterPairing: true);
        final another = cloud.refreshHosts(afterPairing: true);
        hostHold!.complete();
        await Future.wait([previous, refresh, another]);
        expect(calls.where((s) => s == '/hosts'), hasLength(2));
        expect(cloud.hosts.map((h) => h.id), contains('extra'));
      }, client));

  testWidgets(
    'cold boot restores the account before the settings gate',
    (tester) => http.runWithClient(() async {
      hold = Completer<void>();
      started = Completer<void>();
      await AppStrings.instance.setLanguage(AppLanguage.zh);
      final repo = DeviceRepository();
      await repo.load();
      await tester.pumpWidget(MeshDeskApp(repo: repo));
      await tester.pumpAndSettle();
      await tester.tap(find.text('设置'));
      await tester.pumpAndSettle();
      expect(started!.isCompleted, isTrue);
      expect(find.text('验证中'), findsOneWidget);
      await tester.tap(find.text('MeshDesk Go'));
      await tester.pumpAndSettle();
      expect(find.text('登录 MeshDesk 账号'), findsNothing);
      hold!.complete();
      await tester.pumpAndSettle();
      expect(calls.where((s) => s == '/auth/me'), hasLength(1));
      expect(find.text('a@example.invalid'), findsWidgets);
      expect(find.text('未备份'), findsOneWidget);
      expect(find.text('登录 MeshDesk 账号'), findsNothing);
      expect(find.text('退出'), findsOneWidget);
      await tester.tap(find.text('解密恢复'));
      await tester.pumpAndSettle();
      expect(find.text('解密恢复主机列表'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      final account = CloudAccountService.instance;
      offline = true;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(account.retryPending, isTrue);
      expect(prefs.getString(key), 'accountA');
      offline = false;
      NativeBridge.networkTransportNotifier.value = 'cellular';
      await tester.pumpAndSettle();
      expect(account.retryPending, isFalse);
      expect(account.isLoggedIn, isTrue);
      expect(calls.where((s) => s == '/auth/login'), isEmpty);
    }, client),
  );

  test(
    'coalesces cold start, retry on reconnect, and explicit sign out',
    () => http.runWithClient(() async {
      offline = true;
      await Future.wait([cloud.ensureLoaded(), cloud.ensureLoaded(), cloud.ensureLoaded()]);
      expect(calls, ['/auth/me']);
      expect(prefs.getString(key), 'accountA');
      expect(cloud.retryPending, isTrue);
      offline = false;
      await cloud.ensureLoaded();
      expect(cloud.isLoggedIn, isTrue);
      await cloud.logout();
      expect(prefs.containsKey(key), isFalse);
      await CloudAccountService.forTest().ensureLoaded();
      expect(calls, ['/auth/me', '/auth/me', '/hosts', '/tokens', '/auth/logout']);
    }, client),
  );

  test('host directory follows the account and is cleared on logout', () => http.runWithClient(() async {
    await cloud.ensureLoaded();
    expect(cloud.hosts.single.id, 'pc-A');
    await cloud.login('b@example.invalid', 'test');
    expect(cloud.hosts.single.id, 'pc-B');
    await cloud.unbindHost('pc-B');
    expect(cloud.hosts, isEmpty);
    await cloud.refreshHosts();
    expect(cloud.hosts.single.id, 'pc-B');
    await cloud.logout();
    expect(cloud.hosts, isEmpty);
  }, client));

  test(
    'a fresh service reuses a saved login without a second password request',
    () => http.runWithClient(() async {
      await prefs.clear();
      await cloud.login('b@example.invalid', 'test');
      final restarted = CloudAccountService.forTest();
      await restarted.ensureLoaded();
      expect(restarted.isLoggedIn, isTrue);
      expect(restarted.user?['id'], 'B');
      expect(calls.where((s) => s == '/auth/login'), hasLength(1));
    }, client),
  );

  test(
    'one transient negative result does not discard a valid session',
    () => http.runWithClient(
      () async {
        await cloud.ensureLoaded();
        expect(cloud.isLoggedIn, isTrue);
        expect(prefs.getString(key), 'accountA');
      },
      () => MockClient((r) async {
        calls.add(r.url.path);
        if (calls.length == 1) return ok({'authenticated': false});
        if (r.url.path.endsWith('/tokens')) return ok({'tokens': []});
        return ok({
          'authenticated': true,
          'user': {'id': 'A'},
        });
      }),
    ),
  );

  test(
    'confirmed expired session clears local credential',
    () => http.runWithClient(() async {
      invalid = true;
      await cloud.ensureLoaded();
      expect(prefs.containsKey(key), isFalse);
      expect(cloud.isLoggedIn, isFalse);
    }, client),
  );

  test(
    'no success on unverified login, can recover later',
    () => http.runWithClient(() async {
      offline = true;
      await expectLater(cloud.login('b', 'local-only'), throwsException);
      expect(cloud.isLoggedIn, isFalse);
      offline = false;
      await cloud.ensureLoaded();
      expect(cloud.user?['id'], 'B');
    }, client),
  );

  for (final expired in [true, false]) {
    test(
      'late response for previous account cannot replace B, invalid=$expired',
      () => http.runWithClient(() async {
        await cloud.ensureLoaded();
        hold = Completer<void>();
        started = Completer<void>();
        final old = cloud.refresh();
        await started!.future;
        await cloud.logout();
        await cloud.login('b', 'test');
        invalid = expired;
        hold!.complete();
        await old;
        expect(prefs.getString(key), 'accountB');
        expect(cloud.user?['id'], 'B');
        expect(cloud.tokens.single['owner'], 'B');
      }, client),
    );
  }
}
