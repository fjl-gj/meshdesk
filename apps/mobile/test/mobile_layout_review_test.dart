import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshdesk_mobile/app_theme.dart';
import 'package:meshdesk_mobile/l10n/app_strings.dart';
import 'package:meshdesk_mobile/models/bridge_models.dart';
import 'package:meshdesk_mobile/models/remote_device.dart';
import 'package:meshdesk_mobile/screens/settings_screen.dart';
import 'package:meshdesk_mobile/screens/main_shell_screen.dart';
import 'package:meshdesk_mobile/services/relay_repository.dart';
import 'package:meshdesk_mobile/widgets/floating_dock_bar.dart';
import 'package:meshdesk_mobile/widgets/project_session_group.dart';
import 'package:meshdesk_mobile/screens/system_config_screen.dart';
import 'package:meshdesk_mobile/screens/terminal_session_screen.dart';
import 'package:meshdesk_mobile/services/approval_center.dart';
import 'package:meshdesk_mobile/services/bridge_event_bus.dart';
import 'package:meshdesk_mobile/services/direct_bridge_client.dart';
import 'package:meshdesk_mobile/services/device_repository.dart';
import 'package:meshdesk_mobile/services/link_parser.dart';
import 'package:meshdesk_mobile/services/native_bridge.dart';
import 'package:meshdesk_mobile/services/session_summary_cache.dart';
import 'package:meshdesk_mobile/widgets/add_device_sheet.dart';
import 'package:meshdesk_mobile/widgets/device_card.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const link =
    'meshdesk-pair://demo.example.com/r/example?code=test-only&pub=example&name=workbox';

Widget shell(Widget body, bool dark) => ShadApp.custom(
  theme: AppTheme.shadLight(),
  darkTheme: AppTheme.shadDark(),
  themeMode: dark ? ThemeMode.dark : ThemeMode.light,
  appBuilder: (_) => MaterialApp(
    theme: dark ? AppTheme.dark() : AppTheme.light(),
    builder: (_, child) => ShadAppBuilder(child: child!),
    home: body,
  ),
);

void viewport(WidgetTester t, Size size, double scale) {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = size;
  t.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(() {
    t.view.reset();
    t.platformDispatcher.clearTextScaleFactorTestValue();
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'new notifications carry the binding and keep scoped native ids intact',
    () {
      const link = SessionLink('agy_~cli~session:1', 'pc:home', 'pair:second');
      final parsed = SessionLink.parse(link.encode())!;
      expect(parsed.sessionId, link.sessionId);
      expect(parsed.deviceId, link.deviceId);
      expect(parsed.clientDeviceId, link.clientDeviceId);
      expect(parsed.matchesPairing('pc:home', 'pair:second'), isTrue);
      expect(parsed.matchesPairing('pc:home', 'pair:first'), isFalse);
      expect(parsed.matchesPairing('other', 'pair:second'), isFalse);
      expect(
        SessionLink.parse('md1:host:old')!.matchesPairing('host', 'new'),
        isFalse,
      );
      expect(SessionLink.parse('old')!.matchesPairing('host', 'new'), isFalse);
      expect(SessionLink.parse('md2:host::old'), isNull);
      expect(SessionLink.parse('md2:host:bad'), isNull);
      expect(SessionLink.parse('md1:host:old')!.clientDeviceId, isNull);
    },
  );
  test(
    'project access event discards pending approvals even when offline',
    () async {
      const id = 'approval-screen-test';
      final center = ApprovalCenter.forDevice(id);
      center.setPaused(true);
      center.attachDevice(
        RemoteDevice(
          id: id,
          name: id,
          mode: ConnectionMode.directBridge,
          endpoint: 'https://demo.example.com',
          createdAt: DateTime.now(),
          clientDeviceId: 'a',
          sharedKey: 'fake',
        ),
      );
      addTearDown(() {
        ApprovalCenter.release(id);
        BridgeEventBus.release(id);
      });
      center.setItemsForTest([
        PendingApproval.fromJson({'id': 'pending'}),
      ]);
      BridgeEventBus.forDevice(id)
          .emitForTest(const BridgeHubEvent(type: 'project_access_changed'));
      await Future<void>.delayed(Duration.zero);
      expect(center.items, isEmpty);
    },
  );

  testWidgets('terminal keeps controls above a landscape keyboard', (t) async {
    viewport(t, const Size(640, 360), 1.3);
    final host = RemoteDevice(
      id: 'terminal',
      name: 'Terminal',
      mode: ConnectionMode.directBridge,
      endpoint: 'https://demo.example.com',
      createdAt: DateTime.now(),
    );
    await t.pumpWidget(
      shell(
        TerminalSessionScreen.bridge(
          client: DirectBridgeClient(host),
          title: 'Long host name ' * 8,
          initialCwd: '/directory/' * 6,
        ),
        true,
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('Ctrl+C'), findsOneWidget);
    await t.tap(find.byType(TextField));
    t.view.viewInsets = const FakeViewPadding(bottom: 170);
    await t.pumpAndSettle();
    expect(t.getBottomRight(find.byType(TextField)).dy, lessThanOrEqualTo(190));
    await t.tap(find.byTooltip('快捷键'));
    await t.pumpAndSettle();
    expect(find.text('Ctrl+C'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  setUpAll(() async {
    final manifest =
        jsonDecode(await rootBundle.loadString('FontManifest.json')) as List;
    for (final family in manifest) {
      if (![
        'Inter',
        'MiSans',
        'JetBrainsMono',
        'MaterialIcons',
      ].contains(family['family'])) {
        continue;
      }
      final loader = FontLoader(family['family']);
      loader.addFont(rootBundle.load(family['fonts'].first['asset']));
      await loader.load();
    }
  });
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppStrings.instance.setLanguage(AppLanguage.zh);
  });

  test(
    'same PC keeps its cache on address change and drops it on re-pair',
    () async {
      final repo = DeviceRepository();
      await repo.load();
      final prefs = await SharedPreferences.getInstance();
      final parsed = LinkParser.parse(link)!;
      final first = await repo.addOrUpdateFromParsed(
        parsed,
        clientDeviceId: 'old',
        sharedKey: 'old-key',
      );
      await SessionSummaryCache.save(first.id, [], clientId: 'old');
      await SessionSummaryCache.saveTurns(prefs, first.id, 'old', 3, {'a'});
      final updated = await repo.addOrUpdateFromParsed(
        LinkParser.parse(link.replaceFirst('demo.', 'other.'))!,
      );
      expect(updated.id, first.id);
      expect(SessionSummaryCache.readTurns(prefs, first.id, 'old')?.cursor, 3);
      expect(prefs.containsKey('meshdesk_sessions_${first.id}'), isTrue);
      final next = await repo.addOrUpdateFromParsed(
        parsed,
        clientDeviceId: 'new',
        sharedKey: 'new-key',
      );
      expect(next.id, first.id);
      expect(SessionSummaryCache.readTurns(prefs, first.id, 'old'), isNull);
      expect(prefs.containsKey('meshdesk_sessions_${first.id}'), isFalse);
      await SessionSummaryCache.saveTurns(prefs, next.id, 'new', 4, {'b'});
      await SessionSummaryCache.forgetTurns(first.id, previousClient: 'old');
      expect(SessionSummaryCache.readTurns(prefs, next.id, 'new')?.cursor, 4);
    },
  );

  for (final (size, keyboard, scale, dark) in [
    (const Size(360, 640), 280.0, 1.0, false),
    (const Size(320, 640), 250.0, 1.3, true),
    (const Size(640, 360), 170.0, 1.0, true),
    (const Size(390, 844), 300.0, 1.6, false),
    (const Size(430, 900), 320.0, 1.3, true),
  ]) {
    testWidgets('pairing and manual details above keyboard $size x$scale', (
      t,
    ) async {
      viewport(t, size, scale);
      await t.pumpWidget(
        shell(
          Scaffold(
            body: Builder(
              builder: (ctx) => TextButton(
                onPressed: () => showModalBottomSheet<AddDeviceResult>(
                  context: ctx,
                  isScrollControlled: true,
                  backgroundColor: Colors.transparent,
                  builder: (_) => const AddDeviceSheet(
                    initialRaw: link,
                    expectedHostId: 'another',
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
          dark,
        ),
      );
      await t.tap(find.text('open'));
      await t.pumpAndSettle();
      expect(find.byType(TextField), findsOneWidget);
      expect(find.textContaining('test-only'), findsNothing);
      await t.tap(find.byType(TextField));
      t.view.viewInsets = FakeViewPadding(bottom: keyboard);
      await t.pumpAndSettle();
      final save = find.text('安全配对并保存');
      await t.ensureVisible(save);
      await t.pumpAndSettle();
      expect(
        t.getBottomRight(save).dy,
        lessThanOrEqualTo(size.height - keyboard),
      );
      await t.tap(save);
      await t.pumpAndSettle();
      expect(find.textContaining('不匹配'), findsOneWidget);
      final edit = find.text('编辑详情');
      await t.ensureVisible(edit);
      await t.pumpAndSettle();
      await t.tap(edit);
      await t.pumpAndSettle();
      expect(find.byType(TextField), findsNWidgets(3));
      expect(find.text('从剪贴板粘贴'), findsOneWidget);
      await t.ensureVisible(save);
      await t.pumpAndSettle();
      expect(
        t.getBottomRight(save).dy,
        lessThanOrEqualTo(size.height - keyboard),
      );
      expect(t.takeException(), isNull);
    });
  }
  testWidgets(
    'project expands to reveal the full path without stealing the create action',
    (t) async {
      viewport(t, const Size(360, 640), 1);
      const path =
          r'E:\apps\projects\a-very-long-project-directory\packages\server';
      var expanded = false;
      var created = 0;
      await t.pumpWidget(
        shell(
          Scaffold(
            body: StatefulBuilder(
              builder: (_, setState) => ListView(
                children: [
                  ProjectHeading(
                    name: 'server',
                    detail: path,
                    count: 119,
                    expanded: expanded,
                    pinned: false,
                    running: false,
                    onCreate: () => created++,
                    onToggle: () => setState(() => expanded = !expanded),
                  ),
                ],
              ),
            ),
          ),
          false,
        ),
      );
      final detail = find.text(path);
      final shortHeight = t.getSize(detail).height;
      expect(t.widget<Text>(detail).maxLines, 1);
      await t.tap(find.byIcon(Icons.add));
      await t.pump();
      expect(created, 1);
      expect(expanded, isFalse);
      await t.tap(find.text('server'));
      await t.pumpAndSettle();
      expect(t.widget<Text>(detail).maxLines, isNull);
      expect(t.getSize(detail).height, greaterThan(shortHeight));
      expect(t.takeException(), isNull);
    },
  );

  for (final language in [AppLanguage.en, AppLanguage.zh]) {
    for (final (size, scale) in [
      (const Size(320, 568), 1.35),
      (const Size(360, 760), 1.0),
      (const Size(412, 915), 1.0),
      (const Size(640, 360), 1.35),
      (const Size(360, 640), 2.0),
    ]) {
      testWidgets('first-run pairing in Hosts and Sessions $size x$scale $language', (t) async {
        viewport(t, size, scale);
        t.view.viewPadding = const FakeViewPadding(top: 24, bottom: 10);
        t.view.padding = const FakeViewPadding(top: 24, bottom: 10);
        final initial = AppStrings.instance.language;
        addTearDown(() => AppStrings.instance.setLanguage(initial));
        await AppStrings.instance.setLanguage(language);
        final repo = DeviceRepository();
        await repo.load();
        final dark = language == AppLanguage.en;
        await t.pumpWidget(shell(MainShellScreen(deviceRepo: repo, relayRepo: RelayRepository()), dark));
        await t.pumpAndSettle();
        final dock = find.byType(FloatingDockBar);
        for (final tab in ['hosts', 'sessions']) {
          if (tab == 'sessions') {
            await t.tap(find.descendant(of: dock, matching: find.text(S.t('会话', 'Sessions'))));
            await t.pumpAndSettle();
          }
          final cta = find.text(S.t('扫码连接主机', 'Scan QR to connect'));
          final paste = find.text(S.t('粘贴配对链接', 'Paste a pairing link'));
          final button = find.ancestor(of: cta, matching: find.byType(FilledButton));
          expect(t.getBottomLeft(button).dy, lessThan(t.getTopLeft(dock).dy));
          expect(cta.hitTestable(), findsOneWidget);
          await t.ensureVisible(paste);
          await t.pumpAndSettle();
          await t.tap(paste);
          await t.pumpAndSettle();
          expect(find.byType(AddDeviceSheet), findsOneWidget);
          await t.enterText(find.byType(TextField).first, link);
          await t.pumpAndSettle();
          final submit = find.text(S.t('安全配对并保存', 'Pair & Save'));
          await t.ensureVisible(submit);
          await t.pumpAndSettle();
          expect(submit.hitTestable(), findsOneWidget);
          Navigator.of(t.element(submit)).pop();
          await t.pumpAndSettle();
          expect(repo.devices, isEmpty);
          expect(t.takeException(), isNull);
        }
        await t.pumpWidget(const SizedBox.shrink());
      });
    }

    testWidgets('settings and navigation align at phone width $language', (
      t,
    ) async {
      viewport(t, const Size(360, 720), 1);
      await AppStrings.instance.setLanguage(language);
      final repo = DeviceRepository();
      await repo.load();
      await t.pumpWidget(
        shell(
          MainShellScreen(deviceRepo: repo, relayRepo: RelayRepository()),
          language == AppLanguage.en,
        ),
      );
      await t.pumpAndSettle();
      final dock = find.byType(FloatingDockBar);
      final zh = language == AppLanguage.zh;
      final settings = find.descendant(
        of: dock,
        matching: find.text(zh ? '设置' : 'Settings'),
      );
      await t.tap(settings);
      await t.pumpAndSettle();
      final page = find.byType(SettingsScreen);
      final list = find
          .descendant(of: page, matching: find.byType(ListView))
          .first;
      expect(
        t.getBottomLeft(list).dy,
        lessThanOrEqualTo(t.getTopLeft(dock).dy),
      );
      final left = t.getTopLeft(find.text(zh ? '语音助手' : 'Voice Assistant')).dx;
      for (final name in zh ? ['外观主题', '显示语言'] : ['Theme', 'Language']) {
        expect(t.getTopLeft(find.text(name)).dx, closeTo(left, 1));
      }
      await t.tap(
        find.descendant(of: dock, matching: find.text(zh ? '会话' : 'Sessions')),
      );
      await t.pumpAndSettle();
      expect(page, findsNothing);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('host and settings wrap on narrow screens $language', (
      t,
    ) async {
      viewport(t, const Size(320, 640), 1.5);
      await AppStrings.instance.setLanguage(language);
      final repo = DeviceRepository();
      await repo.load();
      final device = RemoteDevice(
        id: 'demo',
        name: 'development machine with a very long name',
        mode: ConnectionMode.directBridge,
        endpoint: 'https://demo.example.com/r/hidden?token=private',
        createdAt: DateTime.now(),
        note: 'Work laptop · 办公电脑',
        pinned: true,
      );
      for (final body in [
        Scaffold(
          body: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              DeviceCard(
                device: device,
                online: false,
                connectionIssue:
                    'Check pairing and device time before trying again',
                onConnect: () {},
                onTogglePin: () {},
                onEdit: () {},
                onCopyLink: () {},
                onDelete: () {},
                onUnbind: () {},
              ),
            ],
          ),
        ),
        SettingsScreen(repo: repo, embedded: true),
        const SystemConfigScreen(),
      ]) {
        await t.pumpWidget(shell(body, language == AppLanguage.en));
        await t.pumpAndSettle();
        expect(find.textContaining('private'), findsNothing);
        await t.drag(find.byType(ListView).first, const Offset(0, -950));
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
      }
    });
  }
}
