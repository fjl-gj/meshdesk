import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshdesk_mobile/app_theme.dart';
import 'package:meshdesk_mobile/models/bridge_models.dart';
import 'package:meshdesk_mobile/services/workspace_prefs.dart';
import 'package:meshdesk_mobile/widgets/create_session_sheet.dart';
import 'package:meshdesk_mobile/widgets/project_session_group.dart';
import 'package:meshdesk_mobile/widgets/provider_filter_dropdown.dart';
import 'package:meshdesk_mobile/widgets/provider_workspace_section.dart';
import 'package:shared_preferences/shared_preferences.dart';

AgentSession _mkSession(String id, String provider, String title) => AgentSession(
      id: id,
      providerId: provider,
      projectName: 'DemoProj',
      title: title,
      workdir: '/repo',
      model: 'm1',
      running: false,
      updatedAt: DateTime.now(),
    );

void main() {
  testWidgets('project creation needs one writable, unambiguous directory', (tester) async {
    Future<void> render(List<AgentSession> rows) => tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light().copyWith(extensions: const [AppPalette.light]),
        home: Scaffold(
          body: ProjectSessionGroup(
            projectName: 'DemoProj',
            sessions: rows,
            onCreateInProject: () {},
            onOpenSession: (_) {},
          ),
        ),
      ),
    );
    AgentSession row(String dir, String access) => AgentSession.fromJson({
      'id': dir,
      'workdir': dir,
      'projectName': 'DemoProj',
      'projectAccess': access,
    });
    final add = find.byWidgetPredicate((w) =>
        w is IconButton && (w.tooltip?.contains('新建') == true ||
            w.tooltip?.contains('New session') == true));
    await render([row('', 'locked')]);
    expect(add, findsNothing);
    await render([row('/a', 'view')]);
    expect(add, findsNothing);
    await render([row('/a', 'chat'), row('/A', 'chat')]);
    expect(add, findsNothing);
    await render([row('/a', 'chat')]);
    expect(add, findsOneWidget);
  });

  testWidgets('ProjectSessionGroup shows flat two-level list with provider badges in All view',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light().copyWith(extensions: const [AppPalette.light]),
        home: Scaffold(
          body: ProjectSessionGroup(
            projectName: 'DemoProj',
            initiallyExpanded: true,
            showProviderBadge: true,
            sessions: [
              _mkSession('s1', 'codex', 'Codex 任务'),
              _mkSession('s2', 'antigravity', 'AGY 任务'),
            ],
            onOpenSession: (_) {},
          ),
        ),
      ),
    );
    expect(find.text('Codex 任务'), findsOneWidget);
    expect(find.text('AGY 任务'), findsOneWidget);
    expect(find.text('Codex'), findsOneWidget);
    expect(find.text('Antigravity'), findsOneWidget);
  });

  testWidgets('ProjectSessionGroup hides redundant provider badge when single provider filtered',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light().copyWith(extensions: const [AppPalette.light]),
        home: Scaffold(
          body: ProjectSessionGroup(
            projectName: 'DemoProj',
            initiallyExpanded: true,
            showProviderBadge: false,
            sessions: [_mkSession('s1', 'codex', '修复登录')],
            onOpenSession: (_) {},
          ),
        ),
      ),
    );
    expect(find.text('修复登录'), findsOneWidget);
    expect(find.text('Codex'), findsNothing);
  });

  testWidgets('ProviderWorkspaceSection separates same project name by app cleanly',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light().copyWith(extensions: const [AppPalette.light]),
        home: Scaffold(
          body: ListView(
            children: [
              ProviderWorkspaceSection(
                providerId: 'antigravity',
                projects: [
                  MapEntry('DemoProj', [_mkSession('a1', 'antigravity', 'AGY 对话')]),
                ],
                pinnedProjectNames: const {},
                pinnedSessionIds: const {},
                streamingIds: const {},
                onOpenSession: (_) {},
                onLongPressProject: (_) {},
                onLongPressSession: (_) {},
              ),
              ProviderWorkspaceSection(
                providerId: 'codex',
                projects: [
                  MapEntry('DemoProj', [_mkSession('c1', 'codex', 'Codex 对话')]),
                ],
                pinnedProjectNames: const {},
                pinnedSessionIds: const {},
                streamingIds: const {},
                onOpenSession: (_) {},
                onLongPressProject: (_) {},
                onLongPressSession: (_) {},
              ),
            ],
          ),
        ),
      ),
    );
    expect(find.text('Antigravity'), findsOneWidget);
    expect(find.text('Codex'), findsOneWidget);
    expect(find.text('DemoProj'), findsNWidgets(2));
    expect(find.text('AGY 对话'), findsOneWidget);
    expect(find.text('Codex 对话'), findsOneWidget);

    await tester.tap(find.text('Codex'));
    await tester.pump();
    expect(find.text('AGY 对话'), findsOneWidget);
    expect(find.text('Codex 对话'), findsNothing);
  });

  test('isUngroupedProjectName identifies standalone session groups', () {
    expect(isUngroupedProjectName(''), isTrue);
    expect(isUngroupedProjectName('未分组'), isTrue);
    expect(isUngroupedProjectName(' Ungrouped '), isTrue);
    expect(isUngroupedProjectName('antigravity-remote-app'), isFalse);
  });

  testWidgets('ProviderFilterDropdown switches selected agent via bottom sheet',
      (tester) async {
    String? selected;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light().copyWith(extensions: const [AppPalette.light]),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (ctx, setState) => ProviderFilterDropdown(
              selectedId: selected,
              options: const [
                ProviderFilterOption(id: null, label: '全部应用', count: 89),
                ProviderFilterOption(
                  id: 'dsh',
                  label: 'DeepSeek',
                  count: 5,
                  online: true,
                ),
              ],
              onChanged: (id) => setState(() => selected = id),
            ),
          ),
        ),
      ),
    );
    expect(find.text('全部应用'), findsOneWidget);
    expect(find.text('89'), findsOneWidget);

    await tester.tap(find.text('全部应用'));
    await tester.pumpAndSettle();
    expect(find.text('DeepSeek'), findsOneWidget);

    await tester.tap(find.text('DeepSeek'));
    await tester.pumpAndSettle();
    expect(selected, 'dsh');
    expect(find.text('DeepSeek'), findsOneWidget);
  });

  testWidgets('CreateSessionSheet hides uninstalled agents by default and fills recent project workdir',
      (tester) async {
    CreateSessionInput? result;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light().copyWith(extensions: const [AppPalette.light]),
        home: Builder(
          builder: (ctx) => Scaffold(
            body: TextButton(
              onPressed: () async {
                result = await showModalBottomSheet<CreateSessionInput>(
                  context: ctx,
                  isScrollControlled: true,
                  builder: (_) => const CreateSessionSheet(
                    providers: [
                      AgentProviderInfo(
                        id: 'antigravity',
                        name: 'Antigravity',
                        available: true,
                        models: [
                          ModelOption(id: 'm1', name: 'M1'),
                          ModelOption(id: 'm2', name: 'M2'),
                        ],
                      ),
                      AgentProviderInfo(
                        id: 'codex',
                        name: 'ChatGPT / Codex',
                        available: true,
                        models: [
                          ModelOption(id: 'm3', name: 'M3'),
                        ],
                      ),
                      AgentProviderInfo(
                        id: 'claude',
                        name: 'Claude Code',
                        available: false,
                        models: [],
                      ),
                    ],
                    recentProjects: [
                      CreateProjectOption(
                        name: 'meshdesk',
                        workdir: r'E:\apps\meshdesk',
                      ),
                    ],
                  ),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('Antigravity'), findsOneWidget);
    expect(find.text('Codex'), findsOneWidget);
    expect(find.textContaining('Claude ·'), findsNothing);

    await tester.tap(find.text('Codex'));
    await tester.pumpAndSettle();
    expect(find.text('M3'), findsOneWidget);
    await tester.tap(find.text('meshdesk'));
    await tester.pumpAndSettle();

    await tester.tap(find.textContaining('Codex').last);
    await tester.pumpAndSettle();
    expect(result, isNotNull);
    expect(result!.providerId, 'codex');
    expect(result!.model, 'm3');
    expect(result!.workdir, r'E:\apps\meshdesk');
  });

  test('WorkspacePrefs persists watched important sessions', () async {
    SharedPreferences.setMockInitialValues({});
    await WorkspacePrefs.instance.ensureLoaded();
    expect(WorkspacePrefs.instance.isSessionWatched('s_imp'), isFalse);
    await WorkspacePrefs.instance.toggleWatchSession('s_imp');
    expect(WorkspacePrefs.instance.isSessionWatched('s_imp'), isTrue);
    await WorkspacePrefs.instance.toggleWatchSession('s_imp');
    expect(WorkspacePrefs.instance.isSessionWatched('s_imp'), isFalse);
  });
}
