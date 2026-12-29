import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:meshdesk_mobile/app_theme.dart';
import 'package:meshdesk_mobile/l10n/app_strings.dart';
import 'package:meshdesk_mobile/models/bridge_models.dart';
import 'package:meshdesk_mobile/models/remote_device.dart';
import 'package:meshdesk_mobile/screens/direct_workspace_screen.dart';
import 'package:meshdesk_mobile/services/workspace_catalog.dart';
import 'package:meshdesk_mobile/services/session_summary_cache.dart';
import 'package:meshdesk_mobile/widgets/create_session_sheet.dart';
import 'package:meshdesk_mobile/widgets/mesh_visuals.dart';
import 'package:meshdesk_mobile/widgets/workspace_cards.dart';
import 'package:meshdesk_mobile/widgets/session_row_tile.dart';
import 'package:meshdesk_mobile/widgets/project_session_group.dart';

final host = RemoteDevice(
  id: 'fixture',
  name: 'Office',
  mode: ConnectionMode.directBridge,
  endpoint: 'https://offline.invalid',
  createdAt: DateTime.utc(2026),
);

CatalogRow row(
  int index, {
  String form = 'desktop',
  String? dir,
  int? order,
  int? thread,
  String? title,
  bool pinned = false,
}) {
  final path = dir ?? '/repo/project-${index ~/ 10}';
  final session = AgentSession.fromJson({
    'id': 'row-$index',
    'providerId': 'codex',
    'projectAccess': 'chat',
    'title': title ?? 'Task $index',
    'workdir': path,
    'originForm': form,
    'projectOrder': order,
    'threadOrder': thread,
    'updatedAt': DateTime.utc(2026, 1, 1).subtract(Duration(minutes: index)).toIso8601String(),
  });
  return CatalogRow(HostedSession(host, session), running: false, pinned: pinned, watched: false);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('recent sessions and project headings use the same folder regardless of directory name', (tester) async {
    const names = ['app', 'server', 'Gemini-mcp', '天道监察', '设计', 'photo', 'todo'];
    for (final theme in [AppTheme.light(), AppTheme.dark()]) {
      await tester.pumpWidget(MaterialApp(
        theme: theme,
        home: Scaffold(
          body: SingleChildScrollView(
            child: Column(children: [
              for (final (i, name) in names.indexed)
                SessionRowTile(
                  workspace: true,
                  session: row(i, dir: '/repo/$name').session,
                  onTap: () {},
                ),
              for (final expanded in [false, true])
                ProjectHeading(
                  name: 'server',
                  source: 'CLI',
                  count: 3,
                  expanded: expanded,
                  pinned: false,
                  running: false,
                  onToggle: () {},
                ),
            ]),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.descendant(of: find.byType(SessionRowTile), matching: find.byType(ProjectFolderIcon)),
          findsNWidgets(names.length));
      expect(find.descendant(of: find.byType(ProjectHeading), matching: find.byType(ProjectFolderIcon)),
          findsNWidgets(2));
      expect(find.byType(TintIcon), findsNothing);
    }
  });

  test('desktop order, pinned threads, same-name directories and origin isolation', () {
    final catalog = WorkspaceCatalog([
      row(0, dir: '/A/app', order: 2, thread: 1),
      row(1, dir: '/B/app', order: 0),
      row(2, dir: '/A/app', thread: 0),
      row(50, dir: '/A/app', pinned: true),
      row(3, dir: '/A/app', form: 'cli'),
      row(4, dir: '/B/app', form: 'cli'),
      row(5, dir: '/A/app', form: ''),
      row(6, dir: ''),
    ]);
    expect(catalog.sections.map((s) => s.scope.origin), ['cli', 'desktop', '']);
    final desktop = catalog.sections[1].projects;
    expect(desktop.map((p) => p.dir), ['/B/app', '/A/app', '']);
    expect(desktop[1].rows.map((r) => r.session.id), ['row-50', 'row-2', 'row-0']);
    expect(desktop[1].latest, row(0).session.updatedAt);
    expect(desktop[1].showPath, isTrue);
    expect(catalog.recent.first.projectLabel, '/A/app');
    expect(catalog.sections.first.projects.map((p) => p.dir), ['/B/app', '/A/app']);
    expect(desktop[1].pinId, isNot(catalog.sections.first.projects.last.pinId));
    expect(AgentSession.fromJson(desktop[0].rows.single.session.toSummaryJson()).projectOrder, 0);
    expect(AgentSession.fromJson({'threadOrder': -1}).threadOrder, isNull);
    final matches = catalog.visible(
      view: WorkspaceView.projects,
      scope: null,
      query: 'dsk',
      expanded: {},
    );
    expect(matches.whereType<CatalogRow>().map((r) => r.session.origin).toSet(), {'desktop'});
  });

  test('latest activity uses the whole project and sorting remains deterministic', () {
    final rows = [
      row(0, dir: '/Z', order: 5),
      row(3, dir: '/A', order: 0),
      row(60, dir: '/Z', pinned: true),
      row(8, dir: '/A', form: 'cli'),
    ];
    for (final sort in ProjectSort.values) {
      final catalog = WorkspaceCatalog(rows.reversed.toList(), sort: sort);
      expect(catalog.sections.last.projects.first.name, sort == ProjectSort.recent ? 'Z' : 'A');
    }
  });

  test('project order is host-local while recent sessions span all hosts', () {
    final second = RemoteDevice(
      id: 'other',
      name: 'Remote',
      mode: ConnectionMode.directBridge,
      endpoint: 'https://other.invalid',
      createdAt: DateTime.utc(2026),
    );
    CatalogRow remote(int i) => CatalogRow(
      HostedSession(second, row(i, dir: '/remote/$i', order: i ~/ 2).session),
      pinned: false,
      watched: false,
      running: false,
    );
    final catalog = WorkspaceCatalog([
      remote(0),
      row(1, dir: '/local/B', order: 1),
      remote(2),
      row(3, dir: '/local/A', order: 0),
    ]);
    expect(catalog.sections.single.projects.map((p) => p.dir), [
      '/local/A',
      '/local/B',
      '/remote/0',
      '/remote/2',
    ]);
    expect(catalog.recent.map((r) => r.host.id), ['other', 'fixture', 'other', 'fixture']);
  });

  testWidgets('running deck keeps selection across refresh and uses the displayed host and session', (
    tester,
  ) async {
    final a = row(1), b = row(2);
    HostedSession? opened, actions;
    Future<void> draw(List<CatalogRow> rows) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(
            body: RunningDeck(
              rows: rows,
              multiHost: true,
              onOpen: (s) => opened = s,
              onActions: (s) => actions = s,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await draw([a, b]);
    await tester.tap(find.byKey(const ValueKey('next_running')));
    await tester.pump();
    await draw([b, a]);
    await tester.longPress(find.text('Task 2'));
    expect(actions, same(b.item));
    await tester.timedDrag(find.text('Task 2'), const Offset(-88, 0), const Duration(seconds: 2));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Task 1'));
    expect(opened, same(a.item));
    await draw([b]);
    expect(find.byKey(const ValueKey('next_running')), findsNothing);
    expect(find.text('Task 2'), findsOneWidget);
  });

  for (final dark in [true, false]) {
    testWidgets('source folder toggles scope and live cards fit narrow phones, dark=$dark', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final catalog = WorkspaceCatalog([
        row(0, form: 'cli', title: 'a very long task title ' * 6),
        row(1),
      ]);
      expect(catalog.multipleProviders, isFalse);
      WorkspaceScope? selected;
      await tester.pumpWidget(
        MaterialApp(
          theme: dark ? AppTheme.dark() : AppTheme.light(),
          home: Scaffold(
            body: MediaQuery(
              data: const MediaQueryData(size: Size(320, 740), textScaler: TextScaler.linear(1.6)),
              child: StatefulBuilder(
                builder: (context, rebuild) => ListView(
                  children: [
                    SourceStrip(
                      sections: catalog.sections,
                      selected: selected,
                      onSelect: (s) => rebuild(() => selected = s),
                    ),
                    RunningDeck(
                      rows: catalog.recent,
                      multiHost: true,
                      onOpen: (_) {},
                      onActions: (_) {},
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      final first = catalog.sections.first.scope;
      final folder = find.byKey(ValueKey(('filter_folder', first)));
      await tester.tap(folder);
      await tester.pumpAndSettle();
      expect(selected, first);
      expect(find.byIcon(Icons.check), findsOneWidget);
      await tester.tap(folder);
      await tester.pumpAndSettle();
      expect(selected, isNull);
      expect(tester.takeException(), isNull);
    });
  }

  for (final size in [400, 1000]) {
    testWidgets('search builds just the viewport and restores the project anchor ($size)', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await SessionSummaryCache.save(host.id, List.generate(size, (i) => row(i).session));
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: DirectWorkspaceScreen(device: host, embedded: true),
        ),
      );
      await tester.pumpAndSettle();
      final scroll = find.byType(CustomScrollView);
      final titles = find.byType(SessionRowTile, skipOffstage: false);
      expect(titles.evaluate().length, lessThan(30));
      await tester.tap(find.text('project-0'));
      await tester.pumpAndSettle();
      expect(titles, findsNothing);
      await tester.drag(scroll, const Offset(0, -440));
      await tester.pumpAndSettle();
      final first = tester.widgetList<ProjectHeading>(find.byType(ProjectHeading)).first.name;
      expect(first, isNot('project-0'));
      await tester.tap(find.byKey(const ValueKey('catalog_search')));
      await tester.pump();
      await tester.enterText(find.byType(EditableText).first, 'Task');
      await tester.pumpAndSettle();
      expect(titles.evaluate().length, inInclusiveRange(1, 30));
      final position = tester
          .state<ScrollableState>(find.descendant(of: scroll, matching: find.byType(Scrollable)).first)
          .position;
      for (int i = 0; i < 10; i++) {
        position.jumpTo(position.maxScrollExtent);
        await tester.pumpAndSettle();
        if (find.text('Task ${size - 1}').evaluate().isNotEmpty) break;
      }
      expect(find.text('Task ${size - 1}'), findsOneWidget);
      expect(titles.evaluate().length, lessThan(30));
      await tester.tap(find.byKey(const ValueKey('clear_catalog_search')));
      await tester.pumpAndSettle();
      expect(tester.widgetList<ProjectHeading>(find.byType(ProjectHeading)).first.name, first);
      expect(titles, findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('catalog_search')), findsOneWidget);
      expect(tester.widgetList<ProjectHeading>(find.byType(ProjectHeading)).first.name, first);
    });
  }

  testWidgets('large fonts on small phones preserve title width and status', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final strings = AppStrings.instance;
    final previous = strings.language;
    addTearDown(() => strings.setLanguage(previous));
    for (final (width, scale, lang) in [
      (360.0, 1.0, AppLanguage.zh),
      (320.0, 1.3, AppLanguage.en),
      (320.0, 1.8, AppLanguage.en),
    ]) {
      tester.view.physicalSize = Size(width, 568);
      await strings.setLanguage(lang);
      const title = '检查同名项目和不同来源会话，Review active workspace session status and approvals';
      final session = AgentSession.fromJson({
        'id': 'small',
        'title': title,
        'providerId': 'antigravity',
        'originForm': 'desktop',
        'workdir': '/long/deep/app',
        'artifactCount': 147,
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: lang == AppLanguage.zh ? AppTheme.light() : AppTheme.dark(),
          home: MediaQuery(
            data: MediaQueryData(size: Size(width, 568), textScaler: TextScaler.linear(scale)),
            child: Scaffold(
              body: ListView(
                children: [
                  ProjectHeading(
                    name: 'Long project name',
                    count: 1000,
                    expanded: false,
                    pinned: true,
                    running: true,
                    onToggle: () {},
                    onCreate: () {},
                  ),
                  SessionRowTile(
                    session: session,
                    hostLabel: 'Work machine',
                    isPinned: true,
                    isStreaming: true,
                    isWatched: true,
                    onTap: () {},
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(tester.getSize(find.text(title)).width, greaterThanOrEqualTo(280));
      expect(tester.widget<Text>(find.text(title)).maxLines, 2);
      expect(find.text(lang == AppLanguage.en ? 'Running' : '运行中'), findsNWidgets(2));
    }
  });

  testWidgets('targeted creation keeps CLI and rejects offline runtimes', (tester) async {
    CreateSessionInput? result;
    Widget sheet(bool cli, {String origin = 'cli'}) => MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              result = await showModalBottomSheet<CreateSessionInput>(
                context: context,
                isScrollControlled: true,
                builder: (_) => CreateSessionSheet(
                  providers: [
                    const AgentProviderInfo(id: 'claude', name: 'Claude', available: true),
                    AgentProviderInfo(
                      id: 'codex',
                      name: 'Codex',
                      available: true,
                      hasCli: cli,
                      hasDesktop: true,
                    ),
                  ],
                  lockedOriginForm: origin,
                  initialProviderId: 'codex',
                  defaultWorkdir: '/repo/app',
                  lockedProjectName: 'app',
                ),
              );
            },
            child: const Text('Open'),
          ),
        ),
      ),
    );
    for (final cli in [false, true]) {
      await tester.pumpWidget(sheet(cli));
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.text('Codex · CLI'), findsOneWidget);
      await tester.tap(find.textContaining('Codex').last);
      await tester.pumpAndSettle();
      if (!cli) {
        expect(result, isNull);
        Navigator.pop(tester.element(find.byType(CreateSessionSheet)));
        await tester.pumpAndSettle();
      }
    }
    expect(result?.originForm, 'cli');
    expect(result?.providerId, 'codex');
    expect(result?.workdir, '/repo/app');
    await tester.pumpWidget(sheet(true, origin: ''));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.byType(ChoiceChip), findsNWidgets(3));
    await tester.tap(find.text('CLI'));
    await tester.pumpAndSettle();
    expect(find.text('Codex · CLI'), findsOneWidget);
    await tester.tap(find.textContaining('Codex').last);
    await tester.pumpAndSettle();
    expect(result?.originForm, 'cli');
  });
}
