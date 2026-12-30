import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:meshdesk_mobile/models/bridge_models.dart';
import 'package:meshdesk_mobile/models/remote_device.dart';
import 'package:meshdesk_mobile/services/direct_bridge_client.dart';
import 'package:meshdesk_mobile/services/native_bridge.dart';
import 'package:meshdesk_mobile/services/session_stream_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _path = r'C:\Project Files\private\.meshdesk_uploads\img_123456789_42.png';
const _prefix = '请查看我刚从手机上传的本地图片文件：';
const _prompt = '$_prefix$_path\n\nreview this\nand that';

RemoteDevice _phone(String id) => RemoteDevice(
  id: id,
  name: 'fixture',
  mode: ConnectionMode.directBridge,
  endpoint: 'https://test.invalid',
  clientDeviceId: 'phone',
  sharedKey: base64Encode(List.filled(32, 7)),
  createdAt: DateTime.utc(2026),
);

void main() {
  test('user history, queue and generated titles hide only structured upload paths', () {
    final session = AgentSession.fromJson(
      {
        'title': '$_prefix$_path',
        'messages': [
          {'role': 'user', 'content': _prompt},
          {'role': 'assistant', 'content': _prompt},
          {'role': 'user', 'content': 'Example\n$_prompt'},
          {'role': 'user', 'content': '${_prefix}C:\\private\\other.png\n\nuser text'},
          {
            'role': 'user',
            'content':
                'Please inspect the local image I just uploaded from mobile: '
                '/tmp/.meshdesk_uploads/img_77_2.jpg\nPlease analyze this image.',
          },
        ],
      },
      rawQueue: [
        {'id': 'q', 'prompt': _prompt},
      ],
    );
    expect(session.title, isNot(contains('private')));
    expect(session.messages.first.content, contains('img_123456789_42.png'));
    expect(session.messages.first.content, endsWith('\nreview this\nand that'));
    expect(session.messages.first.content, isNot(contains('private')));
    expect(session.serverQueue.single.prompt, session.messages.first.content);
    expect(session.messages[1].content, _prompt);
    expect(session.messages[2].content, 'Example\n$_prompt');
    expect(session.messages[3].content, contains('other.png'));
    expect(session.messages.last.content, contains('img_77_2.jpg'));
    expect(session.messages.last.content, isNot(contains('/tmp/')));
    expect(session.messages.last.content, isNot(contains('Please analyze')));
  });

  test('upload ends before POST acknowledgement and the history name is scoped', () async {
    SharedPreferences.setMockInitialValues({});
    final host = _phone('photo');
    final manager = SessionStreamManager.forDevice(host.id);
    final state = manager.stateOf('A');
    final post = Completer<http.Response>();
    final received = Completer<void>();
    final session = {'id': 'A', 'providerId': 'codex', 'projectAccess': 'chat', 'workdir': '/a'};
    addTearDown(() {
      SessionStreamManager.release(host.id);
      DirectBridgeClient.resetConnectionPool();
    });
    await http.runWithClient(
      () async {
        final client = DirectBridgeClient(host);
        final sending = manager.sendPrompt(
          client: client,
          session: AgentSession.fromJson(session),
          rawText: 'review this\nand that',
          image: PickedImage(name: 'report.png', bytes: Uint8List(1)),
        );
        final uploading = state.statusHint;
        await received.future.timeout(const Duration(seconds: 5));
        await sending;
        expect(state.statusHint, isNot(uploading));
        expect(state.messages.first.content, contains('report.png'));
        final full = await DirectBridgeClient(host).getSession('A');
        expect(full.messages.single.content, state.messages.first.content);
        final other = await DirectBridgeClient(_phone('other')).getSession('A');
        expect(other.messages.single.content, isNot(contains('report.png')));
        expect(other.messages.single.content, isNot(contains('private')));
        session['workdir'] = '/b';
        final replaced = await client.getSession('A');
        expect(replaced.messages.single.content, isNot(contains('report.png')));
        post.complete(http.Response('{}', 409));
        await Future<void>.delayed(Duration.zero);
      },
      () => MockClient((r) async {
        if (r.url.path.endsWith('/upload')) return http.Response(jsonEncode({'path': _path}), 200);
        if (r.method == 'POST') {
          received.complete();
          return post.future;
        }
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'session': {
                ...session,
                'messages': [
                  {'id': 'user', 'role': 'user', 'content': _prompt},
                ],
              },
            }),
          ),
          200,
        );
      }),
    );
  });
}
