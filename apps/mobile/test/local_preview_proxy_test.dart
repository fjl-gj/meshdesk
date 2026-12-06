import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshdesk_mobile/app_theme.dart';
import 'package:meshdesk_mobile/models/bridge_models.dart';
import 'package:meshdesk_mobile/services/direct_bridge_client.dart';
import 'package:meshdesk_mobile/services/local_preview_proxy.dart';
import 'package:meshdesk_mobile/widgets/chat_bubble.dart';

void main() {
  test('LocalhostPreviewTarget parses valid loopback URLs and blocks 7890/privileged ports', () {
    expect(LocalhostPreviewTarget.tryParse('http://127.0.0.1:7890/ui'), isNull);
    expect(LocalhostPreviewTarget.tryParse('http://127.0.0.1:22/'), isNull);
    expect(LocalhostPreviewTarget.tryParse('https://meshdeskai.com'), isNull);

    final t1 = LocalhostPreviewTarget.tryParse('http://127.0.0.1:8788/app?lang=zh');
    expect(t1, isNotNull);
    expect(t1!.port, 8788);
    expect(t1.pathAndQuery, '/app?lang=zh');

    final found = LocalhostPreviewTarget.extractFromText(
      '已启动预览：`http://127.0.0.1:8788/`，后台在 http://127.0.0.1:7890/ui，另有 http://localhost:3000/home',
    );
    expect(found.map((e) => e.port).toList(), [8788, 3000]);
  });

  test('LocalPreviewProxy serves HTTP traffic through injected forwarder', () async {
    final prevOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    try {
      final uri = await LocalPreviewProxy.instance.startWithForwarder(
        deviceKey: 'dev1',
        remotePort: 8788,
        initialPathAndQuery: '/hello?x=1',
        forwarder: ({
          required int port,
          required String method,
          required String path,
          required Map<String, String> headers,
          required String bodyBase64,
        }) async {
          expect(port, 8788);
          expect(method, 'GET');
          expect(path, '/hello?x=1');
          return PreviewProxyResponse(
            status: 200,
            headers: const {'Content-Type': 'text/plain; charset=utf-8'},
            bodyBytes: utf8.encode('E2EE_PREVIEW_OK'),
          );
        },
      );

      final client = HttpClient();
      try {
        final req = await client.getUrl(uri);
        final resp = await req.close();
        final body = await resp.transform(utf8.decoder).join();
        expect(resp.statusCode, 200);
        expect(body, 'E2EE_PREVIEW_OK');
      } finally {
        client.close(force: true);
        await LocalPreviewProxy.instance.stop();
      }
    } finally {
      HttpOverrides.global = prevOverrides;
    }
  });

  testWidgets('ChatBubble shows Preview chip for localhost URLs and invokes callback', (tester) async {
    String? openedUrl;
    final msg = ChatMessage(
      id: 'p1',
      role: 'assistant',
      content: '本地页面已启动，请访问 `http://127.0.0.1:8788/` 验收。',
      createdAt: DateTime(2026, 12, 6),
    );
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: ListView(
          children: [
            ChatBubble(
              message: msg,
              onOpenLocalPreview: (u) => openedUrl = u,
            ),
          ],
        ),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.textContaining(':8788'), findsAtLeastNWidgets(1));
    await tester.tap(find.textContaining('8788').last);
    await tester.pump();
    expect(openedUrl, 'http://127.0.0.1:8788/');
  });
}
