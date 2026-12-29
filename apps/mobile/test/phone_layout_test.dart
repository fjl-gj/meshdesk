import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart' show FontLoader, rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshdesk_mobile/app_theme.dart';
import 'package:meshdesk_mobile/l10n/app_strings.dart';
import 'package:meshdesk_mobile/models/bridge_models.dart';
import 'package:meshdesk_mobile/models/remote_device.dart';
import 'package:meshdesk_mobile/services/workspace_catalog.dart';
import 'package:meshdesk_mobile/widgets/device_card.dart';
import 'package:meshdesk_mobile/widgets/mesh_visuals.dart';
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
  CatalogRow item(String provider, String origin) => CatalogRow(
    HostedSession(
      host,
      AgentSession.fromJson({
        'id': '$provider-$origin',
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
  final sections = WorkspaceCatalog([active, item('antigravity', 'desktop'), item('qa103', 'cli')])
      .sections;

  for (final dark in [false, true]) {
    Future<void> draw(WidgetTester t, Widget child, {double width = 360, double scale = 1}) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = Size(width, 800);
      addTearDown(t.view.reset);
      await t.pumpWidget(
        MaterialApp(
          theme: dark ? AppTheme.dark() : AppTheme.light(),
          home: MediaQuery(
            data: MediaQueryData(size: Size(width, 800), textScaler: TextScaler.linear(scale)),
            child: Scaffold(body: SingleChildScrollView(child: child)),
          ),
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
      'three sources are fully visible and selectable without horizontal scrolling, dark=$dark',
      (t) async {
        WorkspaceScope? selected;
        for (final (width, scale) in [(360.0, 1.0), (390.0, 1.0), (320.0, 1.5)]) {
          await draw(
            t,
            SourceStrip(sections: sections, selected: null, onSelect: (s) => selected = s),
            width: width,
            scale: scale,
          );
          final tops = <double>{};
          for (final section in sections) {
            final target = find.byKey(ValueKey(('filter_folder', section.scope)));
            final rect = t.getRect(target);
            tops.add(rect.top);
            expect(rect.left, greaterThanOrEqualTo(15.9));
            expect(rect.right, lessThanOrEqualTo(width - 15.9));
            await t.tap(target);
            expect(selected, section.scope);
          }
          expect(tops.length, scale == 1 ? 1 : greaterThan(1));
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
