import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshdesk_mobile/app_theme.dart';
import 'package:meshdesk_mobile/l10n/app_strings.dart';
import 'package:meshdesk_mobile/models/bridge_models.dart';
import 'package:meshdesk_mobile/models/remote_device.dart';
import 'package:meshdesk_mobile/screens/workspace_browser.dart';
import 'package:meshdesk_mobile/services/chat_draft.dart';
import 'package:meshdesk_mobile/services/device_repository.dart';
import 'package:meshdesk_mobile/services/link_parser.dart';
import 'package:meshdesk_mobile/services/project_view_preferences.dart';
import 'package:meshdesk_mobile/services/session_summary_cache.dart';
import 'package:meshdesk_mobile/services/workspace_catalog.dart';
import 'package:meshdesk_mobile/services/workspace_identity.dart';
import 'package:meshdesk_mobile/services/workspace_prefs.dart';
import 'package:meshdesk_mobile/widgets/project_session_group.dart';
import 'package:meshdesk_mobile/widgets/provider_workspace_section.dart';
import 'package:meshdesk_mobile/widgets/session_row_tile.dart';
import 'package:shared_preferences/shared_preferences.dart';

const cli = (provider: 'antigravity', origin: 'cli');
const desktop = (provider: 'antigravity', origin: 'desktop');
const codex = (provider: 'codex', origin: 'cli');
const agents = [
  AgentProviderInfo(
    id: 'antigravity',
    name: 'Antigravity',
    available: true,
    hasCli: true,
    hasDesktop: true,
  ),
  AgentProviderInfo(id: 'codex', name: 'Codex', available: true, hasCli: true),
];

RemoteDevice pc(String name, {String? client, String? credential}) => RemoteDevice(
  id: 'pc-$name',
  name: name,
  mode: ConnectionMode.directBridge,
  endpoint: 'https://offline.invalid',
  clientDeviceId: client,
  sharedKey: credential,
  createdAt: DateTime.utc(2026),
);

final a = pc('A'), b = pc('B');

CatalogRow entry(
  RemoteDevice host,
  String id, {
  WorkspaceScope source = cli,
  String path = '/repo/MeshDesk',
  String access = 'chat',
  int minute = 0,
  bool running = false,
  int? order,
  String? title,
}) {
  final session = AgentSession.fromJson({
    'id': id,
    'providerId': source.provider,
    'workdir': path,
    'projectAccess': access,
    'title': title ?? 'Task $id',
    'originForm': source.origin,
    'projectKey': 'git:shared',
    'updatedAt': DateTime.utc(2026, 1, 1, 8, minute).toIso8601String(),
    'projectOrder': order,
  });
  return CatalogRow(HostedSession(host, session), running: running, pinned: false, watched: false);
}

List<CatalogRow> sample() => [
  entry(a, '1'),
  entry(a, '2'),
  entry(a, '3', source: desktop, running: true),
  for (var i = 4; i <= 6; i++) entry(a, '$i', source: codex),
  entry(b, '1', running: true),
];

List<Object> tree(
  WorkspaceCatalog catalog,
  ProjectGrouping group, {
  WorkspaceScope? scope,
  String query = '',
  Map<Object, bool> expanded = const {},
}) => catalog.visible(
  view: WorkspaceView.projects,
  scope: scope,
  grouping: group,
  query: query,
  expanded: expanded,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await WorkspacePrefs.instance.ensureLoaded();
  });
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('2 directories, 7 original sessions, three reversible projections', () {
    final rows = sample();
    final catalog = WorkspaceCatalog(rows);
    expect(catalog.projectCount, 2);
    expect(catalog.recent.map((r) => r.id).toSet().length, 7);
    for (final group in ProjectGrouping.values) {
      final all = tree(catalog, group, query: 'Task');
      expect(all.whereType<CatalogRow>(), unorderedEquals(rows));
      expect(all.whereType<ProjectHeader>().map((p) => p.project.location).toSet(), hasLength(2));
      final filtered = tree(catalog, group, scope: cli, query: 'Task');
      expect(filtered.whereType<CatalogRow>(), unorderedEquals([rows[0], rows[1], rows[6]]));
      expect(filtered.whereType<ProjectHeader>(), hasLength(2));
      expect(
        tree(catalog, group, query: 'Task 3').whereType<CatalogRow>().single.item,
        same(rows[2].item),
      );
      expect(
        catalog
            .visible(view: WorkspaceView.running, grouping: group, scope: cli, query: '', expanded: {})
            .whereType<CatalogRow>()
            .single
            .item,
        same(rows.last.item),
      );
    }
    final byAgent = tree(catalog, ProjectGrouping.agent, query: 'Task');
    expect(byAgent.whereType<CatalogHeading>().map((h) => (h.provider, h.origin, h.count)), [
      ('antigravity', null, 4),
      ('codex', null, 3),
    ]);
    expect(byAgent.whereType<ProjectHeader>().map((h) => h.matches), [3, 1, 3]);
    final projects = tree(catalog, ProjectGrouping.project, query: 'Task');
    expect(projects.whereType<CatalogHeading>(), isEmpty);
    expect(projects.whereType<ProjectHeader>().map((h) => h.matches), [6, 1]);
    expect(projects.whereType<ProjectSourceLabel>().map((s) => (s.scope, s.count)), [
      (cli, 2),
      (desktop, 1),
      (codex, 3),
      (cli, 1),
    ]);
    final sources = tree(catalog, ProjectGrouping.source, query: 'Task');
    expect(sources.whereType<CatalogHeading>().map((h) => (h.origin, h.count)), [
      ('cli', 3),
      ('desktop', 1),
      ('cli', 3),
    ]);
    expect(
      tree(catalog, ProjectGrouping.agent, query: 'Task 2').whereType<CatalogHeading>().single.count,
      1,
    );
  });

  test('same name, clone, worktree, host, client and new credential never collapse', () {
    final paired = pc('A', client: 'phone', credential: 'first');
    final change = pc('A', client: 'phone', credential: 'new');
    final rows = [
      entry(paired, '1'),
      entry(change, '1'),
      entry(pc('A', client: 'other', credential: 'first'), '1'),
      entry(b, '1'),
      entry(paired, '2', path: '/clone/MeshDesk'),
      entry(paired, '3', path: '/worktree/MeshDesk'),
      entry(paired, '4', path: '/repo/meshdesk'),
      entry(paired, '5', path: r'E:\repo\MeshDesk'),
      entry(paired, '6', path: r'\\server\share\MeshDesk'),
    ];
    final catalog = WorkspaceCatalog(rows);
    expect(catalog.projectCount, rows.length);
    expect(
      rows.map((r) => ChatDraft.keyFor(r.host, r.session.sendTarget)).toSet(),
      hasLength(rows.length),
    );
    for (final grouping in ProjectGrouping.values) {
      final projects = tree(catalog, grouping).whereType<ProjectHeader>();
      expect(projects.map((p) => p.id).toSet(), hasLength(rows.length));
      expect(projects.map((p) => p.project.pinId).toSet(), hasLength(rows.length));
      expect(
        projects
            .where((h) => h.project.host == paired && h.project.name == 'MeshDesk')
            .every((h) => h.project.showPath),
        isTrue,
      );
    }
  });

  test('unresolved paths stay per-session and cannot create, including relative paths', () {
    final rows = [
      for (final path in ['', 'same', '../same', '/repo/../same', r'C:repo', '  ', '/repo/MeshDesk '])
        for (final id in ['1', '2']) entry(a, '$path-$id', path: path),
    ];
    final catalog = WorkspaceCatalog(rows);
    expect(catalog.projectCount, rows.length);
    for (final grouping in ProjectGrouping.values) {
      final projects = tree(catalog, grouping).whereType<ProjectHeader>();
      expect(projects.map((h) => h.id).toSet(), hasLength(rows.length));
      expect(
        projects.every((h) => !h.project.resolved && h.project.createTargets(agents).isEmpty),
        isTrue,
      );
    }
  });

  test('sort uses latest activity and desktop hints across sources, and filtering is reversible', () {
    final rows = [
      entry(a, '1', minute: 1, path: '/repo/Z'),
      entry(a, '2', minute: 4, path: '/repo/Z', order: 1, source: desktop),
      entry(a, '3', minute: 3, path: '/repo/B', order: 0),
      entry(a, '4', minute: 2, path: '/repo/A', order: 2),
    ];
    for (final sort in ProjectSort.values) {
      final catalog = WorkspaceCatalog(rows.reversed.toList(), sort: sort);
      for (final group in [ProjectGrouping.agent, ProjectGrouping.project]) {
        final view = tree(catalog, group);
        expect(view.whereType<ProjectHeader>().map((h) => h.project.name), switch (sort) {
          ProjectSort.name => ['A', 'B', 'Z'],
          ProjectSort.recent => ['Z', 'B', 'A'],
          ProjectSort.desktop => ['B', 'Z', 'A'],
        });
        expect(
          tree(catalog, group, scope: cli).whereType<ProjectHeader>().first.project.name,
          sort == ProjectSort.name ? 'A' : 'B',
        );
      }
    }
  });

  test(
    'new installations select Agent before pairing, upgrades keep Source and previous sorting',
    () async {
      final prefs = await ProjectViewPreferences.initialize();
      final key = ProjectViewPreferences.workspaceFor([a]);
      expect(ProjectViewPreferences(prefs, key).grouping, ProjectGrouping.agent);
      await prefs.setString('meshdesk_devices_v1', '[]');
      expect(
        ProjectViewPreferences(await ProjectViewPreferences.initialize(), key).grouping,
        ProjectGrouping.agent,
      );
      for (final data in [
        {'workspace_sort': 'recent'},
        {'meshdesk_devices_v1': '[]'},
        {'meshdesk_sessions_old': '[]'},
      ]) {
        SharedPreferences.setMockInitialValues(data);
        final upgraded = ProjectViewPreferences(await ProjectViewPreferences.initialize(), key);
        expect(upgraded.grouping, ProjectGrouping.source);
        expect(
          upgraded.sort,
          data.containsKey('workspace_sort') ? ProjectSort.recent : ProjectSort.desktop,
        );
        await upgraded.select(
          grouping: ProjectGrouping.project,
          sort: ProjectSort.name,
          scope: desktop,
        );
        final saved = ProjectViewPreferences(await ProjectViewPreferences.initialize(), key);
        expect(
          (saved.grouping, saved.sort, saved.scope),
          (ProjectGrouping.project, ProjectSort.name, desktop),
        );
        await saved.select(grouping: saved.grouping, sort: saved.sort, scope: null);
        expect(ProjectViewPreferences(await ProjectViewPreferences.initialize(), key).scope, isNull);
      }
    },
  );

  test(
    'view history and filters survive host reordering but never jump to a different binding',
    () async {
      final prefs = await ProjectViewPreferences.initialize();
      final paired = pc('A', client: 'phone', credential: 'original');
      final changed = pc('A', client: 'phone', credential: 'replacement');
      ProjectViewPreferences settings(List<RemoteDevice> hosts) =>
          ProjectViewPreferences(prefs, ProjectViewPreferences.workspaceFor(hosts));
      final initial = settings([paired, b]);
      await initial.select(grouping: ProjectGrouping.project, sort: ProjectSort.name, scope: desktop);
      for (final group in ProjectGrouping.values) {
        final history = initial.history(group);
        await history.toggle('same', group == ProjectGrouping.source);
        await history.rememberOffset(desktop, 71.0 + group.index);
        await history.rememberOffset(null, 123.0 + group.index);
      }
      final restored = settings([b, paired]);
      expect(restored.scope, desktop);
      for (final group in ProjectGrouping.values) {
        expect(restored.history(group).expanded['same'], group == ProjectGrouping.source);
        expect(restored.history(group).offset(desktop), 71.0 + group.index);
        expect(restored.history(group).offset(null), 123.0 + group.index);
        expect(restored.history(group).offset(cli), 0);
      }
      for (final hosts in [
        [changed, b],
        [paired],
        [b],
      ]) {
        final other = settings(hosts);
        expect(other.grouping, ProjectGrouping.project);
        expect(other.scope, isNull);
        expect(other.sort, ProjectSort.name);
        expect(other.history(ProjectGrouping.project).expanded, isEmpty);
        expect(other.history(ProjectGrouping.project).offset(null), 0);
      }
      for (final k in prefs.getKeys()) {
        expect('$k ${prefs.get(k)}', isNot(contains('original')));
      }
    },
  );

  test('corrupt preferences and missing origins keep a usable project list', () async {
    SharedPreferences.setMockInitialValues({
      'workspace_grouping_v1': 'future',
      'workspace_sort': 'broken',
      'workspace_filter_test': ['x', 'unknown'],
      'workspace_tree_test_agent': '{bad',
    });
    final settings = ProjectViewPreferences(await ProjectViewPreferences.initialize(), 'test');
    expect(settings.grouping, ProjectGrouping.agent);
    expect(settings.sort, ProjectSort.desktop);
    expect(settings.scope, isNull);
    expect(settings.history(ProjectGrouping.agent).expanded, isEmpty);
    final unknown = entry(a, 'unknown', source: (provider: 'antigravity', origin: ''));
    final folder = WorkspaceCatalog([unknown]).sections.single.projects.single;
    expect(folder.createTargets(agents), [cli, desktop]);
    expect(folder.createTargets(const []), isEmpty);
    expect(
      folder.createTargets(const [
        AgentProviderInfo(id: 'antigravity', name: 'Antigravity', available: true),
      ]),
      [unknown.scope],
    );
  });

  test('an unrecognised explicit runtime cannot fall back to CLI, desktop or a host default', () {
    final future = entry(a, 'new', source: (provider: 'antigravity', origin: 'futureRuntime'));
    final legacy = entry(a, 'old', source: (provider: 'antigravity', origin: ''));
    expect(canCreateFromSession(future.session), isFalse);
    expect(canCreateFromSession(legacy.session), isTrue);
    final only = WorkspaceCatalog([future]).sections.single.projects.single;
    expect(only.createTargets(agents), isEmpty);
    final original = WorkspaceCatalog([legacy]).sections.single.projects.single;
    expect(
      original.allowsCreation(
        cli,
        providers: agents,
        sessions: [legacy.session, future.session],
        projects: null,
      ),
      isFalse,
    );
  });

  test('new sessions must use a supported source with live access to that exact directory', () {
    final rows = sample();
    final catalog = WorkspaceCatalog(rows);
    final folder = tree(catalog, ProjectGrouping.project).whereType<ProjectHeader>().first.project;
    expect(folder.createTargets(agents), [cli, desktop, codex]);
    final agent = tree(catalog, ProjectGrouping.agent).whereType<ProjectHeader>().first.project;
    expect(agent.createTargets(agents), [cli, desktop]);
    final source = tree(catalog, ProjectGrouping.source).whereType<ProjectHeader>().first.project;
    expect(source.createTargets(agents), [cli]);
    bool allowed(
      WorkspaceScope s,
      List<CatalogRow> current, {
      List<BridgeProject>? projects,
      List<AgentProviderInfo> providers = agents,
    }) => folder.allowsCreation(
      s,
      providers: providers,
      sessions: current.where((r) => r.host == a).map((r) => r.session).toList(),
      projects: projects,
    );
    expect(allowed(cli, rows), isTrue);
    expect(allowed(desktop, rows), isTrue);
    expect(allowed(desktop, [entry(a, '3', source: desktop, access: 'view')]), isFalse);
    expect(allowed(desktop, [entry(a, '3', source: desktop, path: '/other/MeshDesk')]), isFalse);
    expect(allowed(desktop, [entry(a, '3')]), isFalse);
    expect(allowed(desktop, [entry(b, '3', source: desktop)]), isFalse);
    expect(allowed(cli, [entry(a, 'unrelated')]), isFalse);
    expect(allowed(cli, rows, providers: const []), isFalse);
    expect(
      allowed(
        cli,
        rows,
        projects: const [BridgeProject(dir: '/repo/MeshDesk', name: 'MeshDesk', access: 'view')],
      ),
      isFalse,
    );
    expect(
      allowed(
        cli,
        rows,
        providers: const [
          AgentProviderInfo(
            id: 'antigravity',
            name: 'Antigravity',
            available: true,
            hasCli: false,
            hasDesktop: true,
          ),
        ],
      ),
      isFalse,
    );
    final restricted = WorkspaceCatalog([
      entry(a, '1', access: 'view'),
      entry(a, '2', source: desktop),
    ]);
    expect(
      tree(
        restricted,
        ProjectGrouping.project,
      ).whereType<ProjectHeader>().single.project.createTargets(agents),
      [desktop],
    );
  });

  test(
    'pin follows the chosen source and binding across projections, including a reused PC ID',
    () async {
      final host = pc('pin', client: 'phone', credential: 'first');
      final other = pc('pin', client: 'phone', credential: 'second');
      final rows = [
        entry(host, 'cli'),
        entry(host, 'desktop', source: desktop),
        entry(other, 'cli'),
        entry(host, 'clone', path: '/clone/MeshDesk'),
      ];
      final prefs = WorkspacePrefs.instance.forDevice(host.id);
      final projection = tree(WorkspaceCatalog(rows), ProjectGrouping.project);
      final project = projection.whereType<ProjectHeader>().singleWhere((h) => h.matches == 2).project;
      final id = project.pinFor(desktop);
      await prefs.togglePinProject(id);
      addTearDown(() async {
        if (prefs.isProjectPinned(id)) await prefs.togglePinProject(id);
      });
      for (final group in ProjectGrouping.values) {
        final view = tree(WorkspaceCatalog(rows), group);
        final only = view.whereType<ProjectHeader>().singleWhere((h) => h.project.pinned).project;
        expect(only.host, same(host));
        expect(only.dir, '/repo/MeshDesk');
        expect(only.pinnedSources, {desktop: id});
      }
      expect(id, isNot(contains('first')));
      expect(id, isNot(contains('MeshDesk')));
    },
  );

  testWidgets('source picker returns exactly the tapped runtime or cancels', (t) async {
    final folder = tree(
      WorkspaceCatalog(sample()),
      ProjectGrouping.project,
    ).whereType<ProjectHeader>().first.project;
    WorkspaceScope? chosen;
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              child: const Text('open'),
              onPressed: () async => chosen = await showModalBottomSheet<WorkspaceScope>(
                context: context,
                builder: (_) =>
                    ProjectTargetSheet(project: folder, choices: folder.createTargets(agents)),
              ),
            ),
          ),
        ),
      ),
    );
    for (final target in [desktop, codex, cli, null]) {
      await t.tap(find.text('open'));
      await t.pumpAndSettle();
      expect(find.text('A · /repo/MeshDesk'), findsOneWidget);
      if (target == null) {
        await t.binding.handlePopRoute();
      } else {
        await t.tap(find.text(scopeLabel(target)));
      }
      await t.pumpAndSettle();
      expect(chosen, target);
    }
  });

  Future<void> draw(
    WidgetTester t, {
    bool dark = false,
    double width = 390,
    double scale = 1,
    List<RemoteDevice>? hosts,
    Key? key,
  }) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = Size(width, 720);
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        theme: dark ? AppTheme.dark() : AppTheme.light(),
        builder: (_, child) => MediaQuery(
          data: MediaQueryData(size: Size(width, 720), textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: WorkspaceBrowser(key: key, devices: hosts ?? [a], embedded: true),
      ),
    );
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  }

  Future<void> tap(WidgetTester t, Finder f) async {
    await t.ensureVisible(f);
    await t.pumpAndSettle();
    await t.tap(f);
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  }

  final button = find.byKey(const ValueKey('workspace_scope'));
  final search = find.byKey(const ValueKey('catalog_search'));
  Future<void> choose(WidgetTester t, Finder f) async {
    await tap(t, button);
    await tap(t, f);
  }

  Finder groupOption(ProjectGrouping grouping) => find.byKey(ValueKey('group_${grouping.name}'));
  double offset(WidgetTester t) => t
      .state<ScrollableState>(
        find.descendant(of: find.byType(CustomScrollView), matching: find.byType(Scrollable)).first,
      )
      .position
      .pixels;

  testWidgets('view sheet survives losing its original host without writing stale preferences', (
    t,
  ) async {
    final prefs = await ProjectViewPreferences.initialize();
    await SessionSummaryCache.save(a.id, [entry(a, 'a').session]);
    await draw(t, key: const ValueKey('initial'));
    await tap(t, button);
    await draw(t, key: const ValueKey('different'), hosts: [b], dark: true);
    await tap(t, groupOption(ProjectGrouping.project));
    expect(
      ProjectViewPreferences(prefs, ProjectViewPreferences.workspaceFor([b])).grouping,
      ProjectGrouping.agent,
    );
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'independent scroll and expansion survive grouping switches, search, restart and deletion',
    (t) async {
      await ProjectViewPreferences.initialize();
      await SessionSummaryCache.save(a.id, [
        for (var i = 0; i < 60; i++) entry(a, '$i', path: '/work/Project-$i', order: i).session,
      ]);
      await draw(t);
      expect(t.widget<ProviderHeading>(find.byType(ProviderHeading)).origin, isNull);
      await tap(t, find.text('Project-0'));
      expect(find.byType(SessionRowTile), findsNothing);
      await t.drag(find.byType(CustomScrollView), const Offset(0, -610));
      await t.pumpAndSettle();
      final original = offset(t);
      expect(original, greaterThan(200));
      await choose(t, groupOption(ProjectGrouping.project));
      expect(offset(t), 0);
      expect(find.text('Task 0'), findsOneWidget);
      expect(find.byType(ProviderHeading), findsNothing);
      await t.drag(find.byType(CustomScrollView), const Offset(0, -300));
      await t.pumpAndSettle();
      final second = offset(t);
      expect(second, isNot(closeTo(original, 1)));
      await tap(t, search);
      await t.enterText(find.byType(EditableText).first, 'Task 47');
      await t.pumpAndSettle();
      expect(find.text('Task 47'), findsNWidgets(2));
      await choose(t, groupOption(ProjectGrouping.agent));
      expect(find.text('Task 47'), findsNWidgets(2));
      await tap(t, find.text('Project-47'));
      expect(find.byType(SessionRowTile), findsNothing);
      await tap(t, find.byKey(const ValueKey('clear_catalog_search')));
      expect(offset(t), closeTo(original, 1));
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      await t.pumpWidget(const SizedBox());
      await draw(t);
      expect(offset(t), closeTo(original, 1));
      await choose(t, groupOption(ProjectGrouping.project));
      expect(offset(t), closeTo(second, 1));
      await choose(t, groupOption(ProjectGrouping.agent));
      await t.drag(find.byType(CustomScrollView), const Offset(0, 1600));
      await t.pumpAndSettle();
      expect(find.text('Project-0'), findsOneWidget);
      expect(find.byType(SessionRowTile), findsNothing);
      await choose(t, groupOption(ProjectGrouping.project));
      await t.pumpWidget(const SizedBox());
      await SessionSummaryCache.save(a.id, [entry(a, 'only').session]);
      await draw(t);
      expect(offset(t), 0);
      expect(find.text('Task only'), findsOneWidget);
    },
  );

  testWidgets(
    'the all-host view shows unique totals, keeps the active host and can clear a vanished filter',
    (t) async {
      await ProjectViewPreferences.initialize();
      for (final pc in [a, b]) {
        await SessionSummaryCache.save(
          pc.id,
          sample().where((r) => r.host == pc).map((r) => r.session).toList(),
        );
      }
      await AppStrings.instance.setLanguage(AppLanguage.zh);
      await draw(t, hosts: [a, b]);
      await tap(t, find.text('项目'));
      await tap(t, button);
      expect(find.text('2 个项目 · 7 个会话'), findsOneWidget);
      expect(find.text('2 个项目 · 3 个会话'), findsOneWidget);
      await tap(t, groupOption(ProjectGrouping.project));
      expect(find.byType(ProjectHeading), findsNWidgets(2));
      await tap(t, find.text('MeshDesk').first);
      expect(find.text('A'), findsOneWidget);
      expect(find.text(scopeLabel(cli)), findsOneWidget);
      await choose(t, find.widgetWithText(ListTile, scopeLabel(desktop)));
      await choose(t, find.byKey(const ValueKey('sort_name')));
      await t.pumpWidget(const SizedBox());
      await SessionSummaryCache.save(a.id, [entry(a, 'remaining').session]);
      await draw(t, hosts: [b, a]);
      expect(find.text('暂无匹配的会话'), findsOneWidget);
      await tap(t, find.text('项目'));
      await tap(t, button);
      expect(t.widget<ListTile>(find.byKey(const ValueKey('sort_name'))).selected, isTrue);
      expect(t.widget<ListTile>(groupOption(ProjectGrouping.project)).selected, isTrue);
      expect(find.text('0 个项目 · 0 个会话'), findsOneWidget);
      await tap(t, find.text('全部来源'));
      expect(find.byType(ProjectHeading), findsNWidgets(2));
      expect(find.text('全部主机'), findsOneWidget);
    },
  );

  for (final dark in [false, true]) {
    testWidgets('320dp scaled zh/en grouping, source, order and pinned actions (dark=$dark)', (
      t,
    ) async {
      await ProjectViewPreferences.initialize();
      await SessionSummaryCache.save(
        a.id,
        sample().where((r) => r.host == a).map((r) => r.session).toList(),
      );
      final language = AppStrings.instance.language;
      addTearDown(() => AppStrings.instance.setLanguage(language));
      for (final lang in [AppLanguage.zh, AppLanguage.en]) {
        await AppStrings.instance.setLanguage(lang);
        await draw(t, dark: dark, width: 320, scale: 1.65, key: ValueKey(lang));
        for (final group in ProjectGrouping.values) {
          await choose(t, groupOption(group));
          final project = find.byType(ProjectHeading).first;
          if (!t.widget<ProjectHeading>(project).expanded) await tap(t, project);
          expect(find.byType(SessionRowTile), findsWidgets);
          await t.longPress(project);
          await t.pumpAndSettle();
          expect(find.text(scopeLabel(cli)), findsWidgets);
          await t.binding.handlePopRoute();
          await t.pumpAndSettle();
          await choose(t, find.widgetWithText(ListTile, scopeLabel(desktop)));
          expect(t.widget<ProjectHeading>(find.byType(ProjectHeading)).count, 1);
          await choose(t, find.byKey(const ValueKey('sort_recent')));
          await choose(t, find.text(S.t('全部来源', 'All sources')));
        }
      }
    });
  }

  test('deleting a host during re-pair never replaces its neighbour', () async {
    final repo = DeviceRepository();
    addTearDown(repo.dispose);
    await repo.load();
    ParsedLink link(String id) => ParsedLink(
      mode: ConnectionMode.directBridge,
      endpoint: 'https://$id.invalid',
      instanceId: id,
      suggestedName: id,
    );
    final first = await repo.addOrUpdateFromParsed(
      link('first'),
      clientDeviceId: 'phone',
      sharedKey: 'first-fixture',
    );
    final other = await repo.addOrUpdateFromParsed(
      link('other'),
      clientDeviceId: 'phone',
      sharedKey: 'other-fixture',
    );
    final pending = repo.addOrUpdateFromParsed(
      link('first'),
      clientDeviceId: 'phone',
      sharedKey: 'updated-fixture',
    );
    final checked = expectLater(pending, throwsStateError);
    await repo.remove(first.id);
    await checked;
    expect(repo.devices.single, same(other));
    await repo.load();
    expect(repo.devices.single.id, other.id);
    expect(repo.devices.single.sharedKey, 'other-fixture');
  });

  test('re-pairing with the same public IDs isolates summaries and both generations of pins', () async {
    final repo = DeviceRepository();
    await repo.load();
    final prefs = await SharedPreferences.getInstance();
    const link = ParsedLink(
      mode: ConnectionMode.directBridge,
      endpoint: 'https://isolated.invalid',
      instanceId: 'one',
      suggestedName: 'Lab',
    );
    final previous = await repo.addOrUpdateFromParsed(
      link,
      clientDeviceId: 'same-phone',
      sharedKey: 'first-fixture',
    );
    final source = entry(previous, 'same');
    final legacy = entry(previous, 'old');
    final host = WorkspacePrefs.instance.forDevice(previous.id);
    final sessionPin = sessionPinKey(pairingKey(previous), source.session);
    await host.togglePinSession(sessionPin);
    await host.togglePinSession('old');
    await host.togglePinProject('/repo/MeshDesk');
    addTearDown(() async {
      await host.togglePinSession(sessionPin);
      await host.togglePinSession('old');
      await host.togglePinProject('/repo/MeshDesk');
      repo.dispose();
    });
    expect(host.sessionPin(source.session, previous), sessionPin);
    expect(host.sessionPin(legacy.session, previous), 'old');
    expect(WorkspaceCatalog([legacy]).sections.single.projects.single.pinned, isTrue);
    expect(host.sessionPin(entry(previous, 'same', source: desktop).session, previous), isNull);
    expect(host.sessionPin(entry(previous, 'same', path: '/clone/MeshDesk').session, previous), isNull);
    await SessionSummaryCache.save(
      previous.id,
      [source.session],
      clientId: previous.clientDeviceId,
      binding: pairingKey(previous),
    );
    List<AgentSession> read(RemoteDevice host) => SessionSummaryCache.read(
      prefs,
      host.id,
      clientId: host.clientDeviceId,
      binding: pairingKey(host),
    );
    expect(read(previous), hasLength(1));
    expect(read(previous.copyWith(sharedKey: 'new-fixture')), isEmpty);
    expect(prefs.getString('meshdesk_sessions_${previous.id}'), isNot(contains('first-fixture')));
    var observed = false;
    repo.addListener(() {
      observed = true;
      expect(read(repo.devices.single), isEmpty);
    });
    final changed = await repo.addOrUpdateFromParsed(
      link,
      clientDeviceId: 'same-phone',
      sharedKey: 'new-fixture',
    );
    expect(observed, isTrue);
    expect(changed.id, previous.id);
    expect(host.sessionPin(source.session, changed), isNull);
    expect(host.sessionPin(legacy.session, changed), isNull);
    expect(WorkspaceCatalog([entry(changed, 'old')]).sections.single.projects.single.pinned, isFalse);
    expect(host.sessionPin(legacy.session, previous), 'old');
  });

  testWidgets('pinning a mixed project requires a source and affects only that source across views', (
    t,
  ) async {
    final device = pc('PinViewer');
    await ProjectViewPreferences.initialize();
    final rows = [entry(device, 'a'), entry(device, 'b', source: desktop)];
    await SessionSummaryCache.save(device.id, rows.map((r) => r.session).toList());
    await AppStrings.instance.setLanguage(AppLanguage.zh);
    await draw(t, hosts: [device]);
    final groups = find.byType(ProjectHeading);
    expect(groups, findsOneWidget);
    await t.longPress(groups);
    await t.pumpAndSettle();
    await tap(t, find.widgetWithText(ListTile, scopeLabel(desktop)));
    expect(t.widget<ProjectHeading>(groups).pinned, isTrue);
    await choose(t, groupOption(ProjectGrouping.source));
    expect(t.widgetList<ProjectHeading>(groups).map((h) => h.pinned), [false, true]);
    await t.longPress(groups.last);
    await t.pumpAndSettle();
    await tap(t, find.text('取消置顶'));
    expect(t.widgetList<ProjectHeading>(groups).every((h) => !h.pinned), isTrue);
    expect(WorkspacePrefs.instance.forDevice(device.id).pinnedProjects, isEmpty);
  });

  testWidgets('a stale project menu cannot pin the same host after re-pairing', (t) async {
    final old = pc('rebinding', client: 'old');
    final next = pc('rebinding', client: 'next');
    final original = entry(old, 'id');
    await SessionSummaryCache.save(old.id, [original.session], clientId: 'old');
    await draw(t, hosts: [old]);
    await t.longPress(find.byType(ProjectHeading));
    await t.pumpAndSettle();
    await SessionSummaryCache.save(next.id, [
      entry(next, 'id', path: '/changed/New').session,
    ], clientId: 'next');
    await draw(t, hosts: [next]);
    await tap(t, find.text(S.t('置顶项目', 'Pin project')));
    expect(find.text('New'), findsOneWidget);
    expect(find.text('MeshDesk'), findsNothing);
    expect(WorkspacePrefs.instance.forDevice(next.id).pinnedProjects, isEmpty);
  });
}
