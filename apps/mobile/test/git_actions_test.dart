import 'dart:async';
import 'dart:convert';
import 'dart:io' show HandshakeException;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshdesk_mobile/app_theme.dart';
import 'package:meshdesk_mobile/l10n/app_strings.dart';
import 'package:meshdesk_mobile/models/bridge_models.dart';
import 'package:meshdesk_mobile/models/remote_device.dart';
import 'package:meshdesk_mobile/screens/git_diff_screen.dart';
import 'package:meshdesk_mobile/services/bridge_event_bus.dart';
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
  _GitClient({int pairing = 1})
      : device = RemoteDevice(
          id: 'git-fixture',
          name: 'test',
          mode: ConnectionMode.directBridge,
          endpoint: 'https://git.example.invalid',
          createdAt: DateTime.utc(2026),
          clientDeviceId: 'fixture',
          sharedKey: base64.encode(List.filled(32, pairing)),
        );

  @override
  final RemoteDevice device;
  GitStatusSnapshot status = snapshot();
  final requests = <Invocation>[];
  final discard = Completer<GitStatusSnapshot>();
  Completer<({String commitHash, GitStatusSnapshot status})>? pendingCommit;
  var checkedSession = Completer<AgentSession>();
  Iterable<Invocation> get writes => requests.where(
      (r) => r.memberName == #commitSessionGitChanges || r.memberName == #discardSessionGitFile);
  var diff = Completer<({String diff, bool truncated})>();
  @override
  dynamic noSuchMethod(Invocation call) {
    requests.add(call);
    switch (call.memberName) {
      case #getSession:
        return checkedSession.future;
      case #getSessionGitStatus:
        return Future.value(status);
      case #getSessionGitDiff:
        return diff.future;
      case #discardSessionGitFile:
        return discard.future;
      case #commitSessionGitChanges:
        return pendingCommit?.future ?? Future.value((commitHash: 'hash', status: status));
      default:
        return super.noSuchMethod(call);
    }
  }
}

AgentSession gitSession({String dir = '/a', String access = 'control', String id = 'same'}) =>
    AgentSession.fromJson({
      'id': id,
      'workdir': dir,
      'providerId': 'codex',
      'projectAccess': access,
    });

Future<void> open(
  WidgetTester tester,
  DirectBridgeClient client, {
  String dir = '/a',
  String access = 'control',
  String id = 'same',
  bool settle = true,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData.light().copyWith(extensions: const [AppPalette.light]),
      home: GitDiffScreen(
        client: client,
        session: gitSession(dir: dir, access: access, id: id),
      ),
    ),
  );
  if (settle) await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final undo = find.byWidgetPredicate(
    (w) => w is IconButton && w.tooltip == S.t('回退此文件', 'Discard file'),
  );
  final commit = find.text(S.t('提交变更', 'Commit'));
  for (final code in [502, 503, 403, 429]) {
    test('preview read failure distinguishes offline, relay and access without a replay ($code)', () async {
      final device = _GitClient().device;
      final client = DirectBridgeClient(device);
      DirectBridgeClient.resetConnectionPool(device.id);
      addTearDown(() => DirectBridgeClient.resetConnectionPool(device.id));
      final requests = <String>[];
      final message = switch (code) {
        502 => S.t('电脑暂时离线，恢复连接后请重试。', 'Computer offline. Retry after it reconnects.'),
        503 => S.t('中继暂不可用，请稍后重试。', 'Relay unavailable. Try again shortly.'),
        403 => S.t('无法访问此内容，请核对项目权限。', 'Cannot access this content. Check project permissions.'),
        _ => S.t('请求过于频繁，请稍后重试。', 'Too many requests. Try again shortly.'),
      };
      await http.runWithClient(() async {
        for (final read in <Future<Object> Function()>[
          () => client.getSessionGitStatus('same'),
          () => client.getSessionGitDiff('same', 'sample.txt'),
          () => client.downloadArtifactBytes('same', 'sample.txt'),
        ]) {
          await expectLater(read(), throwsA(isA<SessionRequestException>()
              .having((e) => e.statusCode, 'status', code)
              .having((e) => SessionRequestException.readMessage(e, 'fallback'), 'safe reason', message)));
        }
        expect(requests, ['GET status', 'POST diff', 'POST artifact']);
      }, () => MockClient((request) async {
        requests.add('${request.method} ${request.url.pathSegments.last}');
        final detail = code == 502 ? "bridge node 'test-private-node' is offline" : 'test-private-node';
        return http.Response(jsonEncode({'error': detail}), code);
      }));
    });
  }

  for (final recover in [true, false]) {
    testWidgets('review reconnect signs at most one extra Git status GET (recover: $recover)', (tester) async {
      final device = _GitClient().device;
      final requests = <http.Request>[];
      DirectBridgeClient.resetConnectionPool(device.id);
      addTearDown(() => DirectBridgeClient.resetConnectionPool(device.id));
      await http.runWithClient(() async {
        await open(tester, DirectBridgeClient(device));
        expect(requests.map((r) => r.method), ['GET', 'GET']);
        expect(requests.every((r) => r.url.path == '/api/v1/sessions/same/git/status'), isTrue);
        final nonces = requests.map((r) => r.headers['X-MeshDesk-Nonce']).toSet();
        expect(nonces, hasLength(2));
        expect(nonces, isNot(contains(null)));
        expect(find.textContaining('private.example.invalid'), findsNothing);
        if (!recover) {
          expect(commit, findsNothing);
          expect(find.text(const SessionRequestException(null, BridgeFailure.transport).toString()), findsOneWidget);
          await tester.tap(find.text(S.t('重试', 'Retry')));
          await tester.pumpAndSettle();
          expect(requests, hasLength(3));
        }
        expect(find.text('change.txt'), findsOneWidget);
      }, () => MockClient((request) async {
        requests.add(request);
        if (requests.length <= (recover ? 1 : 2)) throw const HandshakeException('private.example.invalid');
        return http.Response(jsonEncode({
          'isGitRepo': true, 'workdir': '/a',
          'files': [{'path': 'change.txt', 'status': 'M', 'version': 'v1'}],
        }), 200);
      }));
    });
  }

  testWidgets('review reconnect drops the file list until a denied diff is reauthorized', (tester) async {
    final client = _GitClient();
    await open(tester, client);
    await tester.tap(find.text('" draft.txt"'));
    client.diff.completeError(const SessionRequestException(403, BridgeFailure.auth));
    await tester.pump();
    await tester.pump();
    expect(find.text('" draft.txt"'), findsNothing);
    expect(commit, findsNothing);
    expect(client.requests.last.memberName, #getSession);
    client.checkedSession.completeError(const SessionAccessDenied());
    await tester.pumpAndSettle();
    expect(client.requests.where((r) => r.memberName == #getSessionGitDiff), hasLength(1));
    expect(client.requests.where((r) => r.memberName == #getSessionGitStatus), hasLength(1));
    expect(client.writes, isEmpty);
    expect(find.text('" draft.txt"'), findsNothing);
    expect(commit, findsNothing);
  });

  testWidgets('review reconnect cannot cache a failed diff as code or retry its POST automatically', (tester) async {
    final client = _GitClient();
    await open(tester, client);
    await tester.tap(find.text('" draft.txt"'));
    client.diff.completeError(const HandshakeException('private.example.invalid'));
    await tester.pumpAndSettle();
    final fullScreen = find.byTooltip(S.t('全屏/横屏查看 Diff', 'Fullscreen diff'));
    expect(fullScreen, findsNothing);
    expect(find.textContaining('private.example.invalid'), findsNothing);
    expect(client.requests.where((r) => r.memberName == #getSessionGitDiff), hasLength(1));
    client.diff = Completer<({String diff, bool truncated})>();
    final retry = find.text(S.t('重试', 'Retry'));
    await tester.tap(retry);
    await tester.tap(retry);
    await tester.pump();
    client.diff.complete((diff: '+restored', truncated: false));
    await tester.pumpAndSettle();
    expect(fullScreen, findsOneWidget);
    expect(find.text('+restored'), findsOneWidget);
    expect(client.requests.where((r) => r.memberName == #getSessionGitDiff), hasLength(2));
    expect(client.writes, isEmpty);
  });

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

  for (final mode in ['same frame', 'repaint before commit', 'separate frames']) {
    testWidgets('two taps toggle a Git path twice ($mode)', (tester) async {
      final client = _GitClient();
      await open(tester, client);
      await tester.tap(commit);
      await tester.pumpAndSettle();
      final tile = find.byType(CheckboxListTile).last;
      await tester.tap(tile);
      await tester.pumpAndSettle();
      expect(tester.widget<CheckboxListTile>(tile).value, isFalse);
      Future<void> tapAt(Finder target, int start) async {
        final gesture = await tester.createGesture();
        await gesture.down(tester.getCenter(target), timeStamp: Duration(milliseconds: start));
        await gesture.up(timeStamp: Duration(milliseconds: start + 45));
      }
      await tapAt(tile, 1000);
      if (mode == 'separate frames') await tester.pumpAndSettle();
      await tapAt(tile, 1120);
      if (mode != 'same frame') await tester.pumpAndSettle();
      expect(tester.widget<CheckboxListTile>(tile).value, isFalse);
      await tapAt(find.text(S.t('提交 (1 文件)', 'Commit (1)')), 1240);
      await tester.pumpAndSettle();
      expect(client.requests, hasLength(2));
      final write = client.requests.last;
      expect(write.memberName, #commitSessionGitChanges);
      expect(write.namedArguments[#paths], [' draft.txt']);
      expect(write.namedArguments[#versions], {' draft.txt': 'v1'});
      expect(write.namedArguments[#message], 'chore: add  draft.txt');
    });
  }

  for (final swap in [false, true]) {
    testWidgets('commit must display newly selected paths first (swap: $swap)', (tester) async {
      final client = _GitClient();
      await open(tester, client);
      await tester.tap(commit);
      await tester.pumpAndSettle();
      final rows = find.byType(CheckboxListTile);
      await tester.tap(rows.last);
      await tester.pumpAndSettle();
      await tester.tap(rows.last);
      if (swap) await tester.tap(rows.first);
      await tester.tap(find.text(S.t('提交 (1 文件)', 'Commit (1)')));
      await tester.pumpAndSettle();
      expect(client.requests, hasLength(1));
      expect(tester.widget<CheckboxListTile>(rows.last).value, isTrue);
      expect(tester.widget<CheckboxListTile>(rows.first).value, !swap);
      final count = swap ? 1 : 2;
      await tester.tap(find.text(S.t('提交 ($count 文件)', 'Commit ($count)')));
      await tester.pumpAndSettle();
      expect(client.requests, hasLength(2));
      final write = client.requests.last;
      expect(write.namedArguments[#paths], [if (!swap) ' draft.txt', 'draft.txt']);
      expect(write.namedArguments[#stageAll], isFalse);
    });
  }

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

  const message = 'custom review message';
  final rows = find.byType(CheckboxListTile);
  final editor = find.byType(TextField);
  final saved = find.text(S.t('提交说明已保留，请重新打开提交窗口并勾选文件。',
      'Commit message saved. Reopen Commit and select files again.'));
  final submit = find.text(S.t('提交 (1 文件)', 'Commit (1)'));
  final delete = find.text(S.t('删除', 'Delete'));
  final empty = find.text(S.t('提交 (0 文件)', 'Commit (0)'));
  FilledButton button(WidgetTester tester, Finder label) => tester.widget<FilledButton>(
      find.ancestor(of: label, matching: find.byWidgetPredicate((w) => w is FilledButton)));
  GitStatusSnapshot single(String path) => GitStatusSnapshot.fromJson({
    'isGitRepo': true, 'workdir': '/a',
    'files': [{'path': path, 'version': 'rev-$path', 'status': '?', 'untracked': true}],
  });

  Future<void> editCommit(WidgetTester tester, _GitClient client) async {
    client.status = single('alpha.txt');
    await open(tester, client);
    await tester.tap(commit);
    await tester.pumpAndSettle();
    await tester.enterText(editor, message);
    await tester.pumpAndSettle();
  }

  Future<void> accessChanged(WidgetTester tester, _GitClient client) async {
    BridgeEventBus.forDevice(client.device.id).emitForTest(
      const BridgeHubEvent(type: 'project_access_changed'),
    );
    await tester.pump();
    await tester.pump();
    expect(client.requests.last.memberName, #getSession);
    expect(find.textContaining('alpha.txt'), findsNothing);
    expect(editor, findsNothing);
    expect(delete, findsNothing);
    expect(submit, findsNothing);
    expect(saved, findsNothing);
    expect(client.writes, isEmpty);
  }

  for (final mode in ['same', 'new files', 'late first check']) {
    testWidgets('review Git files again without losing the message ($mode)', (tester) async {
      final client = _GitClient();
      await editCommit(tester, client);
      final oldConfirm = button(tester, submit).onPressed!;
      await accessChanged(tester, client);
      final first = client.checkedSession;
      if (mode == 'late first check') {
        client.checkedSession = Completer<AgentSession>();
        await accessChanged(tester, client);
      }
      final path = mode == 'same' ? 'alpha.txt' : 'beta.txt';
      client.status = single(path);
      client.checkedSession.complete(gitSession());
      await tester.pumpAndSettle();
      if (mode == 'late first check') {
        first.complete(gitSession(dir: '/other'));
        await tester.pumpAndSettle();
      }
      expect(saved, findsOneWidget);
      await tester.tap(commit);
      await tester.pumpAndSettle();
      oldConfirm(); // A stale callback cannot act on the new sheet.
      await tester.pumpAndSettle();
      expect(client.writes, isEmpty);
      expect(tester.widget<TextField>(editor).controller!.text, message);
      expect(tester.widget<CheckboxListTile>(rows).value, isFalse);
      expect(button(tester, empty).onPressed, isNull);
      await tester.tap(rows);
      await tester.pumpAndSettle();
      await tester.tap(submit);
      await tester.pumpAndSettle();
      final write = client.writes.single;
      expect(write.memberName, #commitSessionGitChanges);
      expect(write.namedArguments[#message], message);
      expect(write.namedArguments[#paths], [path]);
      expect(write.namedArguments[#versions], {path: 'rev-$path'});
      expect(write.namedArguments[#stageAll], isFalse);
      expect(saved, findsNothing);
    });
  }

  for (final mode in ['denied', 'view', 'chat', 'other session', 'other project']) {
    testWidgets('Git refresh forgets edits on access or target loss ($mode)', (tester) async {
      final client = _GitClient();
      await editCommit(tester, client);
      await accessChanged(tester, client);
      if (mode == 'denied') {
        client.checkedSession.completeError(const SessionAccessDenied());
      } else {
        client.checkedSession.complete(gitSession(
          access: mode == 'view' || mode == 'chat' ? mode : 'control',
          id: mode == 'other session' ? 'other' : 'same',
          dir: mode == 'other project' ? '/other' : '/a',
        ));
      }
      await tester.pumpAndSettle();
      expect(find.textContaining('alpha.txt'), findsNothing);
      expect(commit, findsNothing);
      expect(client.writes, isEmpty);
      client.checkedSession = Completer<AgentSession>()..complete(gitSession());
      await tester.tap(find.text(S.t('重试', 'Retry')));
      await tester.pumpAndSettle();
      expect(saved, findsNothing);
      await tester.tap(commit);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(editor).controller!.text, 'chore: add alpha.txt');
      expect(client.writes, isEmpty);
    });
  }

  for (final mode in ['pairing', 'session', 'project']) {
    testWidgets('open Git sheet and late access cannot follow another $mode', (tester) async {
      final client = _GitClient();
      await editCommit(tester, client);
      if (mode == 'pairing') await accessChanged(tester, client);
      final dir = mode == 'project' ? '/b' : '/a';
      final next = _GitClient(pairing: mode == 'pairing' ? 17 : 1)..status = snapshot(dir: dir);
      await open(tester, next, id: mode == 'session' ? 'other' : 'same', dir: dir);
      if (mode == 'pairing') {
        client.checkedSession.complete(gitSession());
        await tester.pumpAndSettle();
      }
      expect(editor, findsNothing);
      expect(saved, findsNothing);
      await tester.tap(commit);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(editor).controller!.text, isNot(contains(message)));
      expect(client.writes, isEmpty);
      expect(next.writes, isEmpty);
    });
  }

  for (final access in ['view', 'control']) {
    testWidgets('permission refresh invalidates delete confirmation ($access)', (tester) async {
      final client = _GitClient()..status = single('alpha.txt');
      await open(tester, client);
      await tester.tap(undo.first);
      await tester.pumpAndSettle();
      final oldDelete = button(tester, delete).onPressed!;
      await accessChanged(tester, client);
      client.status = single('beta.txt');
      client.checkedSession.complete(gitSession(access: access));
      await tester.pumpAndSettle();
      oldDelete();
      await tester.pumpAndSettle();
      expect(client.writes, isEmpty);
      expect(delete, findsNothing);
      expect(find.text('beta.txt'), access == 'control' ? findsOneWidget : findsNothing);
    });
  }

  testWidgets('permission loss hides full-screen Git details too', (tester) async {
    final client = _GitClient()..status = single('alpha.txt');
    await open(tester, client);
    await tester.tap(find.text('alpha.txt'));
    client.diff.complete((diff: '+old', truncated: false));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip(S.t('全屏/横屏查看 Diff', 'Fullscreen diff')));
    await tester.pumpAndSettle();
    expect(find.text('+old'), findsOneWidget);
    await accessChanged(tester, client);
    client.checkedSession.completeError(const SessionAccessDenied());
    await tester.pumpAndSettle();
    expect(find.byType(GitDiffScreen), findsOneWidget);
    expect(find.text('+old'), findsNothing);
  });

  for (final dir in ['/a', '/b']) {
    testWidgets('only a concurrent writer in the same repo invalidates a covered sheet ($dir)', (tester) async {
      final client = _GitClient();
      await editCommit(tester, client);
      final top = _GitClient()..status = snapshot(dir: dir);
      final navigator = Navigator.of(tester.element(editor));
      unawaited(navigator.push<void>(MaterialPageRoute(
        builder: (_) => GitDiffScreen(client: top, session: gitSession(dir: dir, id: 'other')),
      )));
      await tester.pumpAndSettle();
      await tester.tap(undo.first);
      await tester.pumpAndSettle();
      await tester.tap(delete);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(top.writes.single.memberName, #discardSessionGitFile);
      client.status = single('new.txt');
      top.discard.complete(snapshot(dir: dir));
      await tester.pumpAndSettle();
      expect(find.text('old → draft.txt'), findsOneWidget);
      expect(editor, findsNothing);
      navigator.pop();
      await tester.pumpAndSettle();
      if (dir == '/a') {
        expect(editor, findsNothing);
        expect(saved, findsOneWidget);
        await tester.tap(commit);
        await tester.pumpAndSettle();
        expect(tester.widget<CheckboxListTile>(rows).value, isFalse);
        expect(find.text('new.txt'), findsWidgets);
      } else {
        expect(tester.widget<CheckboxListTile>(rows).value, isTrue);
        expect(find.text('alpha.txt'), findsWidgets);
      }
      expect(tester.widget<TextField>(editor).controller!.text, message);
      expect(client.writes, isEmpty);
      expect(top.writes, hasLength(1));
    });
  }

  final checked = find.text(S.t('已核对 Git 状态，刷新列表', 'Checked Git status. Refresh files'));

  Future<void> startWrite(WidgetTester tester, Finder action) async {
    await tester.tap(action);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pump();
    await tester.pump();
  }

  Future<void> policyEvent(WidgetTester tester, DirectBridgeClient client) async {
    BridgeEventBus.forDevice(client.device.id).emitForTest(
      const BridgeHubEvent(type: 'project_access_changed'),
    );
    await tester.pump();
    await tester.pump();
  }

  Future<void> expectUnselected(WidgetTester tester, String proposal) async {
    await tester.tap(commit);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(editor).controller!.text, proposal);
    expect(tester.widgetList<CheckboxListTile>(rows).map((r) => r.value), everyElement(isFalse));
    expect(button(tester, empty).onPressed, isNull);
  }

  for (final action in ['commit', 'discard']) {
    for (final refresh in [false, true]) {
      testWidgets('rejected $action keeps its original scope and shows the result (refresh $refresh)', (tester) async {
        GitStatusSnapshot files(bool after) => GitStatusSnapshot.fromJson({
          'isGitRepo': true, 'workdir': '/a',
          'files': [
            {'path': 'first.txt', 'version': after ? 'v2' : 'v1', 'status': '?', 'untracked': true},
            {'path': 'exclude.txt', 'version': 'skip', 'status': '?', 'untracked': true},
            if (after) {'path': 'new.txt', 'version': 'new', 'status': '?', 'untracked': true},
          ],
        });
        final client = _GitClient()
          ..status = files(false)
          ..pendingCommit = Completer();
        await open(tester, client);
        await tester.tap(action == 'commit' ? commit : undo.first);
        await tester.pumpAndSettle();
        if (action == 'commit') {
          await tester.tap(rows.last);
          await tester.enterText(editor, message);
          await tester.pumpAndSettle();
        }
        await startWrite(tester, action == 'commit' ? submit : delete);
        final request = client.writes.single;
        if (action == 'commit') {
          expect(request.namedArguments[#message], message);
          expect(request.namedArguments[#paths], ['first.txt']);
          expect(request.namedArguments[#versions], {'first.txt': 'v1'});
          expect(request.namedArguments[#stageAll], isFalse);
        } else {
          expect(request.positionalArguments, ['same', 'first.txt']);
          expect(request.namedArguments[#version], 'v1');
        }
        if (refresh) await policyEvent(tester, client);
        client.status = files(true);
        const changed = 'File selection changed';
        if (action == 'commit') {
          client.pendingCommit!.completeError(Exception(changed));
        } else {
          client.discard.completeError(Exception(changed));
        }
        if (refresh) {
          await tester.pump();
          expect(find.text(changed), findsNothing);
          expect(commit, findsNothing);
          client.checkedSession.complete(gitSession());
        }
        await tester.pumpAndSettle();
        expect(find.text(changed), findsOneWidget);
        expect(find.text('new.txt'), findsOneWidget);
        await tester.pump(const Duration(seconds: 6));
        await tester.pumpAndSettle();
        if (action == 'commit') {
          await expectUnselected(tester, message);
          expect(rows, findsNWidgets(3));
          expect(client.writes, hasLength(1));
          await tester.tap(rows.first);
          await tester.pumpAndSettle();
          client.pendingCommit = null;
          await tester.tap(submit);
          await tester.pumpAndSettle();
          expect(client.writes, hasLength(2));
          expect(client.writes.last.namedArguments[#paths], ['first.txt']);
          expect(client.writes.last.namedArguments[#versions], {'first.txt': 'v2'});
          expect(client.writes.last.namedArguments[#message], message);
          expect(saved, findsNothing);
        } else {
          expect(client.writes, hasLength(1));
        }
      });
    }
  }

  for (final mode in ['ordinary', 'restored', 'edited again']) {
    testWidgets('closing the Git sheet keeps only interrupted edits ($mode)', (tester) async {
      final client = _GitClient();
      await editCommit(tester, client);
      if (mode != 'ordinary') {
        await accessChanged(tester, client);
        client.status = single('beta.txt');
        client.checkedSession.complete(gitSession());
        await tester.pumpAndSettle();
        await expectUnselected(tester, message);
        if (mode == 'edited again') {
          await tester.tap(rows);
          await tester.enterText(editor, 'another message');
          await tester.pumpAndSettle();
        }
      }
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      if (mode == 'ordinary') {
        await tester.tap(commit);
        await tester.pumpAndSettle();
        expect(tester.widget<TextField>(editor).controller!.text, 'chore: add alpha.txt');
      } else {
        await expectUnselected(tester, mode == 'restored' ? message : 'another message');
      }
      expect(client.writes, isEmpty);
    });
  }

  for (final mode in ['pairing', 'session', 'project', 'return to same']) {
    testWidgets('in-flight Git rejection never follows another $mode', (tester) async {
      final client = _GitClient()..pendingCommit = Completer();
      await editCommit(tester, client);
      await startWrite(tester, submit);
      expect(client.writes, hasLength(1));
      final dir = mode == 'project' ? '/b' : '/a';
      final next = _GitClient(pairing: mode == 'pairing' ? 2 : 1)..status = snapshot(dir: dir);
      final id = mode == 'session' || mode == 'return to same' ? 'other' : 'same';
      await open(tester, next, dir: dir, id: id, settle: false);
      if (mode == 'return to same') await open(tester, client, settle: false);
      client.pendingCommit!.completeError(Exception('Private failure'));
      await tester.pumpAndSettle();
      expect(find.text('Private failure'), findsNothing);
      expect(saved, findsNothing);
      await tester.tap(commit);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(editor).controller!.text, isNot(contains(message)));
      expect(client.writes, hasLength(1));
      expect(next.writes, isEmpty);
    });
  }

  testWidgets('only the latest Git permission check can expose a rejected draft', (tester) async {
    final client = _GitClient()..pendingCommit = Completer();
    await editCommit(tester, client);
    await startWrite(tester, submit);
    final first = client.checkedSession;
    client.pendingCommit!.completeError(const GitWriteRejected('Private failure'));
    await tester.pump();
    expect(client.requests.last.memberName, #getSession);
    client.checkedSession = Completer();
    await policyEvent(tester, client);
    first.complete(gitSession());
    await tester.pump();
    expect(find.text('Private failure'), findsNothing);
    expect(commit, findsNothing);
    client.checkedSession.complete(gitSession(access: 'chat'));
    await tester.pumpAndSettle();
    expect(find.text('Private failure'), findsNothing);
    expect(saved, findsNothing);
    expect(commit, findsNothing);
    client.checkedSession = Completer<AgentSession>()..complete(gitSession());
    await tester.tap(find.text(S.t('重试', 'Retry')));
    await tester.pumpAndSettle();
    expect(find.text('Private failure'), findsNothing);
    expect(saved, findsNothing);
    expect(commit, findsOneWidget);
    expect(client.writes, hasLength(1));
  });

  for (final mode in [
    'reject', 'refresh reject', 'refresh success', 'refresh partial', 'revoked', 'moved',
    'closed', 'forbidden', 'lost reply', 'gateway error', 'empty success', 'malformed success',
  ]) {
    testWidgets('Git commit response after confirmation ($mode)', (tester) async {
      final device = RemoteDevice(
        id: 'git-$mode', name: 'test', mode: ConnectionMode.directBridge,
        endpoint: 'https://git.example.invalid', createdAt: DateTime.utc(2026),
        clientDeviceId: 'fixture', sharedKey: base64.encode(List.filled(32, 1)),
      );
      final client = DirectBridgeClient(device);
      final calls = <String>[];
      final reply = Completer<http.Response>();
      const failure = 'file changed';
      const partial = 'partial result';
      Map<String, dynamic> status(bool before) => {
        'isGitRepo': true, 'workdir': '/a',
        'files': [
          if (before || mode != 'refresh success')
            {'path': 'first.txt', 'status': '?', 'untracked': true, 'version': 'v1'},
          if (!before) {'path': 'new.txt', 'status': '?', 'untracked': true, 'version': 'v2'},
        ],
      };
      addTearDown(() => DirectBridgeClient.resetConnectionPool(device.id));
      await http.runWithClient(() async {
        await open(tester, client);
        await tester.tap(commit);
        await tester.pumpAndSettle();
        await tester.enterText(editor, message);
        await tester.pumpAndSettle();
        await startWrite(tester, submit);
        expect(calls, ['GET status', 'POST commit']);
        if (mode.startsWith('refresh') || mode == 'revoked' || mode == 'moved') {
          await policyEvent(tester, client);
        }
        if (mode == 'closed') await tester.pumpWidget(const SizedBox.shrink());
        if (mode == 'lost reply') {
          reply.completeError(http.ClientException('reset'));
        } else {
          reply.complete(switch (mode) {
            'refresh success' => http.Response(jsonEncode({
              'ok': true, 'commitHash': 'abc', 'status': status(false),
            }), 200),
            'refresh partial' => http.Response(jsonEncode({'status': 'partial', 'error': partial}), 409),
            'forbidden' => http.Response('{}', 403),
            'gateway error' => http.Response('{}', 502),
            'empty success' => http.Response('{}', 200),
            'malformed success' => http.Response('{"status":"invalid"}', 200),
            _ => http.Response(jsonEncode({'error': failure}), 409),
          });
        }
        await tester.pumpAndSettle();
        if (mode == 'reject' || mode == 'refresh reject') {
          expect(find.text(failure), findsOneWidget);
          expect(saved, findsOneWidget);
          await tester.pump(const Duration(seconds: 6));
          await tester.pumpAndSettle();
          await expectUnselected(tester, message);
          expect(rows, findsNWidgets(2));
        } else if (mode == 'refresh success') {
          expect(find.textContaining('(abc)'), findsOneWidget);
          expect(saved, findsNothing);
          expect(find.text('new.txt'), findsOneWidget);
        } else {
          expect(find.text(failure), findsNothing);
          expect(saved, findsNothing);
          expect(commit, findsNothing);
          final review = ['refresh partial', 'lost reply', 'gateway error',
            'empty success', 'malformed success'].contains(mode);
          expect(checked, review ? findsOneWidget : findsNothing);
          if (mode == 'refresh partial') expect(find.text(partial), findsOneWidget);
        }
        if (mode.startsWith('refresh')) expect(calls[2], 'GET same');
        expect(calls.where((call) => call.startsWith('POST')), ['POST commit']);
      }, () => MockClient((request) async {
        final path = request.url.pathSegments.last;
        calls.add('${request.method} $path');
        return switch (path) {
          'status' => http.Response(jsonEncode(status(calls.length == 1)), 200),
          'commit' => reply.future,
          'same' => http.Response(jsonEncode({'session': {
            'id': 'same', 'workdir': mode == 'moved' ? '/b' : '/a', 'providerId': 'codex',
            'projectAccess': mode == 'revoked' || mode == 'forbidden' ? 'view' : 'control',
          }}), 200),
          _ => throw StateError('Unexpected request'),
        };
      }));
    });
  }

  for (final action in ['commit', 'discard']) {
    testWidgets('partial Git $action blocks writes until acknowledgement and a fresh list', (tester) async {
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
      final reload = Completer<http.Response>();
      http.Response status(String name) => http.Response(jsonEncode({
        'isGitRepo': true, 'workdir': '/a',
        'files': [
          {'path': '$name.txt', 'status': '?', 'untracked': true, 'version': name},
        ],
      }), 200);
      const message = 'Git operation applied. Check the index.';
      addTearDown(() => DirectBridgeClient.resetConnectionPool(device.id));
      await http.runWithClient(() async {
        await open(tester, DirectBridgeClient(device));
        await tester.tap(action == 'commit' ? commit : undo.first);
        await tester.pumpAndSettle();
        await tester.tap(find.text(action == 'commit'
            ? S.t('提交 (1 文件)', 'Commit (1)')
            : S.t('删除', 'Delete')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 800));
        await tester.pump();
        expect(commit, findsNothing);
        expect(undo, findsNothing);
        reload.complete(status('after'));
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 6));
        await tester.pumpAndSettle();
        expect(calls, ['GET status', 'POST $action', 'GET status']);
        expect(find.text(message), findsOneWidget);
        expect(find.text('before.txt'), findsNothing);
        expect(find.text('after.txt'), findsOneWidget);
        expect(commit, findsNothing);
        expect(tester.widget<IconButton>(undo.first).onPressed, isNull);
        await tester.tap(checked);
        await tester.pumpAndSettle();
        expect(commit, findsNothing);
        await tester.tap(find.text(S.t('重试', 'Retry')));
        await tester.pumpAndSettle();
        expect(find.text(message), findsOneWidget);
        expect(commit, findsNothing);
        await tester.tap(checked);
        await tester.pumpAndSettle();
        expect(find.text(message), findsNothing);
        expect(find.text('confirmed.txt'), findsOneWidget);
        await tester.tap(commit);
        await tester.pumpAndSettle();
        final row = tester.widget<CheckboxListTile>(find.byType(CheckboxListTile));
        expect((row.title as Text).data, 'confirmed.txt');
        expect(calls.where((s) => s.startsWith('POST')), ['POST $action']);
        await tester.tap(find.text(S.t('提交 (1 文件)', 'Commit (1)')));
        await tester.pumpAndSettle();
        expect(calls, ['GET status', 'POST $action', 'GET status',
          'GET status', 'GET status', 'GET status', 'POST commit']);
      }, () => MockClient((request) async {
        calls.add('${request.method} ${request.url.pathSegments.last}');
        if (calls.length == 1) return status('before');
        if (calls.length == 2) return http.Response(jsonEncode({'status': 'partial', 'error': message}), 409);
        if (calls.length == 3) return reload.future;
        if (calls.length == 4) return http.Response('{"error":"offline"}', 503);
        if (calls.length == 5) return status('retry');
        if (calls.length == 6) return status('confirmed');
        return http.Response(jsonEncode({
          'status': {'isGitRepo': true, 'workdir': '/a', 'files': []},
        }), 200);
      }));
    });
  }

  for (final timing in ['before leaving', 'while away', 'after return']) {
    testWidgets('partial discard stays with pairing and workdir ($timing)', (tester) async {
      final pairing = timing == 'before leaving' ? 3 : timing == 'while away' ? 4 : 5;
      final client = _GitClient(pairing: pairing);
      const message = 'Check index in A';
      Future<void> partial() async {
        client.discard.completeError(const GitPartialWrite(message));
        await tester.pumpAndSettle();
      }
      await open(tester, client);
      await tester.tap(undo.first);
      await tester.pumpAndSettle();
      await tester.tap(find.text(S.t('删除', 'Delete')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(client.requests.last.memberName, #discardSessionGitFile);
      if (timing == 'before leaving') {
        await partial();
        expect(find.text(message), findsOneWidget);
      }
      client.status = snapshot(dir: '/b');
      await open(tester, client, dir: '/b');
      if (timing == 'while away') await partial();
      expect(find.text(message), findsNothing);
      expect(commit, findsOneWidget);
      await open(tester, _GitClient(pairing: 2));
      expect(find.text(message), findsNothing);
      expect(commit, findsOneWidget);
      // A new route and client instance with the same pairing must also wait.
      await tester.pumpWidget(const SizedBox());
      final next = _GitClient(pairing: pairing);
      await open(tester, next, settle: timing != 'after return');
      if (timing == 'after return') {
        expect(commit, findsNothing);
        await partial();
      }
      expect(find.text(message), findsOneWidget);
      expect(commit, findsNothing);
      await open(tester, next, access: 'chat');
      expect(find.text(message), findsNothing);
      expect(checked, findsNothing);
      expect(commit, findsNothing);
      await open(tester, next);
      expect(find.text(message), findsOneWidget);
      BridgeEventBus.forDevice(next.device.id).emitForTest(
        const BridgeHubEvent(type: 'project_access_changed'),
      );
      await tester.pump(); // Deliver the asynchronous permission broadcast.
      expect(next.requests.last.memberName, #getSession);
      await tester.pump(); // Rebuild before the access check can complete.
      expect(find.text(message), findsNothing);
      expect(checked, findsNothing);
      next.checkedSession.complete(AgentSession.fromJson({
        'id': 'same', 'workdir': '/a', 'providerId': 'codex', 'projectAccess': 'view',
      }));
      await tester.pumpAndSettle();
      expect(find.text(message), findsNothing);
      expect(commit, findsNothing);
      await open(tester, next, access: 'view');
      await open(tester, next);
      expect(find.text(message), findsOneWidget);
      await tester.tap(checked);
      await tester.pumpAndSettle();
      expect(commit, findsOneWidget);
      expect(client.requests.where((r) => r.memberName == #discardSessionGitFile), hasLength(1));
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
