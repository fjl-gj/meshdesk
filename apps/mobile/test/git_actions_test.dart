import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshdesk_mobile/app_theme.dart';
import 'package:meshdesk_mobile/l10n/app_strings.dart';
import 'package:meshdesk_mobile/models/bridge_models.dart';
import 'package:meshdesk_mobile/models/remote_device.dart';
import 'package:meshdesk_mobile/screens/git_diff_screen.dart';
import 'package:meshdesk_mobile/services/direct_bridge_client.dart';

GitStatusSnapshot snapshot({String dir = '/a', String version = 'v1'}) =>
    GitStatusSnapshot.fromJson({
      'isGitRepo': true,
      'branch': 'main',
      'workdir': dir,
      'files': [
        {
          'path': ' draft.txt',
          'untracked': true,
          'status': '?',
          'version': version,
        },
        {
          'path': 'draft.txt',
          'status': 'R',
          'originalPath': 'old',
          'version': 'other',
        },
      ],
    });

class _GitClient implements DirectBridgeClient {
  GitStatusSnapshot status = snapshot();
  final requests = <Invocation>[];
  final discard = Completer<GitStatusSnapshot>();
  final diff = Completer<({String diff, bool truncated})>();
  @override
  dynamic noSuchMethod(Invocation call) {
    requests.add(call);
    switch (call.memberName) {
      case #getSessionGitStatus:
        return Future.value(status);
      case #getSessionGitDiff:
        return diff.future;
      case #discardSessionGitFile:
        return discard.future;
      case #commitSessionGitChanges:
        return Future.value((commitHash: 'hash', status: status));
      default:
        return super.noSuchMethod(call);
    }
  }
}

Future<void> open(
  WidgetTester tester,
  DirectBridgeClient client, {
  String dir = '/a',
  String access = 'control',
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData.light().copyWith(extensions: const [AppPalette.light]),
      home: GitDiffScreen(
        client: client,
        session: AgentSession.fromJson({
          'id': 'same',
          'workdir': dir,
          'providerId': 'codex',
          'projectAccess': access,
        }),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final undo = find.byWidgetPredicate(
    (w) => w is IconButton && w.tooltip == S.t('回退此文件', 'Discard file'),
  );
  final commit = find.text(S.t('提交变更', 'Commit'));
  test(
    'replacement groups respect segments, renames and independent roots',
    () {
      GitReplacements groups(String dir) => GitReplacements(
        GitStatusSnapshot.fromJson({
          'workdir': dir,
          'files': [
            {'path': 'Docs/a'},
            {'path': 'docs'},
            {'path': 'new', 'originalPath': 'file'},
            {'path': 'file/nested/b'},
            {'path': 'file-old'},
            {'path': ' file/c'},
          ],
        }),
      );
      final posix = groups('/a');
      expect(posix.contains('Docs/a'), isFalse);
      expect(posix.contains('file-old'), isFalse);
      expect(posix.contains(' file/c'), isFalse);
      expect(posix.hasPartialGroup({'new'}), isTrue);
      final win = groups(r'C:\repo');
      expect(win.hasPartialGroup({'docs'}), isTrue);
      expect(win.hasPartialGroup({'docs', 'Docs/a'}), isFalse);
      expect(win.hasPartialGroup({'new', 'file/nested/b'}), isFalse);
    },
  );

  testWidgets(
    'replacement cannot discard or commit a subset or delegate to AI',
    (tester) async {
      final client = _GitClient()
        ..status = GitStatusSnapshot.fromJson({
          'isGitRepo': true,
          'branch': 'main',
          'workdir': '/a',
          'files': [
            {
              'path': 'docs',
              'status': '?',
              'untracked': true,
              'version': 'new',
            },
            {'path': 'docs/a', 'status': 'D', 'version': 'a'},
            {'path': 'docs/b', 'status': 'D', 'version': 'b'},
          ],
        });
      await open(tester, client);
      final blocked = find.byWidgetPredicate(
        (w) =>
            w is IconButton &&
            w.tooltip ==
                S.t(
                  '文件与目录互换，不能单独撤销',
                  'Cannot discard one part of a file/directory replacement',
                ),
      );
      expect(blocked, findsNWidgets(3));
      for (final button in tester.widgetList<IconButton>(blocked)) {
        expect(button.onPressed, isNull);
      }
      await tester.tap(commit);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<OutlinedButton>(
              find.widgetWithText(OutlinedButton, S.t('交由 AI 提交', 'Ask AI')),
            )
            .onPressed,
        isNull,
      );
      final rows = find.byType(CheckboxListTile);
      for (final index in [1, 2]) {
        await tester.tap(rows.at(index));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text(S.t('提交 (1 文件)', 'Commit (1)')));
      await tester.pumpAndSettle();
      expect(client.requests, hasLength(1));
      for (final index in [1, 2]) {
        await tester.tap(rows.at(index));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text(S.t('提交 (3 文件)', 'Commit (3)')));
      await tester.pumpAndSettle();
      expect(client.requests, hasLength(2));
      expect(client.requests.last.namedArguments[#versions], {
        'docs': 'new',
        'docs/a': 'a',
        'docs/b': 'b',
      });
    },
  );

  testWidgets(
    'discard pins exact row and reloads after conflict without replay',
    (tester) async {
      final client = _GitClient();
      await open(tester, client);
      expect(find.text('" draft.txt"'), findsOneWidget);
      expect(find.text('old → draft.txt'), findsOneWidget);
      final staged = find.byWidgetPredicate(
        (w) =>
            w is IconButton &&
            w.tooltip ==
                S.t(
                  '请在 Git 中处理暂存的新增或重命名',
                  'Use Git for staged additions and renames',
                ),
      );
      expect(tester.widget<IconButton>(staged).onPressed, isNull);
      await tester.tap(undo.first);
      await tester.pumpAndSettle();
      await tester.tap(find.text(S.t('删除', 'Delete')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      final write = client.requests.last;
      expect(write.memberName, #discardSessionGitFile);
      expect(write.positionalArguments, ['same', ' draft.txt']);
      expect(write.namedArguments[#version], 'v1');
      expect(tester.widget<IconButton>(undo.first).onPressed, isNull);
      client.status = snapshot(version: 'v2');
      client.discard.completeError(Exception('409'));
      await tester.pumpAndSettle();
      expect(client.requests.map((r) => r.memberName), [
        #getSessionGitStatus,
        #discardSessionGitFile,
        #getSessionGitStatus,
      ]);
      await tester.tap(find.text('" draft.txt"'));
      await tester.pump();
      expect(client.requests.last.namedArguments[#version], 'v2');
      client.diff.complete((diff: '+new', truncated: false));
      await tester.pumpAndSettle();
      expect(find.text('+new'), findsOneWidget);
    },
  );

  for (final sameFrame in [false, true]) {
    testWidgets(
      'commit sends only selected paths and versions (same frame: $sameFrame)',
      (tester) async {
        final client = _GitClient();
        await open(tester, client);
        await tester.tap(commit);
        await tester.pumpAndSettle();
        await tester.tap(find.byType(CheckboxListTile).last);
        if (!sameFrame) await tester.pumpAndSettle();
        // No pump in the fast case. The previous button is still on screen.
        final count = sameFrame ? 2 : 1;
        await tester.tap(find.text(S.t('提交 ($count 文件)', 'Commit ($count)')));
        await tester.pumpAndSettle();
        expect(client.requests, hasLength(2));
        final write = client.requests.last;
        expect(write.memberName, #commitSessionGitChanges);
        expect(write.namedArguments[#paths], [' draft.txt']);
        expect(write.namedArguments[#versions], {' draft.txt': 'v1'});
        expect(write.namedArguments[#stageAll], isFalse);
        expect(write.namedArguments[#message], 'chore: add  draft.txt');
      },
    );
  }

  testWidgets('partial replacement cannot use a same-frame commit button', (tester) async {
    final client = _GitClient()
      ..status = GitStatusSnapshot.fromJson({
        'isGitRepo': true,
        'workdir': '/a',
        'files': [
          {'path': 'docs', 'status': '?', 'untracked': true, 'version': '1'},
          {'path': 'docs/readme.md', 'status': 'D', 'version': '2'},
        ],
      });
    await open(tester, client);
    await tester.tap(commit);
    await tester.pumpAndSettle();
    await tester.tap(find.byType(CheckboxListTile).last);
    await tester.tap(find.text(S.t('提交 (2 文件)', 'Commit (2)')));
    await tester.pumpAndSettle();
    expect(client.requests, hasLength(1));
    expect(find.text(S.t('提交 (1 文件)', 'Commit (1)')), findsOneWidget);
  });

  testWidgets('same-frame changes and double tap submit the final suggestion once', (tester) async {
    final client = _GitClient()
      ..status = GitStatusSnapshot.fromJson({
        'isGitRepo': true,
        'workdir': '/a',
        'files': [
          for (final path in ['one', 'two', 'three'])
            {'path': path, 'status': 'M', 'version': path},
        ],
      });
    await open(tester, client);
    await tester.tap(commit);
    await tester.pumpAndSettle();
    final rows = find.byType(CheckboxListTile);
    await tester.tap(rows.first);
    await tester.tap(rows.last);
    final button = find.text(S.t('提交 (3 文件)', 'Commit (3)'));
    final confirm = tester.widget<FilledButton>(find.ancestor(
      of: button,
      matching: find.byWidgetPredicate((w) => w is FilledButton),
    )).onPressed!;
    await tester.tap(button);
    // The route no longer takes pointer events, but a queued callback can still run.
    confirm();
    await tester.pumpAndSettle();
    expect(client.requests, hasLength(2));
    final write = client.requests.last;
    expect(write.namedArguments[#paths], ['two']);
    expect(write.namedArguments[#message], 'chore: update two');
    expect(find.byType(GitDiffScreen), findsOneWidget);
  });

  testWidgets('same-frame deselection blocks AI delegation and keeps custom message', (tester) async {
    final client = _GitClient();
    await open(tester, client);
    await tester.tap(commit);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '  custom  ');
    await tester.tap(find.byType(CheckboxListTile).last);
    await tester.tap(find.text(S.t('交由 AI 提交', 'Ask AI')));
    await tester.pumpAndSettle();
    expect(client.requests, hasLength(1));
    await tester.tap(find.text(S.t('提交 (1 文件)', 'Commit (1)')));
    await tester.pumpAndSettle();
    final write = client.requests.last;
    expect(write.namedArguments[#paths], [' draft.txt']);
    expect(write.namedArguments[#message], 'custom');
  });

  testWidgets('commit rechecks a cleared message and an empty selection before repaint', (tester) async {
    final client = _GitClient();
    await open(tester, client);
    await tester.tap(commit);
    await tester.pumpAndSettle();
    final button = find.text(S.t('提交 (2 文件)', 'Commit (2)'));
    await tester.enterText(find.byType(TextField), '  ');
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(client.requests, hasLength(1));
    await tester.enterText(find.byType(TextField), 'manual');
    await tester.pumpAndSettle();
    await tester.tap(find.byType(CheckboxListTile).first);
    await tester.tap(find.byType(CheckboxListTile).last);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(client.requests, hasLength(1));
    expect(find.text(S.t('提交 (0 文件)', 'Commit (0)')), findsOneWidget);
  });

  for (final action in ['commit', 'discard']) {
    testWidgets('partial Git $action shows the error and refreshes without replay', (tester) async {
      final device = RemoteDevice(
        id: 'partial-$action',
        name: 'test',
        mode: ConnectionMode.directBridge,
        endpoint: 'https://git.example.invalid',
        createdAt: DateTime.now(),
        clientDeviceId: 'fixture',
        sharedKey: base64.encode(List.filled(32, 1)),
      );
      final calls = <String>[];
      const message = 'Git operation applied. Check the index.';
      addTearDown(() => DirectBridgeClient.resetConnectionPool(device.id));
      await http.runWithClient(() async {
        await open(tester, DirectBridgeClient(device));
        await tester.tap(action == 'commit' ? commit : undo.first);
        await tester.pumpAndSettle();
        await tester.tap(find.text(action == 'commit'
            ? S.t('提交 (1 文件)', 'Commit (1)')
            : S.t('删除', 'Delete')));
        await tester.pumpAndSettle();
        expect(calls, ['GET status', 'POST $action', 'GET status']);
        expect(find.text(message), findsOneWidget);
        expect(find.text('before.txt'), findsNothing);
        expect(find.text('after.txt'), findsOneWidget);
      }, () => MockClient((request) async {
        calls.add('${request.method} ${request.url.pathSegments.last}');
        if (request.method == 'POST') {
          return http.Response(jsonEncode({'status': 'partial', 'error': message}), 409);
        }
        return http.Response(jsonEncode({
          'isGitRepo': true, 'workdir': '/a',
          'files': [
            {
              'path': calls.length == 1 ? 'before.txt' : 'after.txt',
              'status': '?', 'untracked': true, 'version': 'v${calls.length}',
            },
          ],
        }), 200);
      }));
    });
  }

  testWidgets(
    'unversioned list allows diff only and ignores late response after project switch',
    (tester) async {
      final client = _GitClient()..status = snapshot(version: '');
      await open(tester, client);
      expect(commit, findsNothing);
      expect(tester.widget<IconButton>(undo.first).onPressed, isNull);
      await tester.tap(find.text('" draft.txt"'));
      await tester.pump();
      expect(client.requests.last.memberName, #getSessionGitDiff);
      client.status = snapshot(dir: '/b');
      await open(tester, client, dir: '/b', access: 'chat');
      client.diff.complete((diff: '+old', truncated: false));
      await tester.pumpAndSettle();
      expect(find.text('+old'), findsNothing);
      expect(commit, findsNothing);
      expect(tester.widget<IconButton>(undo.first).onPressed, isNull);
      await open(tester, client);
      expect(find.text('" draft.txt"'), findsNothing);
      expect(commit, findsNothing);
    },
  );
}
