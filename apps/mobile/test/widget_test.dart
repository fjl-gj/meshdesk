import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:meshdesk_mobile/l10n/app_strings.dart';
import 'package:meshdesk_mobile/main.dart';
import 'package:meshdesk_mobile/models/remote_device.dart';
import 'package:meshdesk_mobile/screens/system_config_screen.dart';
import 'package:meshdesk_mobile/services/app_preferences.dart';
import 'package:meshdesk_mobile/services/device_repository.dart';
import 'package:meshdesk_mobile/services/link_parser.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('LinkParser', () {
    test('parses official Antigravity remote link with conversation', () {
      final parsed = LinkParser.parse(
        'https://antigravity.google.com/r/inst12345678?p=c%2Fconv999',
      );
      expect(parsed, isNotNull);
      expect(parsed!.mode, ConnectionMode.officialTunnel);
      expect(parsed.instanceId, 'inst12345678');
      expect(parsed.conversationId, 'conv999');
    });

    test('unwraps Google AccountChooser official QR link', () {
      final parsed = LinkParser.parse(
        'https://accounts.google.com/AccountChooser?Email=demo%40gmail.com&continue=https%3A%2F%2Fantigravity.google.com%2Fr%2F293c6df4-v2',
      );
      expect(parsed, isNotNull);
      expect(parsed!.mode, ConnectionMode.officialTunnel);
      expect(parsed.instanceId, '293c6df4-v2');
      expect(parsed.officialProvider, OfficialProvider.antigravity);
    });

    test('parses Codex official remote QR pairing URL', () {
      final parsed = LinkParser.parse(
        'https://chatgpt.com/codex/pair?pairing_code=cdx_987654321&environmentId=env_win01',
      );
      expect(parsed, isNotNull);
      expect(parsed!.mode, ConnectionMode.officialTunnel);
      expect(parsed.officialProvider, OfficialProvider.codex);
      expect(parsed.instanceId, 'env_win01');
      expect(parsed.suggestedName, 'Codex-env_win0');
    });

    test('parses Claude official remote URL', () {
      final parsed = LinkParser.parse('https://claude.ai/code/session_abc12345');
      expect(parsed, isNotNull);
      expect(parsed!.mode, ConnectionMode.officialTunnel);
      expect(parsed.officialProvider, OfficialProvider.claude);
      expect(parsed.instanceId, 'session_abc12345');
    });

    test('parses meshdesk-direct URI with tls and token', () {
      final parsed = LinkParser.parse(
        'meshdesk-direct://100.64.0.12:7890?token=abc&name=chrisfang-lunar-sky&tls=1',
      );
      expect(parsed, isNotNull);
      expect(parsed!.mode, ConnectionMode.directBridge);
      expect(parsed.endpoint, 'https://100.64.0.12:7890');
      expect(parsed.token, 'abc');
      expect(parsed.suggestedName, 'chrisfang-lunar-sky');
    });

    test('parses plain LAN http endpoint as directBridge', () {
      final parsed = LinkParser.parse('http://192.168.1.25:7890/');
      expect(parsed, isNotNull);
      expect(parsed!.mode, ConnectionMode.directBridge);
      expect(parsed.endpoint, 'http://192.168.1.25:7890');
    });

    test('parses meshdesk-pair E2EE pairing URI with relay path', () {
      final parsed = LinkParser.parse(
        'meshdesk-pair://203.0.113.10:19443/r/workbox?code=abc12345&pub=AAAA&name=workbox&tls=0',
      );
      expect(parsed, isNotNull);
      expect(parsed!.needsE2eePairing, isTrue);
      expect(parsed.endpoint, 'http://203.0.113.10:19443/r/workbox');
      expect(parsed.pairCode, 'abc12345');
      expect(parsed.bridgePub, 'AAAA');
    });

    test('rejects invalid input', () {
      expect(LinkParser.parse('not-a-link'), isNull);
    });
  });

  testWidgets('follows system locale and switches cleanly between EN and ZH', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await AppStrings.instance.load();
    final repo = DeviceRepository();
    await repo.load();

    await tester.pumpWidget(MeshDeskApp(repo: repo));
    await tester.pumpAndSettle();

    // Flutter test runner defaults to en_US, so AppLanguage.system renders English.
    expect(find.text('MeshDesk'), findsOneWidget);
    expect(find.text('Sessions'), findsOneWidget);
    expect(find.text('Hosts'), findsOneWidget);
    expect(find.text('Terminal'), findsOneWidget);
    expect(find.text('Hosts'), findsOneWidget);
    expect(find.text('Settings'), findsOneWidget);
    expect(find.text('Scan'), findsOneWidget);
    expect(find.text('Self-Hosted'), findsNothing);
    expect(find.text('Official'), findsNothing);

    // Switching to Chinese updates UI immediately.
    await AppStrings.instance.setLanguage(AppLanguage.zh);
    await tester.pumpAndSettle();
    expect(find.text('主机'), findsOneWidget);
    expect(find.text('设置'), findsOneWidget);
    expect(find.text('自建主机'), findsNothing);
    expect(find.text('官方远控'), findsNothing);

    await AppStrings.instance.setLanguage(AppLanguage.system);
  });

  testWidgets('Settings opens the repository only on tap and offers a fallback', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await AppStrings.instance.load();
    await AppStrings.instance.setLanguage(AppLanguage.en);
    addTearDown(() => AppStrings.instance.setLanguage(AppLanguage.system));
    final repo = DeviceRepository();
    await repo.load();

    const channel = MethodChannel('plugins.flutter.droibit.github.io/custom_tabs');
    const url = 'https://github.com/fjl-gj/meshdesk';
    final messenger = tester.binding.defaultBinaryMessenger;
    final opened = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'launch');
      opened.add(call.arguments['url'] as String);
      if (opened.length == 2) throw PlatformException(code: 'no_browser');
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await tester.pumpWidget(MeshDeskApp(repo: repo));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    final link = find.text('View on GitHub');
    await tester.ensureVisible(link);
    await tester.pumpAndSettle();
    expect(opened, isEmpty);
    await tester.tap(link);
    await tester.pumpAndSettle();
    expect(opened, [url]);

    await AppStrings.instance.setLanguage(AppLanguage.zh);
    await tester.pumpAndSettle();
    final zhLink = find.text('访问 GitHub 仓库');
    await tester.ensureVisible(zhLink);
    await tester.pumpAndSettle();
    await tester.tap(zhLink);
    await tester.pumpAndSettle();
    expect(opened, [url, url]);
    expect(find.text('请用浏览器打开 $url'), findsOneWidget);
  });

  testWidgets('Settings and SystemConfig fit on a single phone screen without scrolling', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await AppStrings.instance.load();
    await AppStrings.instance.setLanguage(AppLanguage.zh);
    final repo = DeviceRepository();
    await repo.load();

    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.padding = const FakeViewPadding(top: 40, bottom: 20);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.view.resetPadding();
    });

    await tester.pumpWidget(MeshDeskApp(repo: repo));
    await tester.pumpAndSettle();

    // Open Settings tab and verify zero vertical scroll overflow.
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    expect(find.text('设置'), findsNWidgets(2)); // AppBar + bottom dock
    final settingsScroll = tester.state<ScrollableState>(
      find.descendant(
        of: find.byType(ListView),
        matching: find.byType(Scrollable),
      ).last,
    );
    expect(settingsScroll.position.maxScrollExtent, 0.0);

    // Open SystemConfigScreen and verify zero vertical scroll overflow.
    await tester.tap(find.text('通用、动线与缓存'));
    await tester.pumpAndSettle();
    expect(find.byType(SystemConfigScreen), findsOneWidget);
    final configScroll = tester.state<ScrollableState>(
      find.descendant(
        of: find.byType(SystemConfigScreen),
        matching: find.byType(Scrollable),
      ),
    );
    expect(configScroll.position.maxScrollExtent, 0.0);

    final prefs = AppPreferences.instance;
    expect(prefs.keepWatching, isFalse);
    await tester.tap(find.text('常驻'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(prefs.keepWatching, isFalse);
    await tester.tap(find.text('常驻'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('开启'));
    await tester.pumpAndSettle();
    expect(prefs.keepWatching, isTrue);
    await tester.tap(find.text('仅星标'));
    await tester.pumpAndSettle();
    expect(prefs.backgroundTasks, isFalse);
    expect(prefs.keepWatching, isFalse);
    await tester.tap(find.text('运行中'));
    await tester.pumpAndSettle();
    expect(prefs.backgroundTasks, isTrue);
    expect(prefs.keepWatching, isFalse);

    await AppStrings.instance.setLanguage(AppLanguage.system);
  });
}
