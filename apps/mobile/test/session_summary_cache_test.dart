import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshdesk_mobile/app_theme.dart';
import 'package:meshdesk_mobile/models/bridge_models.dart';
import 'package:meshdesk_mobile/models/remote_device.dart';
import 'package:meshdesk_mobile/screens/direct_workspace_screen.dart';
import 'package:meshdesk_mobile/services/session_summary_cache.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

List<AgentSession> _catalog() => List.generate(145, (i) {
  final project = i == 144 ? 'old-project' : 'repo-${i ~/ 10}';
  return AgentSession(
    id: 'cdx_$i',
    providerId: 'codex',
    projectName: project,
    title: 'Task $i',
    workdir: '/repo/$project',
    updatedAt: DateTime.utc(2026, 12, 10).subtract(Duration(hours: i)),
    originForm: 'desktop',
    remoteSessionId: '$i',
  );
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('the full catalog survives restart, isolated by host, without chat bodies', () async {
    final catalog = _catalog();
    await SessionSummaryCache.save('pc', catalog);
    await SessionSummaryCache.save('other', catalog.take(1).toList());
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final restored = SessionSummaryCache.read(prefs, 'pc');
    expect(restored.map((s) => s.id), catalog.map((s) => s.id));
    expect(restored.last.projectName, 'old-project');
    expect(restored.last.originForm, 'desktop');
    expect(restored.last.remoteSessionId, '144');
    expect(SessionSummaryCache.read(prefs, 'other'), hasLength(1));
    expect(prefs.getString('meshdesk_sessions_pc'), isNot(contains('"messages"')));
    await SessionSummaryCache.save('pc', []);
    expect(SessionSummaryCache.read(prefs, 'pc'), isEmpty);
  });

  test('a new pairing cannot inherit previous titles, even when host id is reused', () async {
    final prefs = await SharedPreferences.getInstance();
    await SessionSummaryCache.save('pc', _catalog(), clientId: 'old');
    expect(SessionSummaryCache.read(prefs, 'pc', clientId: 'old'), hasLength(145));
    expect(SessionSummaryCache.read(prefs, 'pc', clientId: 'new'), isEmpty);
    expect(SessionSummaryCache.read(prefs, 'pc'), isEmpty);
    await SessionSummaryCache.save('other', _catalog(), clientId: 'other');
    await SessionSummaryCache.forgetCatalog('pc', previousClient: 'old');
    expect(SessionSummaryCache.read(prefs, 'pc', clientId: 'old'), isEmpty);
    expect(SessionSummaryCache.read(prefs, 'other', clientId: 'other'), hasLength(145));
    await SessionSummaryCache.save('pc', _catalog(), clientId: 'new');
    await SessionSummaryCache.saveTurns(prefs, 'pc', 'new', 11, {});
    await SessionSummaryCache.forgetCatalog('pc', previousClient: 'old');
    await SessionSummaryCache.forgetTurns('pc', previousClient: 'old');
    expect(SessionSummaryCache.read(prefs, 'pc', clientId: 'new'), hasLength(145));
    expect(SessionSummaryCache.readTurns(prefs, 'pc', 'new')?.cursor, 11);
  });

  test('turn cursors are isolated by pairing and removed on unpair', () async {
    final prefs = await SharedPreferences.getInstance();
    await SessionSummaryCache.saveTurns(prefs, 'a', 'client', 13, {'sent'});
    expect(SessionSummaryCache.readTurns(prefs, 'a', 'client')?.delivered, ['sent']);
    expect(SessionSummaryCache.readTurns(prefs, 'b', 'client'), isNull);
    expect(SessionSummaryCache.readTurns(prefs, 'a', 'repaired'), isNull);
    await SessionSummaryCache.forgetTurns('a');
    expect(SessionSummaryCache.readTurns(prefs, 'a', 'client'), isNull);
  });

  test('old running flags are never treated as live evidence at startup', () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      'meshdesk_sessions_pc',
      jsonEncode([
        {'id': 'cached', 'title': 'cached task', 'running': true},
      ]),
    );
    final row = SessionSummaryCache.read(prefs, 'pc').single;
    expect(row.running, isFalse);
    expect(row.title, 'cached task');
  });

  test('previous caches without origin or remote id still load', () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      'meshdesk_sessions_pc',
      jsonEncode([
        {'id': 'cdx_old', 'title': 'old', 'workdir': '/repo/demo'},
      ]),
    );
    expect(SessionSummaryCache.read(prefs, 'pc').single.projectName, 'demo');
  });

  testWidgets('offline project search finds the 145th Codex session', (tester) async {
    await SessionSummaryCache.save('pc', _catalog());
    final device = RemoteDevice(
      id: 'pc',
      name: 'offline',
      mode: ConnectionMode.directBridge,
      endpoint: 'http://127.0.0.1:7890',
      createdAt: DateTime.utc(2026),
    );
    await tester.pumpWidget(
      ShadApp.custom(
        themeMode: ThemeMode.dark,
        darkTheme: AppTheme.shadDark(),
        appBuilder: (context) => MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(body: DirectWorkspaceScreen(device: device, embedded: true)),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.byKey(const ValueKey('catalog_search')));
    await tester.pump();
    await tester.enterText(find.byType(EditableText).first, 'old-proj');
    await tester.pumpAndSettle();
    expect(find.text('old-project'), findsOneWidget);
    expect(find.text('Task 144'), findsOneWidget);
    expect(find.text('Task 0'), findsNothing);
  });
}
