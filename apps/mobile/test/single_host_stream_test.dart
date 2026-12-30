import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshdesk_mobile/models/bridge_models.dart';
import 'package:meshdesk_mobile/models/remote_device.dart';
import 'package:meshdesk_mobile/services/direct_bridge_client.dart';
import 'package:meshdesk_mobile/services/e2ee_service.dart';
import 'package:meshdesk_mobile/services/session_stream_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  for (final failure in ['truncated reply', 'gateway timeout']) {
    test('loopback SSE recovers $failure by GET without dispatching twice', () async {
      SharedPreferences.setMockInitialValues({});
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final device = RemoteDevice(
        id: 'loopback-${server.port}',
        name: 'TestPC',
        mode: ConnectionMode.directBridge,
        endpoint: 'http://127.0.0.1:${server.port}',
        clientDeviceId: 'fixture-phone',
        sharedKey: base64Encode(List.filled(32, 7)),
        createdAt: DateTime.utc(2026),
      );
      final data = <String, dynamic>{
        'id': 'A',
        'canonicalSessionId': 'A',
        'providerId': 'codex',
        'projectAccess': 'control',
        'workdir': '/fixture',
      };
      final manager = SessionStreamManager.forDevice(device.id);
      addTearDown(() {
        SessionStreamManager.release(device.id);
        DirectBridgeClient.resetConnectionPool(device.id);
      });
      final state = manager.stateOf('A');
      final requests = <String>[];
      final gateway = failure == 'gateway timeout';
      final finished = Completer<void>();
      var sawPartial = false;
      var sawRecovery = false;
      state.tick.addListener(() {
        sawPartial |= state.messages.any((m) => m.content == 'part');
        sawRecovery |= state.recovering;
        if (!finished.isCompleted &&
            sawRecovery &&
            !state.streaming &&
            !state.recovering &&
            state.messages.any((m) => m.content == 'part two')) {
          finished.complete();
        }
      });
      // Use an actual socket and the production message codec. Healthy HTTP
      // framing with no final SSE event is still an interrupted response.
      server.listen((request) async {
        final path = request.uri.path;
        final route = '${request.method} $path';
        requests.add(route);
        final response = request.response;
        final ts = request.headers.value('X-MeshDesk-Ts');
        expect(request.headers.value('X-MeshDesk-Device'), device.clientDeviceId);
        expect(ts, isNotNull);
        final aad = '${device.clientDeviceId}|$ts|${request.method}|$path';
        Future<String> encrypt(Map<String, dynamic> payload) async => jsonEncode(
          await E2eeService.encryptJson(sharedKeyB64: device.sharedKey!, payload: payload, aad: aad),
        );
        void sse() => response.headers.set(HttpHeaders.contentTypeHeader, 'text/event-stream');
        Future<void> frame(Map<String, dynamic> payload) async {
          response.write('data: ${await encrypt(payload)}\n\n');
          await response.flush();
        }

        try {
          switch (route) {
            case 'POST /api/v1/sessions/A/messages':
              final envelope = jsonDecode(await utf8.decoder.bind(request).join());
              final body = await E2eeService.decryptJson(
                sharedKeyB64: device.sharedKey!,
                envelope: envelope,
                aad: aad,
              );
              expect(body['prompt'], 'hello');
              expect(body['expectedTarget'], AgentSession.fromJson(data).sendTarget.toJson());
              if (gateway) {
                response.statusCode = HttpStatus.gatewayTimeout;
                return;
              }
              sse();
              await frame({'seq': 1, 'type': 'delta', 'text': 'part', 'runId': 'run-A'});
            case 'GET /api/v1/sessions/A/stream':
              sse();
              if (gateway) {
                await frame({'seq': 1, 'type': 'idle'});
              } else {
                await frame({'seq': 1, 'type': 'delta', 'text': 'part', 'runId': 'run-A'});
                await frame({'seq': 2, 'type': 'delta', 'text': ' two', 'runId': 'run-A'});
                await frame({'seq': 3, 'type': 'done', 'runId': 'run-A', 'outcome': 'succeeded'});
              }
            case 'GET /api/v1/sessions/A':
              response.headers.contentType = ContentType.json;
              response.write(
                await encrypt({
                  'session': {
                    ...data,
                    'messages': [
                      {'id': 'u1', 'role': 'user', 'content': 'hello'},
                      {'id': 'a1', 'role': 'assistant', 'content': 'part two'},
                    ],
                  },
                }),
              );
            default:
              fail('Unexpected request $route');
          }
        } finally {
          await response.close();
        }
      });

      await manager.sendPrompt(
        client: DirectBridgeClient(device),
        session: AgentSession.fromJson(data),
        rawText: 'hello',
      );
      await finished.future.timeout(const Duration(seconds: 8));
      expect(requests, [
        'POST /api/v1/sessions/A/messages',
        'GET /api/v1/sessions/A/stream',
        if (gateway) 'GET /api/v1/sessions/A',
      ]);
      expect(sawPartial, !gateway);
      expect(state.messages.map((m) => (m.role, m.content)), [('user', 'hello'), ('assistant', 'part two')]);
      expect(state.queue, isEmpty);
      expect(state.statusHint, isNull);
      expect(state.messages.map((m) => m.runId), gateway ? ['', ''] : ['run-A', 'run-A']);
      expect(state.messages.last.outcome, gateway ? '' : 'succeeded');
    });
  }
}
