import 'dart:ui' as ui;

import 'package:flutter/services.dart' show FontLoader, rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshdesk_mobile/app_theme.dart';
import 'package:meshdesk_mobile/l10n/app_strings.dart';
import 'package:meshdesk_mobile/models/bridge_models.dart';
import 'package:meshdesk_mobile/models/remote_device.dart';
import 'package:meshdesk_mobile/services/workspace_catalog.dart';
import 'package:meshdesk_mobile/widgets/agent_brand_logo.dart';
import 'package:meshdesk_mobile/widgets/agent_portrait.dart';
import 'package:meshdesk_mobile/widgets/create_session_sheet.dart';
import 'package:meshdesk_mobile/widgets/gradient_button.dart';
import 'package:meshdesk_mobile/widgets/session_row_tile.dart';
import 'package:meshdesk_mobile/widgets/workspace_cards.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await AppStrings.instance.setLanguage(AppLanguage.zh);
    for (final (family, file) in [('Inter', 'Inter'), ('MiSans', 'MiSans-Regular')]) {
      await (FontLoader(family)..addFont(rootBundle.load('assets/fonts/$file.ttf'))).load();
    }
  });
  const ids = ['codex', 'claude', 'gemini', 'dsh', 'antigravity'];
  final providers = [
    for (final id in ids)
      AgentProviderInfo(id: id, name: providerShortLabel(id), available: true, hasCli: true),
  ];
  final art = find.byType(AgentPortrait);
  final action = find.byType(GradientActionButton);
  final host = RemoteDevice(
    id: 'test',
    name: 'Studio',
    mode: ConnectionMode.directBridge,
    endpoint: 'https://offline.invalid',
    createdAt: DateTime.utc(2026),
  );

  test('portraits resolve only known providers or a multi-agent client’s explicit model', () {
    expect(AgentPersona.forAgent('chatgpt'), AgentPersona.dragon);
    expect(AgentPersona.forAgent('dsh'), AgentPersona.whale);
    expect(AgentPersona.forAgent('antigravity'), isNull);
    expect(AgentPersona.forAgent('antigravity', model: 'Gemini 3 Pro'), AgentPersona.star);
    expect(AgentPersona.forAgent('opencode', model: 'anthropic/claude-sonnet'), AgentPersona.daisy);
    expect(AgentPersona.forAgent('workbuddy', model: 'deepseek-v3'), AgentPersona.whale);
    expect(AgentPersona.forAgent('custom', model: 'gpt-5'), isNull);
    expect(AgentPersona.forAgent('opencode', model: 'not-gemini'), isNull);
  });

  test('offline artwork has four separate in-bounds windows with the expected resolution', () async {
    final asset = await rootBundle.load(AgentPortrait.asset);
    final codec = await ui.instantiateImageCodec(asset.buffer.asUint8List());
    final image = (await codec.getNextFrame()).image;
    expect(image.width, 1254);
    expect(image.height, 1254);
    final windows = <Rect>[];
    for (final item in AgentPersona.values) {
      final window = Rect.fromLTWH(item.left, item.top, 592, 592);
      expect(window.right, lessThanOrEqualTo(image.width));
      expect(window.bottom, lessThanOrEqualTo(image.height));
      expect(windows.any(window.overlaps), isFalse);
      windows.add(window);
    }
    expect(windows, hasLength(4));
    image.dispose();
    codec.dispose();
  });

  void screen(WidgetTester t, double width) {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = Size(width, 760);
    addTearDown(t.view.reset);
  }

  for (final dark in [false, true]) {
    final theme = dark ? AppTheme.dark() : AppTheme.light();
    testWidgets(
      'agent selection moves the guide and preserves the actual creation target, dark=$dark',
      (t) async {
        screen(t, 360);
        CreateSessionInput? result;
        await t.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () async {
                    result = await showModalBottomSheet<CreateSessionInput>(
                      context: context,
                      isScrollControlled: true,
                      builder: (_) => CreateSessionSheet(providers: providers, defaultWorkdir: '/repo'),
                    );
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        );
        await t.tap(find.text('open'));
        await t.pumpAndSettle();
        final first = t.getRect(action);
        for (final id in ['codex', 'claude', 'dsh', 'antigravity', 'gemini']) {
          await t.tap(find.text(providerShortLabel(id)));
          await t.pumpAndSettle();
          expect(t.getRect(action), first);
          expect(find.byType(AgentBrandLogo), findsNWidgets(providers.length));
          if (id == 'antigravity') {
            expect(art, findsNothing);
            continue;
          }
          expect(t.widget<AgentPortrait>(art).persona, AgentPersona.forAgent(id));
          final bounds = t.getRect(art);
          expect(bounds.bottom, closeTo(first.top, 0.1));
          expect(bounds.overlaps(t.getRect(find.text('自定义会话标题'))), isFalse);
          expect(bounds.right, lessThan(first.right));
          expect(t.takeException(), isNull);
        }
        await t.tap(action);
        await t.pumpAndSettle();
        expect(result?.providerId, 'gemini');
        expect(result?.originForm, 'cli');
        expect(result?.workdir, '/repo');
      },
    );

    testWidgets('no portrait competes with title entry, keyboard or a disabled action, dark=$dark', (
      t,
    ) async {
      screen(t, 320);
      Future<void> draw(String path, {double scale = 1, double keyboard = 0}) async {
        await t.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: MediaQuery(
                data: MediaQueryData(
                  size: const Size(320, 760),
                  textScaler: TextScaler.linear(scale),
                  viewInsets: EdgeInsets.only(bottom: keyboard),
                ),
                child: CreateSessionSheet(
                  key: ValueKey((path, scale, keyboard)),
                  providers: providers,
                  defaultWorkdir: path,
                ),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
      }

      await draw('');
      expect(art, findsNothing);
      expect(t.widget<GradientActionButton>(action).onTap, isNull);
      await draw('/repo', scale: 1.6);
      expect(art, findsNothing);
      expect(t.widget<GradientActionButton>(action).onTap, isNotNull);
      await draw('/repo', keyboard: 280);
      expect(art, findsNothing);
      await draw('/repo');
      expect(art, findsOneWidget);
      await t.tap(find.text('自定义会话标题'));
      await t.pumpAndSettle();
      expect(art, findsNothing);
      expect(find.byType(EditableText), findsNWidgets(2));
    });

    testWidgets(
      'running portrait changes with selection and never intercepts tap or long press, dark=$dark',
      (t) async {
        screen(t, 360);
        HostedSession? tapped, menu;
        final list = [
          for (final id in ['codex', 'claude'])
            CatalogRow(
              HostedSession(
                host,
                AgentSession.fromJson({
                  'id': id,
                  'providerId': id,
                  'originForm': 'cli',
                  'workdir': '/repo',
                  'title': '任务 $id',
                  'projectAccess': 'chat',
                  'model': 'local',
                }),
              ),
              pinned: false,
              watched: false,
              running: true,
            ),
        ];
        await t.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: RunningDeck(
                rows: list,
                multiHost: false,
                onOpen: (row) => tapped = row,
                onActions: (row) => menu = row,
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        expect(t.widget<AgentPortrait>(art).persona, AgentPersona.dragon);
        for (final e in find.byType(Text).evaluate()) {
          expect(t.getRect(art).overlaps(t.getRect(find.byWidget(e.widget))), isFalse);
        }
        await t.tapAt(t.getCenter(art));
        await t.pumpAndSettle();
        expect(tapped, same(list.first.item));
        await t.tap(find.byKey(const ValueKey('next_running')));
        await t.pumpAndSettle();
        expect(t.widget<AgentPortrait>(art).persona, AgentPersona.daisy);
        await t.longPressAt(t.getCenter(art));
        await t.pumpAndSettle();
        expect(menu, same(list.last.item));
        expect(t.takeException(), isNull);
      },
    );
  }
}
