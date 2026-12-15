import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:meshdesk_mobile/app_theme.dart';
import 'package:meshdesk_mobile/models/remote_device.dart';
import 'package:meshdesk_mobile/models/remote_qr_models.dart';
import 'package:meshdesk_mobile/widgets/remote_qr_relay_sheet.dart';

void main() {
  test('ScreenQRScanResult and WeixinRemoteStatus parse JSON cleanly', () {
    final scan = ScreenQRScanResult.fromJson({
      'capturedAt': '2026-12-15T10:00:00Z',
      'screenWidth': 1920,
      'screenHeight': 1080,
      'codes': [
        {
          'index': 1,
          'content': 'https://cloud.tencent.com/login?k=1',
          'kind': 'oauth_url',
          'label': '平台登录授权链接',
          'isUrl': true,
        },
      ],
    });
    expect(scan.codes.length, 1);
    expect(scan.codes.first.kind, 'oauth_url');
    expect(scan.codes.first.isUrl, isTrue);

    final wx = WeixinRemoteStatus.fromJson({
      'state': 'qr_waiting',
      'connected': false,
      'qrUrl': 'https://liteapp.weixin.qq.com/q/7GiQu1?qrcode=abc&bot_type=3',
    });
    expect(wx.state, 'qr_waiting');
    expect(wx.qrUrl, contains('liteapp.weixin.qq.com'));
  });

  testWidgets('RemoteQrRelaySheet renders Screen QR scan and WeChat ClawBot tabs cleanly', (tester) async {
    final device = RemoteDevice(
      id: 'pc-1',
      name: 'WorkPC',
      endpoint: 'http://127.0.0.1:7890',
      mode: ConnectionMode.directBridge,
      sharedKey: 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=',
      createdAt: DateTime(2026, 12, 15),
    );

    await tester.pumpWidget(
      ShadApp.custom(
        themeMode: ThemeMode.dark,
        darkTheme: AppTheme.shadDark(),
        appBuilder: (ctx) => MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(
            body: RemoteQrRelaySheet(
              device: device,
              onScan: () async => const ScreenQRScanResult(
                capturedAt: '2026-12-15T10:00:00Z',
                screenWidth: 1920,
                screenHeight: 1080,
                codes: [
                  DetectedScreenQR(
                    index: 1,
                    content: 'https://cloud.tencent.com/login?k=1',
                    kind: 'oauth_url',
                    label: '平台登录授权链接',
                    isUrl: true,
                  ),
                ],
              ),
              onWeixinStatus: () async => const WeixinRemoteStatus(
                state: 'qr_waiting',
                connected: false,
                qrUrl: 'https://liteapp.weixin.qq.com/q/7GiQu1?qrcode=abc&bot_type=3',
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Trigger screen QR scan
    await tester.tap(find.textContaining('Scan Remote PC Screen').evaluate().isNotEmpty
        ? find.textContaining('Scan Remote PC Screen')
        : find.textContaining('抓取电脑屏幕二维码'));
    await tester.pumpAndSettle();
    expect(find.textContaining('cloud.tencent.com'), findsOneWidget);

    // Switch to WeChat ClawBot tab
    await tester.tap(find.textContaining('ClawBot'));
    await tester.pumpAndSettle();
    expect(find.textContaining('ClawBot'), findsWidgets);
  });
}
