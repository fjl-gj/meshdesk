import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshdesk_mobile/app_theme.dart';
import 'package:meshdesk_mobile/models/bridge_models.dart';
import 'package:meshdesk_mobile/widgets/project_session_group.dart';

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
}
