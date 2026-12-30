import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:meshdesk_mobile/models/remote_device.dart';
import 'package:meshdesk_mobile/services/direct_bridge_client.dart';
import 'package:meshdesk_mobile/services/e2ee_service.dart';
import 'package:meshdesk_mobile/services/prompt_delivery.dart';

class _Transport extends http.BaseClient {
  _Transport(this.handle);
  final Future<http.StreamedResponse> Function(http.BaseRequest) handle;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) => handle(request);
}

RemoteDevice _host(String id) => RemoteDevice(
  id: id,
  name: 'fixture',
  mode: ConnectionMode.directBridge,
  endpoint: 'https://fixture.invalid',
  clientDeviceId: 'test-phone',
  sharedKey: base64Encode(List.filled(32, 9)),
  createdAt: DateTime.utc(2026),
);

void main() {
  for (final slowBody in [false, true]) {
    test('first dial deadline never resends or releases an expired body · $slowBody', () async {
      final host = _host('deadline-$slowBody');
      final request = http.Request('POST', Uri.parse(host.endpoint))
        ..headers['X-MeshDesk-Nonce'] = '0123456789abcdef01234567'
        ..body = 'private-message';
      final reply = Completer<http.StreamedResponse>();
      final delivery = PromptDelivery(host);
      http.ByteStream? late;
      var attempts = 0;
      final opened = await http.runWithClient(
        () => delivery.open(
          request,
          timeout: const Duration(seconds: 2),
          firstDial: const Duration(milliseconds: 20),
        ),
        () => _Transport((req) async {
          attempts++;
          expect(req.followRedirects, isFalse);
          final stream = req.finalize();
          if (attempts == 1 && !slowBody) {
            late = stream;
            return reply.future;
          }
          expect(await stream.bytesToString(), 'private-message');
          if (slowBody) await Future<void>.delayed(const Duration(milliseconds: 70));
          return http.StreamedResponse(const Stream.empty(), 200);
        }),
      );
      opened.client.close();
      expect(attempts, slowBody ? 1 : 2);
      if (late != null) {
        await expectLater(late!.toBytes(), throwsA(isA<http.ClientException>()));
        reply.complete(http.StreamedResponse(const Stream.empty(), 200));
      }
      final logs = PromptDelivery.recent(host);
      expect(logs.where((e) => e.action == 'phone.body'), hasLength(1));
      expect(logs.map((e) => e.trace).toSet().single, '8865fea8edb6');
      expect(logs.every((e) => e.error.isEmpty && e.sessionId.isEmpty && e.model.isEmpty), isTrue);
      expect(PromptDelivery.recent(_host('other')), isEmpty);
    });
  }

  for (final failure in ['dial', 'lost reply', 'offline']) {
    test('prompt body is handed to at most one connection · $failure', () async {
      final host = _host(failure);
      var attempts = 0;
      var bodies = 0;
      http.ByteStream? late;
      final events = await http.runWithClient(
        () => DirectBridgeClient(host).streamPrompt('abc', 'send once').toList(),
        () => _Transport((req) async {
          attempts++;
          final stream = req.finalize();
          if (failure == 'offline' || (failure == 'dial' && attempts == 1)) {
            late = stream;
            throw const SocketException('failed to connect');
          }
          final envelope = jsonDecode(await stream.bytesToString());
          bodies++;
          if (failure == 'lost reply') throw const SocketException('connection reset');
          final aad = '${host.clientDeviceId}|${req.headers['X-MeshDesk-Ts']}|POST|${req.url.path}';
          final body = await E2eeService.decryptJson(
            sharedKeyB64: host.sharedKey!,
            envelope: envelope,
            aad: aad,
          );
          expect(body['prompt'], 'send once');
          final ack = await E2eeService.encryptJson(
            sharedKeyB64: host.sharedKey!,
            payload: {'type': 'queued'},
            aad: aad,
          );
          return http.StreamedResponse(
            Stream.value(utf8.encode('data: ${jsonEncode(ack)}\n\n')),
            200,
          );
        }),
      );
      expect(attempts, failure == 'lost reply' ? 1 : 2);
      expect(bodies, failure == 'offline' ? 0 : 1);
      expect(
        events.single.type,
        {'dial': 'queued', 'lost reply': 'transport_lost', 'offline': 'error'}[failure],
      );
      expect(events.single.deliveryUncertain, failure == 'lost reply');
      if (late != null) await expectLater(late!.toBytes(), throwsA(isA<http.ClientException>()));
    });
  }
}
