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
  testWidgets('ProjectSessionGroup always shows provider sub-header even for 1 provider',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light().copyWith(extensions: const [AppPalette.light]),
        home: Scaffold(
          body: ProjectSessionGroup(
            projectName: 'DemoProj',
            initiallyExpanded: true,
            sessions: [_mkSession('s1', 'codex', '修复登录')],
            onOpenSession: (_) {},
          ),
        ),
      ),
    );
    expect(find.text('ChatGPT · Codex'), findsOneWidget);
    expect(find.text('修复登录'), findsOneWidget);
  });

  testWidgets('ProjectSessionGroup shows all providers collapsed cleanly when >=2 providers',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light().copyWith(extensions: const [AppPalette.light]),
        home: Scaffold(
          body: ProjectSessionGroup(
            projectName: 'DemoProj',
            initiallyExpanded: true,
            sessions: [
              _mkSession('s1', 'codex', 'Codex 任务'),
              _mkSession('s2', 'antigravity', 'AGY 任务'),
            ],
            onOpenSession: (_) {},
          ),
        ),
      ),
    );
    expect(find.text('ChatGPT · Codex'), findsOneWidget);
    expect(find.text('Antigravity'), findsOneWidget);
    expect(find.text('Codex 任务'), findsNothing);

    await tester.tap(find.text('ChatGPT · Codex'));
    await tester.pump();
    expect(find.text('Codex 任务'), findsOneWidget);
    expect(find.text('AGY 任务'), findsNothing);
  });
}
