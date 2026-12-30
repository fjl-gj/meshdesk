import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart' show FontLoader, rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshdesk_mobile/app_theme.dart';
import 'package:meshdesk_mobile/l10n/app_strings.dart';
import 'package:meshdesk_mobile/models/bridge_models.dart';
import 'package:meshdesk_mobile/models/remote_device.dart';
import 'package:meshdesk_mobile/screens/workspace_browser.dart';
import 'package:meshdesk_mobile/services/session_summary_cache.dart';
import 'package:meshdesk_mobile/services/workspace_catalog.dart';
import 'package:meshdesk_mobile/widgets/device_card.dart';
import 'package:meshdesk_mobile/widgets/mesh_visuals.dart';
import 'package:meshdesk_mobile/widgets/project_session_group.dart';
import 'package:meshdesk_mobile/widgets/provider_workspace_section.dart';
import 'package:meshdesk_mobile/widgets/session_row_tile.dart';
import 'package:meshdesk_mobile/widgets/workspace_cards.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await AppStrings.instance.setLanguage(AppLanguage.zh);
    for (final (family, file) in [
      ('Inter', 'Inter'),
      ('MiSans', 'MiSans-Regular'),
      ('JetBrainsMono', 'JetBrainsMono-Regular'),
    ]) {
      await (FontLoader(family)..addFont(rootBundle.load('assets/fonts/$file.ttf'))).load();
    }
  });

  final host = RemoteDevice(
    id: 'fixture',
    name: 'Studio QA 103',
    mode: ConnectionMode.directBridge,
    endpoint: 'https://relay.meshdeskai.com',
    createdAt: DateTime.utc(2026),
  );
  CatalogRow item(String provider, String origin, [String suffix = '']) => CatalogRow(
    HostedSession(
      host,
      AgentSession.fromJson({
        'id': '$provider-$origin$suffix',
        'title': '检查深浅色布局',
        'providerId': provider,
        'originForm': origin,
        'projectAccess': 'chat',
        'projectName': 'MeshDesk Go',
        'workdir': '/workspace/MeshDesk Go',
      }),
    ),
    running: true,
    pinned: false,
    watched: false,
  );
  final active = item('antigravity', 'cli');
  final sources = [active, item('antigravity', 'desktop'), item('qa103', 'cli')];

  for (final dark in [false, true]) {
    Future<void> draw(
      WidgetTester t,
      Widget child, {
      double width = 360,
      double scale = 1,
      bool scroll = true,
    }) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = Size(width, 800);
      addTearDown(t.view.reset);
      await t.pumpWidget(
        MaterialApp(
          theme: dark ? AppTheme.dark() : AppTheme.light(),
          builder: (context, navigator) => MediaQuery(
            data: MediaQueryData(size: Size(width, 800), textScaler: TextScaler.linear(scale)),
            child: navigator!,
          ),
          home: scroll ? Scaffold(body: SingleChildScrollView(child: child)) : child,
        ),
      );
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
    }

    testWidgets('task art stays outside all copy, dark=$dark', (t) async {
      for (final width in [360.0, 390.0, 430.0]) {
        await draw(
          t,
          RunningDeck(rows: [active], multiHost: true, onOpen: (_) {}, onActions: (_) {}),
          width: width,
        );
        final art = t.getRect(find.byType(OrbitArt));
        for (final text in find.byType(Text).evaluate()) {
          expect(t.getRect(find.byWidget(text.widget)).right, lessThanOrEqualTo(art.left));
        }
        expect(find.textContaining('可对话'), findsOneWidget);
      }
    });
    testWidgets(
      'projects start at the first group and all sources remain selectable in Filter, dark=$dark',
      (t) async {
        await SessionSummaryCache.save(host.id, [
          for (final row in sources) row.session,
          item('antigravity', 'cli', '-second').session,
        ]);
        final filter = find.byKey(const ValueKey('workspace_scope'));
        for (final (width, scale) in [(360.0, 1.0), (390.0, 1.0), (320.0, 1.5)]) {
          await draw(
            t,
            WorkspaceBrowser(devices: [host], embedded: true),
            width: width,
            scale: scale,
            scroll: false,
          );
          final groups = find.byType(ProviderHeading);
          expect(groups, findsNWidgets(3));
          expect(
            t.getTopLeft(groups.first).dy - t.getTopLeft(find.byType(CustomScrollView)).dy,
            closeTo(0, .1),
          );
          expect(find.byType(ProjectFolderIcon), findsNWidgets(3));
          for (final row in sources) {
            await t.tap(filter);
            await t.pumpAndSettle();
            expect(find.text('1 个项目 · 2 个会话'), findsOneWidget);
            final choice = find.widgetWithText(ListTile, scopeLabel(row.scope));
            await t.ensureVisible(choice);
            await t.pumpAndSettle();
            await t.tap(choice);
            await t.pumpAndSettle();
            expect(groups, findsNothing);
            expect(t.widget<ProjectHeading>(find.byType(ProjectHeading)).count, row == active ? 2 : 1);
            final label = find.descendant(of: filter, matching: find.byType(Text));
            expect(t.widget<Text>(label).semanticsLabel, scopeLabel(row.scope));
            expect(t.widget<Text>(label).data, endsWith(originName(row.scope.origin)));
            final text = find.descendant(of: label, matching: find.byType(RichText));
            expect(t.renderObject<RenderParagraph>(text).didExceedMaxLines, isFalse);
          }
          await t.tap(filter);
          await t.pumpAndSettle();
          await t.tap(find.text('全部来源'));
          await t.pumpAndSettle();
          expect(groups, findsNWidgets(3));
          expect(t.takeException(), isNull);
        }
      },
    );
    testWidgets('recent metadata keeps agent and origin together, dark=$dark', (t) async {
      await draw(
        t,
        SessionRowTile(session: active.session, hostLabel: host.name, workspace: true, onTap: () {}),
      );
      final agent = find.textContaining('AGY CLI');
      final project = find.textContaining('MeshDesk Go');
      expect(t.getCenter(agent).dy, t.getCenter(project).dy);
      for (final part in [agent, project]) {
        expect(t.renderObject<RenderParagraph>(part).didExceedMaxLines, isFalse);
        expect(t.getSize(part).height, lessThan(22));
      }
    });
    testWidgets('relay name uses remaining width beside enter and retry, dark=$dark', (t) async {
      var count = 0;
      for (final online in [true, false]) {
        await draw(
          t,
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: DeviceCard(
              device: host,
              onConnect: () => count++,
              onTogglePin: () {},
              onEdit: () {},
              onCopyLink: () {},
              onDelete: () {},
              online: online,
            ),
          ),
        );
        final address = find.text('relay.meshdeskai.com');
        expect(t.getSize(address).height, lessThan(23));
        expect(t.renderObject<RenderParagraph>(address).didExceedMaxLines, isFalse);
        await t.tap(find.text(online ? '进入' : '重连'));
      }
      expect(count, 2);
    });
  }
}
