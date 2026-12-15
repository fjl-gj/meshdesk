import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:meshdesk_mobile/models/bridge_models.dart';
import 'package:meshdesk_mobile/models/remote_device.dart';
import 'package:meshdesk_mobile/services/direct_bridge_client.dart';
import 'package:meshdesk_mobile/services/e2ee_service.dart';
import 'package:meshdesk_mobile/widgets/project_session_group.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('AgentSession parses originForm and formats displayOriginLabel', () {
    final desk = AgentSession.fromJson({
      'id': 'cdx_1',
      'providerId': 'codex',
      'projectName': 'meshdesk',
      'title': 'Desktop session',
      'workdir': '/repo/meshdesk',
      'originForm': 'desktop',
    });
    final cli = AgentSession.fromJson({
      'id': 'cdx_2',
      'providerId': 'codex',
      'projectName': 'meshdesk',
      'title': 'CLI session',
      'workdir': '/repo/meshdesk',
      'originForm': 'cli',
    });
    final none = AgentSession.fromJson({
      'id': 'cdx_3',
      'providerId': 'codex',
      'title': 'Legacy',
      'workdir': '',
    });

    expect(desk.originForm, 'desktop');
    expect(desk.displayOriginLabel, 'Desktop');
    expect(cli.originForm, 'cli');
    expect(cli.displayOriginLabel, 'CLI');
    expect(none.displayOriginLabel, '');
  });

  test('isUngroupedProjectName recognizes empty, 未分组, 默认工作区 and ungrouped', () {
    expect(isUngroupedProjectName(''), isTrue);
    expect(isUngroupedProjectName('未分组'), isTrue);
    expect(isUngroupedProjectName('默认工作区'), isTrue);
    expect(isUngroupedProjectName('Ungrouped'), isTrue);
    expect(isUngroupedProjectName('meshdesk'), isFalse);
  });

  test('DirectBridgeClient.resetConnectionPool and 502 retry recover cleanly', () async {
    SharedPreferences.setMockInitialValues({});
    DirectBridgeClient.resetConnectionPool();
    DirectBridgeClient.resetConnectionPool();

    final sharedKey = base64Encode(List<int>.generate(32, (i) => i + 1));
    var hits = 0;
    final srv = await HttpServer.bind(InternetAddress.loopbackIPv6, 0);
    addTearDown(() => srv.close(force: true));

    srv.listen((req) async {
      hits++;
      if (hits == 1) {
        req.response.statusCode = HttpStatus.badGateway;
        req.response.write('temporary 502');
        await req.response.close();
        return;
      }
      final devId = req.headers.value('x-meshdesk-device') ?? '';
      final ts = req.headers.value('x-meshdesk-ts') ?? '';
      final aad = '$devId|$ts|GET|/health';
      final env = await E2eeService.encryptJson(
        sharedKeyB64: sharedKey,
        payload: {'e2ee': true, 'deviceName': 'TestPC', 'version': '0.12.28', 'providers': []},
        aad: aad,
      );
      req.response.statusCode = HttpStatus.ok;
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode(env));
      await req.response.close();
    });

    final dev = RemoteDevice(
      id: 'dev_retry_1',
      name: 'TestPC',
      mode: ConnectionMode.directBridge,
      endpoint: 'http://[::1]:${srv.port}',
      clientDeviceId: 'mob_test_1',
      sharedKey: sharedKey,
      createdAt: DateTime.now(),
    );

    final health = await DirectBridgeClient(dev).checkHealth();
    expect(hits, 2);
    expect(health.reachable, isTrue);
    expect(health.e2eeVerified, isTrue);
    expect(health.remoteDeviceName, 'TestPC');
  });

  test('execTerminalStream decrypts E2EE 403 error message instead of raw ciphertext', () async {
    SharedPreferences.setMockInitialValues({});
    final sharedKey = base64Encode(List<int>.generate(32, (i) => i + 7));
    final srv = await HttpServer.bind(InternetAddress.loopbackIPv6, 0);
    addTearDown(() => srv.close(force: true));

    srv.listen((req) async {
      await utf8.decoder.bind(req).join();
      final devId = req.headers.value('x-meshdesk-device') ?? '';
      final ts = req.headers.value('x-meshdesk-ts') ?? '';
      final aad = '$devId|$ts|POST|/api/v1/terminal/exec';
      final env = await E2eeService.encryptJson(
        sharedKeyB64: sharedKey,
        payload: {'error': 'workdir outside allowed directories'},
        aad: aad,
      );
      req.response.statusCode = HttpStatus.forbidden;
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode(env));
      await req.response.close();
    });

    final dev = RemoteDevice(
      id: 'dev_term_403',
      name: 'TestPC',
      mode: ConnectionMode.directBridge,
      endpoint: 'http://[::1]:${srv.port}',
      clientDeviceId: 'mob_test_term',
      sharedKey: sharedKey,
      createdAt: DateTime.now(),
    );

    final events = await DirectBridgeClient(dev)
        .execTerminalStream(runId: 'r1', command: 'pwd', cwd: '/forbidden')
        .toList();
    expect(events, hasLength(1));
    expect(events.first.type, 'error');
    expect(events.first.text, contains('workdir outside allowed directories'));
    expect(events.first.text, isNot(contains('"c":')));
  });
}
