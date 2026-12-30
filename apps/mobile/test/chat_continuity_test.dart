import 'dart:async';
import 'dart:convert';
import 'dart:io' show HandshakeException;
import 'dart:typed_data';

import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshdesk_mobile/app_theme.dart';
import 'package:meshdesk_mobile/l10n/app_strings.dart';
import 'package:meshdesk_mobile/models/bridge_models.dart';
import 'package:meshdesk_mobile/models/remote_device.dart';
import 'package:meshdesk_mobile/screens/chat_screen.dart';
import 'package:meshdesk_mobile/screens/artifact_viewer_screen.dart';
import 'package:meshdesk_mobile/services/bridge_event_bus.dart';
import 'package:meshdesk_mobile/services/chat_draft.dart';
import 'package:meshdesk_mobile/services/device_repository.dart';
import 'package:meshdesk_mobile/services/direct_bridge_client.dart';
import 'package:meshdesk_mobile/services/link_parser.dart';
import 'package:meshdesk_mobile/services/native_bridge.dart';
import 'package:meshdesk_mobile/services/prompt_template_store.dart';
import 'package:meshdesk_mobile/services/session_stream_manager.dart';
import 'package:meshdesk_mobile/services/voice_service.dart';
import 'package:meshdesk_mobile/widgets/chat_bubble.dart';
import 'package:meshdesk_mobile/widgets/create_session_sheet.dart';
import 'package:meshdesk_mobile/widgets/session_switcher_drawer.dart';
import 'package:meshdesk_mobile/widgets/turn_result_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shadcn_ui/shadcn_ui.dart' show LucideIcons;

AgentSession row(
  String id, {
  String provider = 'antigravity',
  String origin = 'desktop',
  String dir = '/work/app',
  String level = 'chat',
  String run = '',
  String? body,
  bool mine = false,
}) => AgentSession.fromJson({
  'id': id,
  'providerId': provider,
  'workdir': dir,
  'projectName': 'app',
  'originForm': origin,
  'projectAccess': level,
  'title': 'thread-$id',
  'hasLiveRun': run.isNotEmpty,
  'runId': run,
  'canCancel': mine,
  if (body != null)
    'messages': [
      {'role': 'assistant', 'id': 'item-$id', 'content': body},
    ],
});

class _Fixture extends DirectBridgeClient {
  _Fixture([String identity = 'device-A', RemoteDevice? restored])
    : super(
        restored ?? RemoteDevice(
          id: 'fixture-chat',
          name: 'Studio',
          mode: ConnectionMode.directBridge,
          endpoint: 'https://example.invalid',
          clientDeviceId: identity,
          createdAt: DateTime.utc(2026),
        ),
      );

  final calls = <String>[];
  final files = <(String, String)>[];
  late Completer<List<int>> fileBody = Completer<List<int>>();

  @override
  Future<List<int>> downloadArtifactBytes(
    String sessionId,
    String relPath, {
    void Function(int received, int total)? onProgress,
  }) async {
    files.add((sessionId, relPath));
    final data = await fileBody.future;
    onProgress?.call(data.length, data.length);
    return data;
  }
  final aliasCalls = <String>[];
  Future<AgentSession> Function(String)? aliasReply;

  @override
  Future<AgentSession> resolveSessionAlias(String id) {
    aliasCalls.add(id);
    return aliasReply!(id);
  }

  final checks = <Completer<AgentSession>>[];
  final streams = <StreamController<BridgeStreamEvent>>[];
  final cancelled = <String>[];
  Completer<bool>? stopReply;
  final targets = <SessionTarget?>[];
  final sent = <String>[];
  bool forwardPrompt = false;
  BridgeStreamEvent? httpReply;

  final created = <(String, String?, String)>[];

  @override
  Future<AgentSession> createSession({
    required String providerId,
    required String title,
    String? originForm,
    String workdir = '',
    String model = '',
  }) async {
    created.add((providerId, originForm, workdir));
    return row('B', provider: providerId, origin: originForm ?? '', dir: workdir);
  }

  final removed = <String>[];
  final flushed = <String>[];
  List<ServerQueuedTurn> pending = [];

  @override
  Future<bool> flushServerQueue(String sessionId, {String? qid}) async {
    flushed.add(qid!);
    return true;
  }

  @override
  Future<List<ServerQueuedTurn>> deleteServerQueue(String sessionId, {String? qid}) async {
    removed.add(qid!);
    return pending.where((q) => q.id != qid).toList();
  }

  @override
  Future<AgentSession> getSession(String id, {int? limit, int? before}) {
    calls.add(id);
    final c = Completer<AgentSession>();
    checks.add(c);
    return c.future;
  }

  @override
  Stream<BridgeStreamEvent> attachSessionStream(String sessionId) {
    final c = StreamController<BridgeStreamEvent>();
    streams.add(c);
    return c.stream;
  }

  @override
  Stream<BridgeStreamEvent> streamPrompt(
    String sessionId,
    String prompt, {
    SessionTarget? expectedTarget,
    String? model,
    String? reasoningEffort,
  }) {
    sent.add(prompt);
    targets.add(expectedTarget);
    if (forwardPrompt) {
      return super
          .streamPrompt(sessionId, prompt, expectedTarget: expectedTarget)
          .map((event) => httpReply = event);
    }
    return attachSessionStream(sessionId);
  }

  Completer<String>? uploading;
  final uploads = <SessionTarget?>[];
  @override
  Future<String> uploadImage({
    required String sessionId,
    required String fileName,
    required List<int> bytes,
    required String workdir,
    SessionTarget? expectedTarget,
  }) async {
    uploads.add(expectedTarget);
    return uploading?.future ?? (throw TimeoutException('upload'));
  }

  @override
  Future<bool> cancelSession(String id, {String runId = ''}) async {
    cancelled.add(runId);
    if (stopReply != null) return stopReply!.future;
    return true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Fixture client;
  late SessionStreamManager mgr;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    client = _Fixture();
    mgr = SessionStreamManager.forDevice(client.device.id);
  });
  tearDown(() {
    SessionStreamManager.release(client.device.id);
    BridgeEventBus.release(client.device.id);
  });

  Widget chat({AgentSession? initial, List<AgentSession> sessions = const []}) => MaterialApp(
    theme: AppTheme.light(),
    home: ChatScreen(client: client, session: initial ?? row('A'), allSessions: sessions),
  );

  Future<void> openComposer(WidgetTester tester, AgentSession session) async {
    await tester.pumpWidget(chat(initial: session, sessions: [session]));
    BridgeEventBus.forDevice(client.device.id).disconnect();
    await tester.pump();
    expect(find.byType(TextField), findsNothing);
    client.checks.last.complete(session);
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
  }

  test('turn review refreshes a receipt even when the reply text and step count are unchanged', () {
    ChatMessage message(String run, String step) => ChatMessage.fromJson({
      'id': 'a',
      'role': 'assistant',
      'content': 'tests passed',
      if (run.isNotEmpty) 'runId': run,
      if (run.isNotEmpty) 'outcome': 'succeeded',
      'toolSteps': [{'toolName': 'command', 'summary': step}],
    });
    mgr.seedHistory('A', [message('', 'old')], const []);
    expect(mgr.mergeTailHistory('A', [message('r1', 'old')], const [], totalMessages: 1), isTrue);
    expect(mgr.mergeTailHistory('A', [message('r1', 'new')], const [], totalMessages: 1), isTrue);
    expect(mgr.stateOf('A').messages.single.toolSteps.single.summary, 'new');
    expect(mgr.mergeTailHistory('A', [message('r1', 'new')], const [], totalMessages: 1), isFalse);
    expect(mgr.mergeTailHistory('A', [message('', 'new')], const [], totalMessages: 1), isTrue);
  });

  for (final result in ['succeeded', 'cancelled', '', 'published']) {
    testWidgets('turn review only records a verified terminal result "$result"', (tester) async {
      await mgr.sendPrompt(client: client, session: row('A'), rawText: 'run once');
      final sub = client.streams.single;
      sub.add(const BridgeStreamEvent(type: 'delta', text: 'CI passed', runId: 'first'));
      await tester.pump();
      final messages = mgr.stateOf('A').messages;
      expect(messages.first.runId, 'first');
      expect(messages.last.outcome, isEmpty);
      sub.add(BridgeStreamEvent(
        type: result == 'cancelled' ? 'error' : 'done',
        outcome: result,
        runId: 'first',
      ));
      await sub.close();
      await tester.pump();
      expect(messages.last.role, 'assistant');
      expect(messages.last.runId, 'first');
      expect(messages.last.outcome, result == 'published' ? '' : result);
      expect(client.sent, ['run once']);
    });
  }

  testWidgets('turn review does not reuse repeated text to join different stream turns', (tester) async {
    final previous = [
      for (final role in ['user', 'assistant'])
        ChatMessage.fromJson({'id': role, 'role': role, 'runId': 'old', 'content': 'hello'}),
    ];
    mgr.seedHistory('A', previous, const []);
    mgr.attachLiveStream(client: client, session: row('A', run: 'current'));
    final sub = client.streams.single;
    sub.add(const BridgeStreamEvent(type: 'user_prompt', text: 'hello', runId: 'current'));
    sub.add(const BridgeStreamEvent(type: 'delta', text: 'hello', runId: 'current'));
    sub.add(const BridgeStreamEvent(type: 'done', outcome: 'succeeded', runId: 'current'));
    await sub.close();
    await tester.pump();
    final messages = mgr.stateOf('A').messages;
    expect(messages.map((m) => m.runId), ['old', 'old', 'current', 'current']);
    expect(messages.map((m) => m.outcome), ['', '', '', 'succeeded']);
    expect(client.sent, isEmpty);
  });

  testWidgets('turn review ignores a different POST receipt and rechecks by GET', (tester) async {
    await mgr.sendPrompt(client: client, session: row('A'), rawText: 'once');
    final sub = client.streams.single;
    sub.add(const BridgeStreamEvent(type: 'delta', text: 'answer', runId: 'good'));
    sub.add(const BridgeStreamEvent(type: 'done', outcome: 'succeeded', runId: 'wrong'));
    await sub.close();
    await tester.pump();
    final state = mgr.stateOf('A');
    expect(state.messages.last.outcome, isEmpty);
    expect(state.liveRunId, 'good');
    expect(state.recovering, isTrue);
    await tester.pump(const Duration(seconds: 1));
    final replay = client.streams.last;
    replay.add(const BridgeStreamEvent(type: 'delta', text: 'answer', runId: 'good'));
    replay.add(const BridgeStreamEvent(type: 'done', outcome: 'succeeded', runId: 'good'));
    await replay.close();
    await tester.pump();
    expect(state.messages.last.runId, 'good');
    expect(state.messages.last.outcome, 'succeeded');
    expect(client.sent, ['once']);
  });

  testWidgets('turn review stays on an older reply, keeps the draft and hides revoked content', (tester) async {
    final session = AgentSession.fromJson({
      ...row('A').toSummaryJson(),
      'messages': [
        for (final turn in ['older', 'latest']) ...[
          {'id': 'q-$turn', 'role': 'user', 'content': 'question-$turn', 'runId': turn},
          {'id': 'a-$turn', 'role': 'assistant', 'content': 'answer-$turn', 'runId': turn,
           'outcome': turn == 'older' ? 'cancelled' : 'succeeded'},
        ],
      ],
    });
    await openComposer(tester, session);
    await tester.enterText(find.byType(TextField), 'unsent local draft');
    final first = find.byIcon(Icons.fact_check_outlined).first;
    await tester.ensureVisible(first);
    await tester.pumpAndSettle();
    await tester.tap(first);
    await tester.pumpAndSettle();
    final sheet = find.byType(TurnResultSheet);
    expect(sheet, findsOneWidget);
    expect(find.text(S.t('已中断', 'Interrupted')), findsOneWidget);
    expect(find.text(S.t('执行成功', 'Execution succeeded')), findsNothing);
    await tester.tap(find.text(S.t('查看本轮原文', 'View original turn')));
    await tester.pumpAndSettle();
    expect(find.descendant(of: sheet, matching: find.text('question-older')), findsOneWidget);
    expect(find.descendant(of: sheet, matching: find.text('question-latest')), findsNothing);
    await tester.tap(find.byType(CloseButton));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'unsent local draft');
    await tester.ensureVisible(first);
    await tester.pumpAndSettle();
    await tester.tap(first);
    await tester.pumpAndSettle();
    mgr.revokeSession('A', error: const SessionAccessDenied());
    await tester.pumpAndSettle();
    expect(tester.widget<TurnResultSheet>(sheet).review, isNull);
    expect(find.textContaining('answer-older'), findsNothing);
    expect(client.sent, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('turn review never assigns a session outcome to an old unnumbered message', (tester) async {
    final session = AgentSession.fromJson({
      ...row('A', level: 'chat').toSummaryJson(),
      'runId': 'latest',
      'outcome': 'succeeded',
      'messages': [
        {'id': 'a', 'role': 'assistant', 'content': 'CI passed. Published. http://localhost:8081'},
      ],
    });
    await openComposer(tester, session);
    await tester.tap(find.byIcon(Icons.fact_check_outlined));
    await tester.pumpAndSettle();
    expect(find.text(S.t('缺少本轮执行回执', 'No verified result for this turn')), findsOneWidget);
    expect(find.text(S.t('标为已验收', 'Mark accepted')), findsNothing);
    expect(find.byIcon(Icons.difference_outlined), findsNothing);
    expect(find.byIcon(Icons.language_rounded), findsNothing);
    expect(client.sent, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('review reconnect retries a file read once and rechecks access', (tester) async {
    var allowed = true;
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: ArtifactViewerScreen(
        client: client,
        sessionId: 'A',
        item: ArtifactItem.fromJson({'name': 'note.txt', 'path': 'note.txt', 'kind': 'doc', 'size': 4}),
        canRead: () => allowed,
      ),
    ));
    client.fileBody.completeError(const HandshakeException('private.example.invalid'));
    await tester.pumpAndSettle();
    expect(find.textContaining('private.example.invalid'), findsNothing);
    final retry = find.text(S.t('重试', 'Retry'));
    expect(retry, findsOneWidget);
    allowed = false;
    await tester.tap(retry);
    await tester.pump();
    expect(client.files, hasLength(1));
    allowed = true;
    client.fileBody = Completer<List<int>>();
    await tester.tap(retry);
    await tester.tap(retry);
    await tester.pump();
    expect(client.files, [('A', 'note.txt'), ('A', 'note.txt')]);
    client.fileBody.complete(utf8.encode('done'));
    await tester.pumpAndSettle();
    expect(retry, findsNothing);
    expect(find.byTooltip(S.t('复制全文', 'Copy All')), findsOneWidget);
  });

  for (final when in ['open', 'downloading', 'changed']) {
    testWidgets('turn review rechecks selected session file while $when', (tester) async {
      final session = AgentSession.fromJson({
        ...row('A', body: 'answer').toSummaryJson(),
        'messages': [
          {'id': 'a', 'role': 'assistant', 'content': 'report'},
        ],
        'artifacts': [
          {'name': 'report.txt', 'path': 'data/report.txt', 'kind': 'doc', 'size': 8},
        ],
      });
      await openComposer(tester, session);
      await tester.tap(find.byIcon(Icons.fact_check_outlined));
      await tester.pumpAndSettle();
      expect(client.files, isEmpty);
      final link = find.byIcon(Icons.insert_drive_file_outlined);
      await tester.ensureVisible(link);
      await tester.pumpAndSettle();
      await tester.tap(link);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(client.files, [('A', 'data/report.txt')]);
      if (when != 'downloading') {
        client.fileBody.complete(utf8.encode('verified'));
        await tester.pumpAndSettle();
        expect(find.text('verified'), findsOneWidget);
      }
      if (when == 'changed') {
        final other = ArtifactItem.fromJson({
          'name': 'report.txt', 'path': 'data/report.txt', 'kind': 'doc', 'size': 19,
        });
        expect(mgr.mergeTailHistory('A', session.messages, [other], totalMessages: 1), isTrue);
      } else {
        mgr.revokeSession('A', error: const SessionAccessDenied());
      }
      if (when == 'downloading') client.fileBody.complete(utf8.encode('verified'));
      await tester.pumpAndSettle();
      expect(find.byType(ArtifactViewerScreen), findsNothing);
      expect(find.text('verified'), findsNothing);
      expect(find.byIcon(Icons.download_rounded), findsNothing);
      expect(client.sent, isEmpty);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('shortcut appends to the editable draft without auto-sending, even with a quote', (
    tester,
  ) async {
    final session = row('A', body: 'previous response');
    await openComposer(tester, session);
    final text = find.byType(TextField);
    await tester.enterText(text, 'follow up');
    await tester.tap(find.byIcon(LucideIcons.quote));
    await tester.pump();
    expect(find.byKey(const ValueKey('remove_quote')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey(('insert_prompt', 'tpl_summary'))));
    await tester.pumpAndSettle();
    final summary = defaultPromptTemplates().firstWhere((t) => t.id == 'tpl_summary').prompt;
    expect(tester.widget<TextField>(text).controller!.text, 'follow up\n$summary');
    expect(client.sent, isEmpty);
    await tester.tap(find.byKey(const Key('chat-send')));
    await tester.pump();
    expect(client.sent, ['> previous response\n\nfollow up\n$summary']);
    expect(client.targets.single, session.sendTarget);
    expect(find.byKey(const ValueKey('remove_quote')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('removing a quote keeps the body and restoring the draft retains quoted text', (
    tester,
  ) async {
    final session = row('A', body: 'answer');
    await openComposer(tester, session);
    await tester.enterText(find.byType(TextField), 'question');
    final quote = find.byIcon(LucideIcons.quote);
    await tester.tap(quote);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('remove_quote')));
    await tester.pump();
    expect(find.text('question'), findsOneWidget);
    await tester.tap(quote);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    await openComposer(tester, session);
    expect(find.text('> answer\n\nquestion'), findsOneWidget);
    expect(client.sent, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  for (final change in ['same', 'project', 'access', 'projectAccess', 'otherId']) {
    for (final delay in [0, 399, 600]) {
      testWidgets('paired composer $change, close after ${delay}ms', (tester) async {
        AgentSession make(String dir, String level, String remote) {
          final id = 'agy_~desktop~$remote';
          return AgentSession.fromJson({
            ...row(id, dir: dir, level: level).toSummaryJson(),
            'remoteSessionId': remote,
            'canonicalSessionId': id,
          });
        }

        final first = make('/work/A', 'chat', 'demo');
        await openComposer(tester, first);
        await tester.enterText(find.byType(TextField), 'draft from A');
        await tester.pump(Duration(milliseconds: delay));
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
        final moved = change.startsWith('project');
        final upgraded = change.toLowerCase().contains('access');
        final next = make(
          moved ? '/work/B' : '/work/A',
          upgraded ? 'control' : 'chat',
          change == 'otherId' ? 'different' : 'demo',
        );
        await openComposer(tester, next);
        expect(client.sent, isEmpty);
        if (moved || change == 'otherId') {
          expect(find.text('draft from A'), findsNothing);
          await tester.pumpWidget(const SizedBox());
          await openComposer(tester, first);
        }
        expect(find.text('draft from A'), findsOneWidget);
        await tester.tap(find.byKey(const Key('chat-send')));
        await tester.pump();
        expect(client.sent, ['draft from A']);
        expect(client.targets.single, first.sendTarget);
        await tester.pumpWidget(const SizedBox());
      });
    }
  }

  for (final outcome in ['rejected', 'timeout']) {
    for (final kind in ['same', 'next', 'revoked', 'owner-change']) {
      testWidgets('late stop $outcome after reconnect to $kind', (tester) async {
        final live = row('A', provider: 'codex', mine: true, run: 'r1');
        mgr.syncDetails(live);
        mgr.attachLiveStream(client: client, session: live);
        final stream = client.streams.single;
        stream.add(const BridgeStreamEvent(type: 'status', runId: 'r1'));
        await tester.pump();
        final ack = client.stopReply = Completer<bool>();
        final pending = mgr.stop('A', client: client, expectedRunId: 'r1');
        await tester.pump();
        stream.add(const BridgeStreamEvent(type: 'transport_lost'));
        await stream.close();
        await tester.pump();
        await tester.pump(const Duration(seconds: 2));
        expect(client.streams, hasLength(2));
        if (kind == 'next') {
          client.streams.last.add(const BridgeStreamEvent(type: 'status', runId: 'r2'));
          await tester.pump();
          client.checks.single.complete(row('A', provider: 'codex', run: 'r2', mine: true));
        } else {
          client.streams.last.add(const BridgeStreamEvent(type: 'status', runId: 'r1'));
          await tester.pump();
          if (kind == 'revoked') mgr.revokeSession('A');
          if (kind == 'owner-change') {
            mgr.syncDetails(row('A', provider: 'codex', run: 'r1'));
          }
        }
        await tester.pump();
        if (outcome == 'rejected') {
          ack.complete(false);
        } else {
          ack.completeError(TimeoutException('lost'));
        }
        await tester.pump();
        expect(await pending, isFalse);
        final st = mgr.stateOf('A');
        expect(client.cancelled, ['r1']);
        expect(client.sent, isEmpty);
        expect(st.canCancel, kind == 'same' || kind == 'next');
        expect(st.cancelling, isFalse);
        if (kind == 'next') expect(st.liveRunId, 'r2');
      });
    }
  }

  test('concurrent alias edits and stale clears cannot overwrite newer scoped text', () async {
    final prefs = await SharedPreferences.getInstance();
    final device = client.device.copyWith(sharedKey: 'fake-secret-1');
    final target = row('A').sendTarget;
    ChatDraft read() => ChatDraft(prefs, device, target);
    final first = read()..edit('before', restrictToChat: true);
    expect(await first.save(), isTrue);
    final stale = read()..edit('', restrictToChat: false);
    final next = read()..edit('after', restrictToChat: false);
    final writing = next.save();
    expect(await stale.save(), isFalse);
    expect(await writing, isTrue);
    expect(read().text, 'after');
    expect(read().chatOnly, isTrue);
    final rotated = ChatDraft(prefs, device.copyWith(sharedKey: 'fake-secret-2'), target);
    expect(rotated.text, isEmpty);
    expect(prefs.getKeys().single, isNot(contains('fake-secret-1')));
    final fresh = read()
      ..edit('', restrictToChat: false)
      ..edit('fresh', restrictToChat: false);
    expect(await fresh.save(), isTrue);
    expect(read().chatOnly, isFalse);
  });

  for (final change in ['alias', 'provider', 'origin', 'canonical']) {
    testWidgets('verified $change sets the composer scope even when public IDs collide', (
      tester,
    ) async {
      AgentSession detail(bool original) => AgentSession.fromJson({
        ...row(
          !original && change == 'alias' ? 'alias' : 'public',
          provider: !original && change == 'provider' ? 'codex' : 'antigravity',
          origin: !original && change == 'origin' ? 'cli' : 'desktop',
          level: original ? 'chat' : 'control',
        ).toSummaryJson(),
        'canonicalSessionId': !original && change == 'canonical' ? 'other' : 'canonical',
      });
      await openComposer(tester, detail(true));
      await tester.enterText(find.byType(TextField), 'private draft');
      await tester.pumpWidget(const SizedBox());
      await openComposer(tester, detail(false));
      if (change == 'alias') {
        expect(find.text('private draft'), findsOneWidget);
        await tester.enterText(find.byType(TextField), 'private draft with edits');
        await tester.tap(find.byKey(const Key('chat-send')));
        await tester.pump();
        expect(client.targets.single, detail(true).sendTarget);
      } else {
        expect(find.text('private draft'), findsNothing);
        expect(client.sent, isEmpty);
      }
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('chat draft ceiling covers image upload, local queue and retry', (tester) async {
    final session = row('A', level: 'control');
    final live = row('A', level: 'control', mine: true, run: 'r1');
    final image = PickedImage(name: 'photo.png', bytes: Uint8List(4));
    mgr.syncDetails(live);
    mgr.attachLiveStream(client: client, session: live);
    client.streams.single.add(const BridgeStreamEvent(type: 'status', runId: 'r1'));
    await tester.pump();
    expect(await mgr.enqueueOrSend(
      client: client,
      session: live,
      rawText: 'chat draft',
      image: image,
      chatOnly: true,
    ), isTrue);
    final expected = row('A').sendTarget;
    expect(mgr.stateOf('A').queue.single.target, expected);
    mgr.pauseSession('A');
    mgr.syncDetails(session);
    await mgr.flushNextQueued('A', client: client);
    expect(client.uploads.single, expected);
    expect(client.sent, isEmpty);
    expect(mgr.stateOf('A').queue.single.target, expected);
    client.uploading = Completer<String>()..complete('/work/app/photo.png');
    await mgr.flushNextQueued('A', client: client);
    expect(client.uploads, [expected, expected]);
    expect(client.targets.single, expected);
  });

  Future<void> attachImage(WidgetTester tester, {
    String name = 'fixture.png',
    Completer<bool>? picker,
  }) async {
    const channel = MethodChannel('com.meshdesk.app/device_info');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => call.method == 'pickImage' && (picker == null || await picker.future)
          ? {
              'name': name,
              'bytes': base64Decode(
                'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
              ),
            }
          : null,
    );
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.tap(find.byIcon(LucideIcons.plus));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(LucideIcons.image));
    await tester.pumpAndSettle();
    expect(find.text(name), picker == null ? findsOneWidget : findsNothing);
  }

  Future<void> switchTo(WidgetTester tester, String from, AgentSession target) async {
    await tester.tap(find.text('thread-$from'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(target.title));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(client.calls.last, target.id);
    expect(find.text('fixture.png'), findsNothing);
    client.checks.last.complete(target);
    await tester.pumpAndSettle();
  }

  for (final moved in [true, false]) {
    testWidgets('cached image requires verified canonical chat, moved=$moved', (tester) async {
      AgentSession detail(String canonical, String access) => AgentSession.fromJson({
        ...row('A', level: access).toSummaryJson(),
        'canonicalSessionId': canonical,
      });
      final first = detail('original', 'chat');
      await tester.pumpWidget(chat(sessions: [row('A'), row('B')]));
      BridgeEventBus.forDevice(client.device.id).disconnect();
      await tester.pump();
      client.checks.single.complete(first);
      await tester.pumpAndSettle();
      await attachImage(tester);
      await switchTo(tester, 'A', row('B'));
      expect(find.text('fixture.png'), findsNothing);
      await switchTo(tester, 'B', detail(moved ? 'replacement' : 'original', 'control'));
      expect(find.byType(TextField), findsOneWidget);
      expect(client.uploads, isEmpty);
      if (moved) {
        expect(find.text('fixture.png'), findsNothing);
      } else {
        expect(find.text('fixture.png'), findsOneWidget);
        client.uploading = Completer<String>()..complete('/work/app/fixture.png');
        await tester.tap(find.byKey(const Key('chat-send')));
        await tester.pump();
        expect(client.uploads.single, first.sendTarget);
        expect(client.targets.single, first.sendTarget);
      }
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('a read-only or pending detail cannot erase a saved composer', (tester) async {
    final session = row('A');
    await openComposer(tester, session);
    await tester.enterText(find.byType(TextField), 'private');
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(chat());
    await tester.pump();
    expect(find.byType(TextField), findsNothing);
    await tester.pumpWidget(const SizedBox());
    client.checks.last.complete(session);
    await tester.pump();
    await tester.pumpWidget(chat());
    await tester.pump();
    client.checks.last.complete(row('A', level: 'view'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await openComposer(tester, session);
    expect(find.text('private'), findsOneWidget);
    expect(client.sent, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  test('drawer follows authoritative updates while retaining unsynced local changes', () {
    final a = row('A');
    final b = row('B');
    final fresh = row('new');
    final draft = DrawerSessionCatalog([a, b]);
    draft.created(fresh);
    draft.renamed(a.title, AgentSession.fromJson({...a.toSummaryJson(), 'title': 'local title'}));
    draft.replace([row('A', level: 'view'), row('C')]);
    expect(draft.rows.map((s) => s.title), ['thread-new', 'local title', 'thread-C']);
    expect(draft.rows[1].canSend, isFalse);
    draft.replace([
      AgentSession.fromJson({...a.toSummaryJson(), 'title': 'official title'}),
      fresh,
    ]);
    expect(draft.rows.map((s) => s.title), ['official title', 'thread-new']);
    draft.replace([a]);
    expect(draft.rows.single.title, a.title);
    draft.created(fresh);
    draft.invalidate();
    draft.replace([]);
    expect(draft.rows, isEmpty);
  });

  for (final change in ['workdir', 'origin', 'provider', 'permission', 'unpair', 'valid']) {
    testWidgets('drawer creation revalidates the original project and pairing: $change', (tester) async {
      final initial = row('A');
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.light(),
        home: ChatScreen(client: client, session: initial, allSessions: [initial],
            providers: const [
              AgentProviderInfo(id: 'antigravity', name: 'Antigravity', available: true, hasDesktop: true),
            ]),
      ));
      BridgeEventBus.forDevice(client.device.id).disconnect();
      await tester.pump();
      client.checks.first.complete(initial);
      await tester.pumpAndSettle();
      await tester.tap(find.text('thread-A'));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.edit_square));
      await tester.pumpAndSettle();
      final sheet = find.byType(CreateSessionSheet);
      expect(tester.widget<CreateSessionSheet>(sheet).defaultWorkdir, '/work/app');
      expect(tester.widget<CreateSessionSheet>(sheet).lockedOriginForm, 'desktop');
      if (change == 'permission') {
        BridgeEventBus.forDevice(client.device.id).emitForTest(const BridgeHubEvent(type: 'project_access_changed'));
        await tester.pump();
        client.checks.last.complete(row('A', level: 'view'));
        await tester.pumpAndSettle();
      }
      if (change == 'unpair') SessionStreamManager.release(client.device.id);
      Navigator.of(tester.element(sheet)).pop(CreateSessionInput(
        title: 'Follow up',
        workdir: change == 'workdir' ? '/clone/app' : '/work/app',
        providerId: change == 'provider' ? 'codex' : 'antigravity',
        originForm: change == 'origin' ? 'cli' : 'desktop',
      ));
      // The new conversation has a pending history request until the
      // fixture supplies its reply. Do not wait for its spinner to settle.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      if (change == 'valid') {
        expect(client.created, [('antigravity', 'desktop', '/work/app')]);
        expect(client.calls.last, 'B');
        client.checks.last.complete(row('B'));
        await tester.pumpAndSettle();
      } else {
        expect(client.created, isEmpty);
      }
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('open drawer drops every stale project and ignores taps after a permission change', (
    tester,
  ) async {
    final a = row('A');
    final b = row('B', dir: '/secret/project');
    await tester.pumpWidget(chat(initial: a, sessions: [a, b]));
    await tester.pump();
    client.checks.first.complete(a);
    await tester.pumpAndSettle();
    await tester.tap(find.text('thread-A'));
    await tester.pumpAndSettle();
    SessionSwitcherDrawer drawer() =>
        tester.widget<SessionSwitcherDrawer>(find.byType(SessionSwitcherDrawer));
    final before = drawer();
    expect(before.allSessions.map((s) => s.id), ['A', 'B']);
    BridgeEventBus.forDevice(client.device.id)
        .emitForTest(const BridgeHubEvent(type: 'project_access_changed'));
    await tester.pump();
    await tester.pump();
    expect(drawer().allSessions, isEmpty);
    client.checks.last.complete(a);
    await tester.pumpAndSettle();
    expect(drawer().allSessions, isEmpty);
    before.onSelect(b);
    await tester.pump();
    expect(client.calls, ['A', 'A']);
    expect(find.text('thread-B'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('reconnecting to a later run never reuses the earlier reply or controls', (
    tester,
  ) async {
    final original = row('A', run: 'r1', mine: true);
    final st = mgr.stateOf('A');
    mgr.syncDetails(original);
    st.messages.add(
      ChatMessage(id: 'opt_a_old', role: 'assistant', content: 'first', createdAt: DateTime.now()),
    );
    mgr.attachLiveStream(
      client: client,
      session: original,
      reuseAssistantId: 'opt_a_old',
      recoverAttempt: 1,
    );
    client.streams.single.add(
      const BridgeStreamEvent(type: 'user_prompt', text: 'next', runId: 'r2'),
    );
    client.streams.single.add(const BridgeStreamEvent(type: 'delta', text: 'second', runId: 'r2'));
    await tester.pump();
    expect(st.messages.single.content, 'first');
    expect(st.canCancel, isFalse);
    expect(client.calls, ['A']);
    client.checks.single.complete(row('A', run: 'r2', body: 'first complete'));
    await tester.pump();
    expect(client.streams, hasLength(2));
    client.streams.last.add(
      const BridgeStreamEvent(type: 'user_prompt', text: 'next', runId: 'r2'),
    );
    client.streams.last.add(const BridgeStreamEvent(type: 'delta', text: 'second', runId: 'r2'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(st.messages.map((m) => m.content), ['first complete', 'next', 'second']);
    expect(await mgr.stop('A', client: client), isFalse);
    expect(client.cancelled, isEmpty);
    expect(client.sent, isEmpty);
    mgr.revokeSession('A');
  });

  for (final interrupted in [true, false]) {
    testWidgets(
      'targeted stop waits for terminal outcome (interrupted=$interrupted)',
      (tester) async {
        final live = row('A', run: 'r1', mine: true);
        mgr.syncDetails(live);
        mgr.attachLiveStream(client: client, session: live);
        final st = mgr.stateOf('A');
        final stream = client.streams.single;
        stream.add(
          const BridgeStreamEvent(type: 'delta', text: 'partial', runId: 'r1'),
        );
        await tester.pump(const Duration(milliseconds: 100));
        expect(
          await mgr.stop('A', client: client, expectedRunId: 'r1'),
          isTrue,
        );
        mgr.syncDetails(live);
        expect(st.streaming, isTrue);
        expect(st.canCancel, isFalse);
        expect(
          await mgr.stop('A', client: client, expectedRunId: 'r1'),
          isFalse,
        );
        expect(client.cancelled, ['r1']);
        stream.add(
          BridgeStreamEvent(
            type: 'error',
            runId: 'r1',
            text: interrupted ? 'interrupted' : 'stop unconfirmed',
            outcome: interrupted ? 'cancelled' : 'failed',
          ),
        );
        await stream.close();
        await tester.pump();
        expect(st.streaming, isFalse);
        expect(st.cancelling, isFalse);
        expect(
          st.messages.single.content,
          contains(interrupted ? 'partial' : 'stop unconfirmed'),
        );
        expect(st.messages.single.content, isNot('partial'));
        expect(client.sent, isEmpty);
        mgr.syncDetails(row('A', run: 'r2', mine: true));
        expect(st.canCancel, isTrue);
        mgr.revokeSession('A');
      },
    );
  }

  for (final outcome in ['failed', 'cancelled']) {
    for (final partial in [false, true]) {
      testWidgets(
        'stop result survives history refresh ($outcome, partial=$partial)',
        (tester) async {
          final live = row('A', provider: 'codex', mine: true);
          await tester.pumpWidget(chat(initial: live));
          await tester.pump();
          client.checks.single.complete(live);
          await tester.pumpAndSettle();
          final st = mgr.stateOf('A');
          await mgr.enqueueOrSend(
            client: client,
            session: live,
            rawText: 'question',
          );
          final stream = client.streams.single;
          stream.add(
            BridgeStreamEvent(
              type: partial ? 'delta' : 'status',
              text: partial ? 'partial' : 'running',
              runId: 'r1',
            ),
          );
          await tester.pump(const Duration(milliseconds: 150));
          expect(
            await mgr.stop('A', client: client, expectedRunId: 'r1'),
            isTrue,
          );
          expect(
            await mgr.stop('A', client: client, expectedRunId: 'r1'),
            isFalse,
          );
          final text = outcome == 'failed' ? 'stop unconfirmed' : 'interrupted';
          stream.add(
            BridgeStreamEvent(
              type: 'error',
              outcome: outcome,
              text: text,
              runId: 'r1',
            ),
          );
          await stream.close();
          await tester.pump();
          final savedPartial = outcome == 'cancelled' && partial;
          expect(
            st.messages.last.content,
            contains(savedPartial ? 'partial' : text),
          );
          await tester.pump(const Duration(seconds: 7));
          if (client.checks.length < 2) {
            await tester.pump(const Duration(seconds: 31));
          }
          expect(client.checks.length, greaterThan(1));
          final refreshed = AgentSession.fromJson({
            'id': 'A',
            'providerId': 'codex',
            'workdir': '/work/app',
            'originForm': 'desktop',
            'projectAccess': 'chat',
            'hasLiveRun': false,
            'canCancel': false,
            'totalMessages': savedPartial ? 2 : 1,
            'messages': [
              {'role': 'user', 'id': 'stored-user', 'content': 'question'},
              if (savedPartial)
                {
                  'role': 'assistant',
                  'id': 'stored-assistant',
                  'content': 'interrupted: partial',
                },
            ],
          });
          client.checks.last.complete(refreshed);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 150));
          expect(
            st.messages.where((m) => m.content.contains(text)),
            hasLength(1),
          );
          expect(st.messages.first.content, 'question');
          mgr.seedHistory('A', refreshed.messages, const []);
          expect(
            st.messages.where((m) => m.content.contains(text)),
            hasLength(1),
          );
          if (!savedPartial) {
            mgr.seedHistory('A', [
              ...refreshed.messages,
              ChatMessage(id: 'later', role: 'user', content: 'next question', createdAt: DateTime.now()),
            ], const []);
            expect(st.messages.map((m) => m.content), ['question', text, 'next question']);
            mgr.dismissStopNotice(
              'A',
              st.messages.singleWhere(st.isStopNotice),
            );
            mgr.seedHistory('A', refreshed.messages, const []);
            expect(st.messages.single.content, 'question');
          }
          expect(client.cancelled, ['r1']);
          expect(client.sent, ['question']);
          await tester.pumpWidget(const SizedBox());
        },
      );
    }
  }

  testWidgets('idle after a lost stop reply keeps a notice without resending', (
    tester,
  ) async {
    final live = row('A', mine: true, run: 'r1');
    mgr.syncDetails(live);
    mgr.attachLiveStream(client: client, session: live);
    final stream = client.streams.single;
    stream.add(const BridgeStreamEvent(type: 'status', runId: 'r1'));
    await tester.pump();
    expect(await mgr.stop('A', client: client, expectedRunId: 'r1'), isTrue);
    stream.add(const BridgeStreamEvent(type: 'transport_lost'));
    await stream.close();
    await tester.pump(const Duration(seconds: 2));
    expect(client.streams, hasLength(2));
    client.streams.last.add(const BridgeStreamEvent(type: 'idle'));
    await client.streams.last.close();
    await tester.pump();
    client.checks.single.complete(row('A'));
    await tester.pump();
    final st = mgr.stateOf('A');
    expect(st.messages.where(st.isStopNotice), hasLength(1));
    mgr.syncDetails(row('A', mine: true, run: 'r2'));
    expect(st.canCancel, isTrue);
    expect(client.cancelled, ['r1']);
    expect(client.sent, isEmpty);
    mgr.revokeSession('A');
    expect(st.messages, isEmpty);
  });

  for (final ack in ['first', 'disconnected', 'reattached']) {
    for (final kind in ['idle', 'same', 'next']) {
      testWidgets('targeted stop reply $ack, reconnect to $kind', (tester) async {
        final live = row('A', provider: 'codex', mine: true, run: 'r1');
        mgr.syncDetails(live);
        mgr.attachLiveStream(client: client, session: live);
        final stream = client.streams.single;
        stream.add(const BridgeStreamEvent(type: 'status', runId: 'r1'));
        await tester.pump();
        final reply = client.stopReply = Completer<bool>();
        final pending = mgr.stop('A', client: client, expectedRunId: 'r1');
        Future<void> acknowledge(String phase) async {
          if (ack != phase) return;
          reply.complete(true);
          await tester.pump();
          expect(await pending, isTrue);
        }

        await acknowledge('first');
        stream.add(const BridgeStreamEvent(type: 'transport_lost'));
        await stream.close();
        await tester.pump();
        await acknowledge('disconnected');
        await tester.pump(const Duration(seconds: 2));
        expect(client.streams, hasLength(2));
        final reconnect = client.streams.last;
        if (kind == 'idle') {
          reconnect.add(const BridgeStreamEvent(type: 'idle'));
          await reconnect.close();
          await tester.pump();
          client.checks.single.complete(row('A', provider: 'codex'));
        } else if (kind == 'same') {
          reconnect.add(const BridgeStreamEvent(type: 'status', runId: 'r1'));
        } else {
          reconnect.add(const BridgeStreamEvent(type: 'status', runId: 'r2'));
          await tester.pump();
          client.checks.single.complete(row('A', provider: 'codex', run: 'r2', mine: true));
        }
        await tester.pump();
        await acknowledge('reattached');
        final st = mgr.stateOf('A');
        expect(st.messages.where(st.isStopNotice), hasLength(kind == 'same' ? 0 : 1));
        expect(await mgr.stop('A', client: client, expectedRunId: 'r1'), isFalse);
        if (kind == 'next') {
          expect(st.liveRunId, 'r2');
          expect(st.canCancel, isTrue);
        }
        expect(client.cancelled, ['r1']);
        expect(client.sent, isEmpty);
      });
    }
  }

  for (final mine in [true, false]) {
    testWidgets('rejected stop uses latest ownership (mine=$mine)', (tester) async {
      final live = row('A', run: 'r1', mine: true);
      mgr.syncDetails(live);
      mgr.attachLiveStream(client: client, session: live);
      client.streams.single.add(const BridgeStreamEvent(type: 'status', runId: 'r1'));
      await tester.pump();
      final reply = client.stopReply = Completer<bool>();
      final pending = mgr.stop('A', client: client, expectedRunId: 'r1');
      mgr.syncDetails(row('A', run: 'r1', mine: mine));
      expect(mgr.stateOf('A').canCancel, isFalse);
      reply.complete(false);
      await tester.pump();
      expect(await pending, isFalse);
      expect(mgr.stateOf('A').canCancel, mine);
      expect(client.cancelled, ['r1']);
    });
  }

  testWidgets('queued prompts keep the original project and access ceiling', (tester) async {
    final live = row('A', mine: true, run: 'r1');
    mgr.syncDetails(live);
    mgr.attachLiveStream(client: client, session: live);
    client.streams.single.add(const BridgeStreamEvent(type: 'status', runId: 'r1'));
    await tester.pump();
    expect(await mgr.enqueueOrSend(client: client, session: live, rawText: 'first'), isTrue);
    expect(await mgr.enqueueOrSend(client: client, session: live, rawText: 'second'), isTrue);
    mgr.pauseSession('A');
    mgr.syncDetails(row('A', level: 'control'));
    await mgr.flushNextQueued('A', client: client);
    expect(client.targets.single?.toJson(), {
      'providerId': 'antigravity',
      'originForm': 'desktop',
      'workdir': '/work/app',
      'canonicalSessionId': 'A',
      'projectAccess': 'chat',
    });
    mgr.syncDetails(row('A', dir: '/other', level: 'control'));
    await mgr.flushNextQueued('A', client: client);
    client.streams.last.add(const BridgeStreamEvent(type: 'error', httpStatus: 409));
    await tester.pump();
    expect(client.streams.last.hasListener, isFalse);
    final other = row('A', dir: '/other', level: 'control');
    expect(mgr.takeRecoveryDrafts(other, ChatDraft.keyFor(client.device, other.sendTarget)), isEmpty);
    expect(client.sent, ['first']);
    expect(mgr.stateOf('A').queue, isEmpty);
    expect(mgr.stateOf('A').messages, isEmpty);
  });

  for (final change in ['project', 'origin', 'permission', 'revoke']) {
    testWidgets('stop notice cannot cross a change of $change', (tester) async {
      final live = row('A', mine: true);
      await mgr.enqueueOrSend(
        client: client,
        session: live,
        rawText: 'question',
      );
      final stream = client.streams.single;
      stream.add(const BridgeStreamEvent(type: 'status', runId: 'r1'));
      await tester.pump();
      expect(await mgr.stop('A', client: client, expectedRunId: 'r1'), isTrue);
      stream.add(
        const BridgeStreamEvent(
          type: 'error',
          runId: 'r1',
          outcome: 'failed',
          text: 'old stop',
        ),
      );
      await stream.close();
      await tester.pump();
      final st = mgr.stateOf('A');
      expect(st.messages.where(st.isStopNotice), hasLength(1));
      if (change == 'revoke') mgr.revokeSession('A');
      mgr.syncDetails(
        row(
          'A',
          dir: change == 'project' ? '/other' : '/work/app',
          origin: change == 'origin' ? 'cli' : 'desktop',
          level: change == 'permission' ? 'view' : 'chat',
        ),
      );
      mgr.seedHistory('A', const [], const []);
      expect(st.messages, isEmpty);
    });
  }

  group('single-host conversation recovery', () {
    for (final scenario in ['delivered', 'reattached', 'newer', 'legacy', 'incomplete']) {
      testWidgets('run banner follows the matching terminal receipt: $scenario', (tester) async {
        await openComposer(tester, row('A'));
        final bus = BridgeEventBus.forDevice(client.device.id);
        final banner = find.text(S.t('电脑端运行中 · 正在实时同步输出', 'Running on desktop · syncing live'));
        await tester.enterText(find.byType(TextField), 'first');
        await tester.pump();
        await tester.tap(find.byKey(const Key('chat-send')));
        await tester.pump();
        final first = client.streams.single;
        first.add(const BridgeStreamEvent(type: 'delta', runId: 'first', text: 'partial'));
        await tester.pump();
        bus.emitForTest(BridgeHubEvent(
          type: 'session_started', sessionId: 'A', runId: scenario == 'legacy' ? '' : 'first',
        ));
        await tester.pump();
        if (scenario == 'reattached') {
          first.add(const BridgeStreamEvent(type: 'transport_lost'));
          await first.close();
          await tester.pump();
          await tester.pump(const Duration(seconds: 1));
          expect(client.streams, hasLength(2));
          client.streams.last.add(const BridgeStreamEvent(type: 'delta', runId: 'first', text: 'partial'));
          await tester.pump();
        }
        if (scenario == 'newer') {
          bus.emitForTest(const BridgeHubEvent(type: 'session_started', sessionId: 'A', runId: 'second'));
          await tester.pump();
          bus.emitForTest(const BridgeHubEvent(type: 'session_finished', sessionId: 'A', runId: 'first'));
          await tester.pump();
        }
        final stream = client.streams.last;
        stream.add(BridgeStreamEvent(
          type: 'done', runId: 'first', outcome: scenario == 'incomplete' ? '' : 'succeeded',
        ));
        await stream.close();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(mgr.stateOf('A').streaming, isFalse);
        final terminal = scenario == 'delivered' || scenario == 'reattached';
        expect(banner, terminal ? findsNothing : findsOneWidget);
        if (scenario == 'newer') {
          // Replaying the preceding start after the reply arrived cannot
          // displace an active run or hide its progress.
          bus.emitForTest(const BridgeHubEvent(type: 'session_started', sessionId: 'A', runId: 'first'));
          await tester.pump();
          expect(banner, findsOneWidget);
        }
        expect(client.sent, ['first']);
        await tester.pumpWidget(const SizedBox());
      });
    }

    for (final denied in [false, true]) {
      testWidgets('stream recovery retries a transient history failure only, denied=$denied', (tester) async {
        await tester.pumpWidget(chat());
        await tester.pump();
        final bus = BridgeEventBus.forDevice(client.device.id);
        client.checks.single.completeError(
          denied ? const SessionAccessDenied() : TimeoutException('lost link'),
        );
        await tester.pump();
        expect(find.byKey(const Key('chat-retry')), findsOneWidget);
        bus.connectedNotifier.value = true;
        await tester.pump();
        expect(client.calls.length, denied ? 1 : 2);
        if (!denied) {
          bus.connectedNotifier.value = false;
          bus.connectedNotifier.value = true;
          await tester.pump();
          expect(client.calls, ['A', 'A']);
          client.checks.last.complete(row('A', body: 'back online'));
          await tester.pumpAndSettle();
          expect(find.byType(TextField), findsOneWidget);
          expect(mgr.stateOf('A').messages.single.content, 'back online');
        } else {
          expect(find.byType(TextField), findsNothing);
        }
        expect(client.sent, isEmpty);
        await tester.pumpWidget(const SizedBox());
      });
    }

    testWidgets('session events during a read collapse into one fresh tail, with no stale attachment', (tester) async {
      await openComposer(tester, row('A', body: 'before'));
      final bus = BridgeEventBus.forDevice(client.device.id);
      bus.emitForTest(const BridgeHubEvent(type: 'session_started', sessionId: 'A', runId: 'old'));
      await tester.pump();
      expect(client.checks, hasLength(2));
      for (final type in ['session_finished', 'queue_changed', 'queue_changed']) {
        bus.emitForTest(BridgeHubEvent(type: type, sessionId: 'A', runId: 'old'));
      }
      await tester.pump();
      expect(client.checks, hasLength(2));
      client.checks.last.complete(row('A', run: 'old', body: 'stale'));
      await tester.pump();
      expect(client.streams, isEmpty);
      expect(client.checks, hasLength(3));
      client.checks.last.complete(row('A', body: 'new reply'));
      await tester.pumpAndSettle();
      expect(mgr.stateOf('A').messages.single.content, 'new reply');
      expect(client.checks, hasLength(3));
      expect(client.sent, isEmpty);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('old idle response cannot erase a send accepted after the read began', (tester) async {
      await openComposer(tester, row('A'));
      final bus = BridgeEventBus.forDevice(client.device.id);
      bus.emitForTest(const BridgeHubEvent(type: 'queue_changed', sessionId: 'A'));
      await tester.pump();
      final old = client.checks.last;
      expect(client.checks, hasLength(2));
      await tester.enterText(find.byType(TextField), 'first prompt');
      await tester.pump();
      await tester.tap(find.byKey(const Key('chat-send')));
      await tester.pump();
      final stream = client.streams.single;
      stream.add(const BridgeStreamEvent(type: 'delta', text: 'real reply', runId: 'run'));
      stream.add(const BridgeStreamEvent(type: 'done', runId: 'run'));
      await stream.close();
      await tester.pump();
      old.complete(row('A', body: 'late response'));
      await tester.pump();
      expect(mgr.stateOf('A').messages.map((m) => m.content), ['first prompt', 'real reply']);
      expect(client.sent, ['first prompt']);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('an offline tap preserves the composer and never replays after a network change', (tester) async {
      final transport = NativeBridge.networkTransportNotifier;
      final previous = transport.value;
      addTearDown(() => transport.value = previous);
      await openComposer(tester, row('A'));
      final input = find.byType(TextField);
      await tester.enterText(input, 'keep me');
      transport.value = 'none';
      await tester.pump();
      await tester.tap(find.byKey(const Key('chat-send')));
      await tester.pump();
      expect(client.sent, isEmpty);
      expect(tester.widget<TextField>(input).controller!.text, 'keep me');
      transport.value = 'wifi';
      await tester.pump();
      if (client.checks.length == 2) client.checks.last.complete(row('A'));
      await tester.pump();
      expect(client.sent, isEmpty);
      await tester.tap(find.byKey(const Key('chat-send')));
      await tester.pump();
      expect(client.sent, ['keep me']);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('recovery keeps the draft while replaying the accepted reply once', (tester) async {
      await openComposer(tester, row('A'));
      final input = find.byType(TextField);
      final send = find.byKey(const Key('chat-send'));
      await tester.enterText(input, 'first');
      await tester.pump();
      await tester.tap(send);
      await tester.pump();
      final first = client.streams.single;
      first.add(const BridgeStreamEvent(type: 'delta', runId: 'r', text: 'half'));
      first.add(const BridgeStreamEvent(type: 'transport_lost'));
      await first.close();
      await tester.pump();
      await tester.enterText(input, 'second');
      await tester.pump();
      await tester.tap(send);
      await tester.pump();
      expect(client.sent, ['first']);
      expect(tester.widget<TextField>(input).controller!.text, 'second');
      await tester.pump(const Duration(seconds: 1));
      expect(client.streams, hasLength(2));
      await tester.tap(send);
      await tester.pump();
      expect(client.sent, ['first']);
      final restored = client.streams.last;
      restored.add(const BridgeStreamEvent(type: 'delta', runId: 'r', text: 'whole'));
      restored.add(const BridgeStreamEvent(type: 'done', runId: 'r'));
      await restored.close();
      await tester.pump();
      expect(mgr.stateOf('A').messages.map((m) => m.content), ['first', 'whole']);
      expect(tester.widget<TextField>(input).controller!.text, 'second');
      await tester.tap(send);
      await tester.pump();
      expect(client.sent, ['first', 'second']);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('repeated lost GETs retain the partial reply and clear stale stop controls', (tester) async {
      final first = row('A', run: 'r', mine: true);
      mgr.syncDetails(first);
      mgr.attachLiveStream(client: client, session: first);
      client.streams.single.add(const BridgeStreamEvent(type: 'delta', runId: 'r', text: 'partial'));
      for (final delay in [1, 2, 4, 0]) {
        final stream = client.streams.last;
        stream.add(const BridgeStreamEvent(type: 'transport_lost'));
        await stream.close();
        await tester.pump();
        if (delay > 0) await tester.pump(Duration(seconds: delay));
      }
      final st = mgr.stateOf('A');
      expect(client.streams, hasLength(4));
      expect(client.sent, isEmpty);
      expect(st.messages.where((m) => m.role == 'assistant').map((m) => m.content), ['partial']);
      expect(st.canCancel, isFalse);
      expect(st.statusHint, isNotEmpty);
      expect(st.streaming, isFalse);
    });

    testWidgets('recovery budget restarts only when the same turn makes new progress', (tester) async {
      final first = row('A', run: 'r', mine: true);
      mgr.syncDetails(first);
      mgr.attachLiveStream(client: client, session: first);
      for (final delay in [1, 2, 4, 1]) {
        final stream = client.streams.last;
        final progress = client.streams.length == 4 ? 'partial + next' : 'partial';
        stream.add(BridgeStreamEvent(type: 'delta', runId: 'r', text: progress));
        stream.add(const BridgeStreamEvent(type: 'transport_lost'));
        await stream.close();
        await tester.pump();
        await tester.pump(Duration(seconds: delay));
      }
      expect(client.streams, hasLength(5));
      final last = client.streams.last;
      last.add(const BridgeStreamEvent(type: 'delta', runId: 'r', text: 'partial + next + final'));
      last.add(const BridgeStreamEvent(type: 'done', runId: 'r'));
      await last.close();
      await tester.pump();
      expect(mgr.stateOf('A').messages.single.content, 'partial + next + final');
      expect(client.sent, isEmpty);
    });

    testWidgets('recovery budget caps identical replays and blocks unconfirmed queue dispatch', (
      tester,
    ) async {
      await openComposer(tester, row('A', level: 'control'));
      await tester.enterText(find.byType(TextField), 'primary');
      await tester.pump();
      await tester.tap(find.byKey(const Key('chat-send')));
      await tester.pump();
      const queued = ServerQueuedTurn(id: 'one', prompt: 'one', canRemove: true);
      mgr.syncServerQueue('A', [queued]);
      final dispatch = find.text(S.t('立即发送', 'Send now'));
      final st = mgr.stateOf('A');
      for (final delay in [1, 2, 4, 0]) {
        final stream = client.streams.last;
        stream.add(const BridgeStreamEvent(type: 'delta', runId: 'r', text: 'same'));
        stream.add(const BridgeStreamEvent(type: 'transport_lost'));
        await stream.close();
        await tester.pump();
        if (delay > 0) {
          expect(st.recovering, isTrue);
          expect(dispatch, findsNothing);
          await tester.pump(Duration(seconds: delay));
        }
      }
      expect(client.streams, hasLength(4));
      expect(st.needsResultCheck, isTrue);
      expect(find.byKey(const Key('queue-toggle')), findsOneWidget);
      await mgr.flushNextQueued('A', client: client, expectedId: 'srv:one');
      expect(client.flushed, isEmpty);
      expect(dispatch, findsNothing);
      expect(client.sent, ['primary']);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('review reconnect distinguishes an offline phone from a lost event subscription', (tester) async {
      final transport = NativeBridge.networkTransportNotifier;
      final previous = transport.value;
      addTearDown(() => transport.value = previous);
      await openComposer(tester, row('A'));
      BridgeEventBus.forDevice(client.device.id).disconnectedBannerNotifier.value = true;
      transport.value = 'none';
      await tester.pump();
      expect(find.text(S.t('手机离线，恢复连接后可发送', 'Phone offline. Send when reconnected.')), findsOneWidget);
      expect(find.text(S.t('正在恢复状态同步', 'Reconnecting to status updates')), findsNothing);
      expect(find.byTooltip(S.t('重新连接状态同步', 'Reconnect to status updates')), findsNothing);
      expect(client.sent, isEmpty);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('review reconnect keeps reply progress and result checks above event status', (tester) async {
      await openComposer(tester, row('A'));
      final banner = BridgeEventBus.forDevice(client.device.id).disconnectedBannerNotifier;
      banner.value = true;
      await tester.pump();
      expect(find.text(S.t('正在恢复状态同步', 'Reconnecting to status updates')), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'original');
      await tester.pump();
      await tester.tap(find.byKey(const Key('chat-send')));
      await tester.pump();
      for (final delay in [1, 2, 4, 0]) {
        final stream = client.streams.last;
        stream.add(const BridgeStreamEvent(type: 'delta', runId: 'r', text: 'partial'));
        stream.add(const BridgeStreamEvent(type: 'transport_lost'));
        await stream.close();
        await tester.pump();
        final st = mgr.stateOf('A');
        expect(banner.value, isTrue);
        expect(find.text(st.statusHint!), findsOneWidget);
        if (delay > 0) await tester.pump(Duration(seconds: delay));
      }
      expect(mgr.stateOf('A').needsResultCheck, isTrue);
      expect(find.byKey(const Key('chat-check-result')), findsOneWidget);
      banner.value = false;
      await tester.pump();
      expect(find.text(mgr.stateOf('A').statusHint!), findsOneWidget);
      expect(client.sent, ['original']);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('manual outcome check reads once and never sends the prompt again', (tester) async {
      await openComposer(tester, row('A'));
      await tester.enterText(find.byType(TextField), 'original');
      await tester.pump();
      await tester.tap(find.byKey(const Key('chat-send')));
      await tester.pump();
      client.streams.single.add(const BridgeStreamEvent(type: 'delta', runId: 'r', text: 'partial'));
      for (final delay in [1, 2, 4, 0]) {
        final stream = client.streams.last;
        stream.add(const BridgeStreamEvent(type: 'transport_lost'));
        await stream.close();
        await tester.pump();
        if (delay > 0) await tester.pump(Duration(seconds: delay));
      }
      final refresh = find.byKey(const Key('chat-check-result'));
      expect(refresh, findsOneWidget);
      await tester.enterText(find.byType(TextField), 'next draft');
      await tester.pump();
      await tester.tap(refresh);
      await tester.tap(refresh);
      await tester.pump();
      expect(client.calls, ['A', 'A']);
      client.checks.last.complete(row('A'));
      await tester.pump();
      expect(refresh, findsOneWidget);
      expect(mgr.stateOf('A').messages.last.content, 'partial');
      await tester.tap(refresh);
      await tester.pump();
      client.checks.last.complete(row('A', body: 'final reply'));
      await tester.pumpAndSettle();
      expect(refresh, findsNothing);
      expect(mgr.stateOf('A').messages.single.content, 'final reply');
      expect(client.sent, ['original']);
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'next draft');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a truncated replay cannot shorten an already displayed prefix', (tester) async {
      await mgr.sendPrompt(client: client, session: row('A'), rawText: 'one');
      final st = mgr.stateOf('A');
      for (final text in ['partial', 'pa']) {
        final stream = client.streams.last;
        stream.add(BridgeStreamEvent(type: 'delta', runId: 'r', text: text));
        stream.add(const BridgeStreamEvent(type: 'transport_lost'));
        await stream.close();
        await tester.pump();
        expect(st.messages.last.content, 'partial');
        await tester.pump(const Duration(seconds: 2));
      }
      final full = client.streams.last;
      full.add(const BridgeStreamEvent(type: 'delta', runId: 'r', text: 'partial reply'));
      full.add(const BridgeStreamEvent(type: 'done', runId: 'r'));
      await full.close();
      await tester.pump();
      expect(st.messages.map((m) => m.content), ['one', 'partial reply']);
      expect(client.sent, ['one']);
    });

    testWidgets('a rejected live subscription invalidates access without a retry loop', (tester) async {
      final initial = row('A', run: 'r', body: 'private');
      mgr.syncDetails(initial);
      mgr.seedHistory('A', initial.messages, []);
      mgr.attachLiveStream(client: client, session: initial);
      final sub = client.streams.single;
      sub.add(const BridgeStreamEvent(type: 'transport_lost', httpStatus: 403));
      await sub.close();
      await tester.pump(const Duration(seconds: 8));
      final st = mgr.stateOf('A');
      expect(st.messages, isEmpty);
      expect(st.recovering, isFalse);
      expect(st.accessFailure, isNotNull);
      expect(client.streams, hasLength(1));
      expect(client.sent, isEmpty);
    });

    testWidgets('idle without new server history keeps the last partial reply available for review',
        (tester) async {
      final initial = row('A', body: 'before');
      mgr.syncDetails(initial);
      mgr.seedHistory('A', initial.messages, []);
      await mgr.sendPrompt(client: client, session: initial, rawText: 'one');
      final first = client.streams.single;
      first.add(const BridgeStreamEvent(type: 'delta', text: 'partial', runId: 'r'));
      first.add(const BridgeStreamEvent(type: 'transport_lost'));
      await first.close();
      await tester.pump(const Duration(seconds: 1));
      final retry = client.streams.last;
      retry.add(const BridgeStreamEvent(type: 'idle'));
      await retry.close();
      await tester.pump();
      client.checks.single.complete(initial);
      await tester.pump();
      final st = mgr.stateOf('A');
      expect(st.messages.map((m) => m.content), ['before', 'one', 'partial']);
      expect(st.needsResultCheck, isTrue);
      expect(st.recovering, isFalse);
      expect(client.sent, ['one']);
      expect(st.queue, isEmpty);
    });

    testWidgets('a new path supersedes a silent GET before its first frame', (tester) async {
      final first = row('A', run: 'r', mine: true);
      mgr.syncDetails(first);
      mgr.attachLiveStream(client: client, session: first);
      final silent = client.streams.single;
      expect(silent.hasListener, isTrue);
      mgr.networkChanged(available: false);
      await tester.pump();
      expect(silent.hasListener, isFalse);
      mgr.networkChanged(available: true);
      await tester.pump(Duration.zero);
      expect(client.streams, hasLength(2));
      final live = client.streams.last;
      live.add(const BridgeStreamEvent(type: 'delta', runId: 'r', text: 'live reply'));
      live.add(const BridgeStreamEvent(type: 'done', runId: 'r'));
      await live.close();
      await tester.pump();
      expect(mgr.stateOf('A').messages.single.content, 'live reply');
      expect(client.sent, isEmpty);
    });

    testWidgets('idle reconnect rechecks an already active successor before showing it', (tester) async {
      final first = row('A', run: 'r1');
      mgr.syncDetails(first);
      mgr.attachLiveStream(client: client, session: first, recoverAttempt: 1);
      client.streams.single.add(const BridgeStreamEvent(type: 'idle'));
      await client.streams.single.close();
      await tester.pump();
      client.checks.single.complete(row('A', run: 'r2', body: 'completed'));
      await tester.pump();
      expect(client.streams, hasLength(2));
      client.streams.last.add(const BridgeStreamEvent(type: 'delta', runId: 'r2', text: 'new'));
      client.streams.last.add(const BridgeStreamEvent(type: 'done', runId: 'r2'));
      await client.streams.last.close();
      await tester.pump();
      expect(mgr.stateOf('A').messages.map((m) => m.content), ['completed', 'new']);
      expect(client.sent, isEmpty);
    });

    testWidgets('a path change reattaches a silent acknowledged turn only once after connectivity returns',
        (tester) async {
      final session = row('A');
      await mgr.sendPrompt(client: client, session: session, rawText: 'start');
      final sent = client.streams.single;
      sent.add(const BridgeStreamEvent(type: 'delta', runId: 'r', text: 'partial'));
      await tester.pump();
      mgr.networkChanged(available: false);
      expect(sent.hasListener, isFalse);
      final st = mgr.stateOf('A');
      expect(st.recovering, isTrue);
      await tester.pump(const Duration(minutes: 1));
      expect(client.streams, hasLength(1));
      expect(st.messages.last.content, 'partial');
      mgr.networkChanged(available: true);
      mgr.networkChanged(available: true);
      await tester.pump(Duration.zero);
      expect(client.streams, hasLength(2));
      final recovered = client.streams.last;
      recovered.add(const BridgeStreamEvent(type: 'delta', runId: 'r', text: 'full'));
      recovered.add(const BridgeStreamEvent(type: 'done', runId: 'r'));
      await recovered.close();
      await tester.pump();
      expect(st.recovering, isFalse);
      expect(st.messages.map((m) => m.content), ['start', 'full']);
      expect(client.sent, ['start']);
    });

    testWidgets('path changes while waiting for a receipt never resubmit or lose the acknowledgement',
        (tester) async {
      await mgr.sendPrompt(client: client, session: row('A'), rawText: 'one');
      final original = client.streams.single;
      mgr.networkChanged(available: false);
      mgr.networkChanged(available: true);
      await tester.pump(const Duration(seconds: 4));
      expect(original.hasListener, isTrue);
      original.add(const BridgeStreamEvent(type: 'delta', runId: 'r', text: 'accepted'));
      original.add(const BridgeStreamEvent(type: 'done', runId: 'r'));
      await original.close();
      await tester.pump();
      expect(mgr.stateOf('A').messages.last.content, 'accepted');
      expect(client.sent, ['one']);
      expect(client.streams, hasLength(1));
    });

    for (final mode in ['unpaired', 'denied', 'scope']) {
      testWidgets('pending network recovery is cancelled when $mode', (tester) async {
        await mgr.sendPrompt(client: client, session: row('A'), rawText: 'one');
        client.streams.single.add(const BridgeStreamEvent(type: 'status', runId: 'r'));
        await tester.pump();
        mgr.networkChanged(available: false);
        final st = mgr.stateOf('A');
        expect(st.recovering, isTrue);
        switch (mode) {
          case 'unpaired':
            SessionStreamManager.release(client.device.id);
          case 'denied':
            mgr.revokeSession('A');
          case 'scope':
            mgr.syncDetails(row('A', dir: '/other'));
        }
        mgr.networkChanged(available: true);
        await tester.pump(const Duration(minutes: 1));
        expect(st.recovering, isFalse);
        expect(client.sent, ['one']);
        expect(client.streams, hasLength(1));
        expect(st.messages, isEmpty);
      });
    }
  });

  testWidgets('the same run resumes in one bubble without another POST', (tester) async {
    final first = row('A', run: 'r1', mine: true);
    mgr.syncDetails(first);
    final st = mgr.stateOf('A');
    st.messages.add(
      ChatMessage(id: 'reply', role: 'assistant', content: 'before', createdAt: DateTime.now()),
    );
    mgr.attachLiveStream(
      client: client,
      session: first,
      reuseAssistantId: 'reply',
      recoverAttempt: 1,
    );
    client.streams.single.add(const BridgeStreamEvent(type: 'delta', text: 'replay', runId: 'r1'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(st.messages.single.content, 'replay');
    expect(client.sent, isEmpty);
    expect(st.canCancel, isTrue);
    mgr.revokeSession('A');
  });

  testWidgets('image receipt hides upload exceptions and keeps a single editable copy', (
    tester,
  ) async {
    final image = PickedImage(name: 'first.png', bytes: Uint8List(4));
    client.uploading = Completer<String>();
    final pending = mgr.sendPrompt(client: client, session: row('A'), rawText: 'review', image: image);
    client.uploading!.completeError(Exception('HandshakeException private-file.test /tmp/photo.png'));
    await pending;
    final st = mgr.stateOf('A');
    expect(st.queue.single.image, same(image));
    expect(st.messages.last.content, isNot(contains('private-file.test')));
    expect(st.messages.last.content, isNot(contains('HandshakeException')));
    expect(client.sent, isEmpty);
    client.uploading = Completer<String>()..complete('/work/app/.meshdesk_uploads/img_10_1.png');
    await mgr.flushNextQueued('A', client: client);
    expect(client.uploads, hasLength(2));
    expect(client.sent.single, contains('review'));
    expect(st.messages.where((m) => m.role == 'user'), hasLength(1));
    expect(st.messages.where((m) => m.role == 'error'), isEmpty);
    mgr.revokeSession('A');
  });

  for (final variant in ['same', 'changed permission', 'rejected', 'new request']) {
    testWidgets('image receipt belongs to the unsent queue item only · $variant', (tester) async {
      final image = PickedImage(name: 'first.png', bytes: Uint8List(4));
      final session = row('A', level: 'control');
      const path = '/work/app/.meshdesk_uploads/img_10_1.png';
      const fresh = '/work/app/.meshdesk_uploads/img_20_1.png';
      client.uploading = Completer<String>()..complete(path);
      await mgr.sendPrompt(client: client, session: session, rawText: 'review', image: image);
      final st = mgr.stateOf('A');
      final event = variant == 'rejected'
          ? const BridgeStreamEvent(type: 'error', httpStatus: 409, text: 'rejected')
          : const BridgeStreamEvent(type: 'error', beforeBody: true, text: 'not sent');
      for (var i = 0; i < (variant == 'same' ? 2 : 1); i++) {
        final stream = client.streams.last;
        stream.add(event);
        await stream.close();
        await tester.pump();
        expect(st.queue.single.interrupted, isTrue);
        expect(st.queue.single.preview, isNot(contains(path)));
        final other = _Fixture('other-pairing');
        await mgr.flushNextQueued('A', client: other, expectedId: st.queue.single.id);
        expect(other.sent, isEmpty);
        expect(other.uploads, isEmpty);
        if (variant == 'changed permission') mgr.syncDetails(row('A'));
        client.uploading = Completer<String>()..complete(fresh);
        final id = st.queue.single.id;
        if (variant == 'new request') {
          await mgr.removeQueued('A', id, client: client);
          await mgr.sendPrompt(client: client, session: session, rawText: 'review', image: image);
        } else {
          await mgr.flushNextQueued('A', client: client, expectedId: id);
        }
        expect(client.uploads, hasLength(variant == 'same' ? 1 : 2));
        expect(client.sent.last, contains(variant == 'same' ? path : fresh));
      }
      expect(st.messages.every((m) => !m.content.contains('.meshdesk_uploads')), isTrue);
      if (variant == 'same') {
        expect(st.messages.where((m) => m.role == 'user'), hasLength(1));
        expect(st.messages.where((m) => m.role == 'error'), isEmpty);
      }
      mgr.revokeSession('A');
    });
  }

  testWidgets('failed upload remains a single explicit retry with original image', (tester) async {
    final image = PickedImage(name: 'first.png', bytes: Uint8List(4));
    await mgr.enqueueOrSend(client: client, session: row('A'), rawText: 'analyze', image: image);
    expect(mgr.stateOf('A').queue.single.image, same(image));
    expect(mgr.stateOf('A').queue.single.interrupted, isTrue);
    expect(client.sent, isEmpty);
  });

  testWidgets('drawer starts at the exact project, provider and origin', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: SessionSwitcherDrawer(
            currentSession: row('A'),
            deviceId: client.device.id,
            allSessions: [
              row('A'),
              row('B'),
              row('C', dir: '/other/app'),
              row('D', origin: 'cli'),
            ],
            onSelect: (_) {},
          ),
        ),
      ),
    );
    expect(find.text('thread-B'), findsOneWidget);
    expect(find.text('thread-C'), findsNothing);
    expect(find.text('thread-D'), findsNothing);
  });

  testWidgets('revocation wins against a late history response and immediately releases voice', (
    tester,
  ) async {
    final bus = BridgeEventBus.forDevice(client.device.id);
    const policy = BridgeHubEvent(type: 'project_access_changed');
    await tester.pumpWidget(chat());
    await tester.pump();
    bus.emitForTest(policy);
    await tester.pump();
    expect(client.calls, ['A', 'A']);
    client.checks.last.completeError(const SessionAccessDenied('fixture denied'));
    await tester.pump();
    client.checks.first.complete(row('A', body: 'late private text'));
    await tester.pump();
    expect(find.text('fixture denied'), findsOneWidget);
    expect(find.byType(ChatBubble), findsNothing);
    expect(mgr.stateOf('A').messages, isEmpty);
    await tester.tap(find.byKey(const Key('chat-retry')));
    await tester.pump();
    client.checks.last.complete(row('A', body: 'visible until revoked'));
    await tester.pump();
    expect(find.byType(ChatBubble), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getKeys().where((k) => k.startsWith('meshdesk_chat_snap_')), isEmpty);
    expect(
      VoiceService.instance.target,
      SessionLink('A', client.device.id, client.device.clientDeviceId).encode(),
    );
    bus.emitForTest(policy);
    await tester.pump();
    expect(VoiceService.instance.target, isNull);
    expect(find.byType(ChatBubble), findsNothing);
    expect(find.byType(TextField), findsNothing);
    client.checks.last.completeError(const SessionAccessDenied());
    await tester.pump();
    expect(mgr.stateOf('A').messages, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  const legacyKey = 'meshdesk_draft_md1:fixture-chat:A';
  const pairedKey = '$legacyKey:pair:device-A';
  const recover = Key('recover_legacy_draft');
  const confirm = Key('confirm_legacy_draft');

  Future<DeviceRepository> upgrade({bool hasNewer = false, bool duplicates = false}) async {
    final oldDevice = client.device.copyWith(sharedKey: 'fixture-secret').toJson()
      ..remove('legacyDrafts');
    SharedPreferences.setMockInitialValues({
      'meshdesk_devices_v1': jsonEncode([oldDevice, if (duplicates) oldDevice]),
      legacyKey: 'old draft',
      if (hasNewer) pairedKey: 'new draft',
      'meshdesk_draft_md1:other:A': 'other host',
      'meshdesk_draft_md1:fixture-chat:B': 'other session',
    });
    final repo = DeviceRepository();
    await repo.load();
    client = _Fixture('device-A', repo.devices.first);
    return repo;
  }

  Future<void> openUpgrade(WidgetTester tester, {bool hasNewer = false}) async {
    await upgrade(hasNewer: hasNewer);
    await tester.pumpWidget(chat());
    // This fixture drives detail checks directly, with no live Bridge stream.
    BridgeEventBus.forDevice(client.device.id).disconnect();
    await tester.pump();
    expect(find.byKey(recover), findsNothing);
    client.checks.single.complete(row('A'));
    await tester.pumpAndSettle();
  }

  const nativeOldId = 'agy_demo';
  const nativeOldKey = 'meshdesk_draft_md1:fixture-chat:$nativeOldId';
  const nativePairedKey = '$nativeOldKey:pair:device-A';
  const nativeCurrentKey = 'meshdesk_draft_md1:fixture-chat:agy_~cli~demo:pair:device-A';

  AgentSession nativeDetail({
    String origin = 'cli',
    String? alias,
    String dir = '/work/app',
    String level = 'chat',
  }) {
    final current = 'agy_~$origin~demo';
    return AgentSession.fromJson({
      ...row(alias ?? current, origin: origin, dir: dir, level: level).toSummaryJson(),
      'remoteSessionId': 'demo',
      'canonicalSessionId': current,
    });
  }

  Future<void> openNative(WidgetTester tester, {String origin = 'cli'}) async {
    final target = nativeDetail(origin: origin);
    await tester.pumpWidget(chat(initial: target, sessions: [target]));
    BridgeEventBus.forDevice(client.device.id).disconnect();
    await tester.pump();
    client.checks.single.complete(target);
    await tester.pumpAndSettle();
  }

  for (final original in [nativeOldKey, nativePairedKey]) {
    final paired = original == nativePairedKey;
    testWidgets('native-upgrade ${paired ? 'paired' : '+85'} draft follows a verified alias', (
      tester,
    ) async {
      await upgrade();
      if (paired) {
        // The new app can also pair for the first time with an old Studio.
        client = _Fixture('device-A', client.device.copyWith(legacyDrafts: false));
      }
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(original, 'original draft');
      client.aliasReply = (id) async => nativeDetail(alias: id);
      await openNative(tester);
      expect(find.byType(TextField), findsOneWidget);
      expect(prefs.get(original), 'original draft');
      expect(find.text('original draft'), findsNothing);
      expect(find.byKey(recover), findsOneWidget);
      await tester.tap(find.byKey(recover));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(confirm));
      await tester.pumpAndSettle();
      expect(find.text('original draft'), findsOneWidget);
      expect(prefs.get(nativeCurrentKey), isNull);
      expect(ChatDraft(prefs, client.device, nativeDetail().sendTarget).text, 'original draft');
      expect(prefs.get(original), isNull);
      expect(client.aliasCalls, [nativeOldId, nativeOldId]);
      expect(client.sent, isEmpty);
      await tester.pumpWidget(const SizedBox());
    });
  }

  for (final conflict in ['ambiguous', 'project', 'origin', 'read-only', 'canonical', 'native']) {
    testWidgets('native-upgrade rejects a mismatched alias ($conflict)', (tester) async {
      await upgrade();
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(nativeOldKey, 'held back');
      client.aliasReply = (id) async {
        if (conflict == 'ambiguous') {
          throw const SessionRequestException(409, BridgeFailure.transport);
        }
        return AgentSession.fromJson({
          ...nativeDetail(
            alias: id,
            origin: conflict == 'origin' ? 'desktop' : 'cli',
            dir: conflict == 'project' ? '/other/app' : '/work/app',
            level: conflict == 'read-only' ? 'view' : 'chat',
          ).toSummaryJson(),
          'remoteSessionId': conflict == 'native' ? 'other' : 'demo',
          'canonicalSessionId': conflict == 'canonical' ? 'another-thread' : 'agy_~cli~demo',
        });
      };
      await openNative(tester);
      expect(client.aliasCalls, [nativeOldId]);
      expect(find.byKey(recover), findsNothing);
      expect(find.text('held back'), findsNothing);
      expect(prefs.get(nativeOldKey), 'held back');
      expect(prefs.get(nativeCurrentKey), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('native-upgrade rechecks a desktop alias when confirming recovery', (tester) async {
    await upgrade();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(nativePairedKey, 'held back');
    client.aliasReply = (id) async => nativeDetail(alias: id, origin: 'desktop');
    await openNative(tester, origin: 'desktop');
    await tester.tap(find.byKey(recover));
    await tester.pumpAndSettle();
    client.aliasReply = (id) async => throw const SessionAccessDenied();
    await tester.tap(find.byKey(confirm));
    await tester.pumpAndSettle();
    expect(client.aliasCalls, [nativeOldId, nativeOldId]);
    expect(find.byKey(recover), findsNothing);
    expect(find.text('held back'), findsNothing);
    expect(prefs.get(nativePairedKey), 'held back');
    expect(client.sent, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('native-upgrade does not block typing or replace a new draft', (tester) async {
    await upgrade();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(nativeOldKey, 'old');
    final answer = Completer<AgentSession>();
    client.aliasReply = (_) => answer.future;
    await openNative(tester);
    expect(client.aliasCalls, [nativeOldId]);
    await tester.enterText(find.byType(TextField), 'new');
    await tester.pump(const Duration(milliseconds: 600));
    answer.complete(nativeDetail(alias: nativeOldId));
    await tester.pumpAndSettle();
    expect(find.text('new'), findsOneWidget);
    expect(find.byKey(recover), findsNothing);
    expect(prefs.get(nativeOldKey), 'old');
    expect(prefs.get(nativeCurrentKey), isNull);
    expect(ChatDraft(prefs, client.device, nativeDetail().sendTarget).text, 'new');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('native-upgrade never searches another pairing or stale unbound key', (tester) async {
    await upgrade();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(nativeOldKey, 'old');
    await prefs.setString(nativePairedKey, 'paired');
    client = _Fixture('device-B', client.device.copyWith(clientDeviceId: 'device-B'));
    await openNative(tester);
    expect(client.aliasCalls, isEmpty);
    expect(find.byKey(recover), findsNothing);
    expect(prefs.get(nativeOldKey), 'old');
    expect(prefs.get(nativePairedKey), 'paired');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('native-upgrade merged identities prefer the paired draft', (
    tester,
  ) async {
    await upgrade();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(nativeOldKey, 'legacy pending');
    await prefs.setString(nativePairedKey, 'paired pending');
    AgentSession merged(String id) => AgentSession.fromJson({
      ...nativeDetail(alias: id).toSummaryJson(),
      'remoteSessionId': 'demo',
      'canonicalSessionId': 'bridge-key',
    });
    final current = merged('bridge-key');
    client.aliasReply = (id) async => merged(id);
    await tester.pumpWidget(chat(initial: current, sessions: [current]));
    BridgeEventBus.forDevice(client.device.id).disconnect();
    await tester.pump();
    client.checks.single.complete(current);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(recover));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(confirm));
    await tester.pumpAndSettle();
    expect(find.text('paired pending'), findsOneWidget);
    expect(prefs.get(nativePairedKey), isNull);
    expect(prefs.get(nativeOldKey), 'legacy pending');
    expect(ChatDraft(prefs, client.device, current.sendTarget).text, 'paired pending');
    expect(prefs.get('meshdesk_draft_md1:fixture-chat:bridge-key:pair:device-A'), isNull);
    expect(client.sent, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  for (final mode in ['typing', 'release', 'permission', 'timeout']) {
    testWidgets('native-upgrade delayed confirmation while $mode', (
      tester,
    ) async {
      await upgrade();
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(nativePairedKey, 'keep this one');
      client.aliasReply = (id) async => nativeDetail(alias: id);
      await openNative(tester);
      await tester.tap(find.byKey(recover));
      await tester.pumpAndSettle();
      final result = Completer<AgentSession>();
      client.aliasReply = (_) => result.future;
      await tester.tap(find.byKey(confirm));
      await tester.pumpAndSettle();
      expect(client.aliasCalls.length, 2);
      if (mode == 'typing') {
        await tester.enterText(find.byType(TextField), 'typed meanwhile');
      }
      if (mode == 'release') SessionStreamManager.release(client.device.id);
      if (mode == 'timeout') {
        result.completeError(TimeoutException('offline'));
      } else {
        result.complete(
          nativeDetail(
            alias: nativeOldId,
            level: mode == 'permission' ? 'view' : 'chat',
          ),
        );
      }
      await tester.pumpAndSettle();
      expect(prefs.get(nativePairedKey), 'keep this one');
      expect(find.text('keep this one'), findsNothing);
      if (mode == 'typing') {
        expect(find.text('typed meanwhile'), findsOneWidget);
      }
      expect(client.sent, isEmpty);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('+85 draft stays private until confirmation and migrates only the matched key', (
    tester,
  ) async {
    await openUpgrade(tester);
    expect(find.text('old draft'), findsNothing);
    await tester.tap(find.byKey(recover));
    await tester.pumpAndSettle();
    expect(find.text('old draft'), findsNothing);
    Navigator.pop(tester.element(find.byKey(confirm)), false);
    await tester.pumpAndSettle();
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.get(legacyKey), 'old draft');
    expect(prefs.get(pairedKey), isNull);
    await tester.tap(find.byKey(recover));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(confirm));
    await tester.pumpAndSettle();
    expect(find.text('old draft'), findsOneWidget);
    expect(prefs.get(pairedKey), isNull);
    expect(ChatDraft(prefs, client.device, row('A').sendTarget).text, 'old draft');
    expect(prefs.get(legacyKey), isNull);
    expect(prefs.get('meshdesk_draft_md1:other:A'), 'other host');
    expect(prefs.get('meshdesk_draft_md1:fixture-chat:B'), 'other session');
    expect(client.sent, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('+91 paired draft takes priority but needs manual recovery', (tester) async {
    await openUpgrade(tester, hasNewer: true);
    expect(find.text('new draft'), findsNothing);
    expect(find.byKey(recover), findsOneWidget);
    await tester.tap(find.byKey(recover));
    await tester.pumpAndSettle();
    expect(find.text('new draft'), findsNothing);
    await tester.tap(find.byKey(confirm));
    await tester.pumpAndSettle();
    expect(find.text('new draft'), findsOneWidget);
    expect(find.byKey(recover), findsNothing);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.get(legacyKey), 'old draft');
    expect(prefs.get(pairedKey), isNull);
    expect(client.sent, isEmpty);
    await tester.pumpWidget(const SizedBox());
    await openComposer(tester, row('A', level: 'control'));
    expect(find.text('new draft'), findsOneWidget);
    await tester.tap(find.byKey(const Key('chat-send')));
    await tester.pump();
    expect(client.targets.single, row('A').sendTarget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('an open recovery dialog cannot restore after the pairing is released', (tester) async {
    await openUpgrade(tester);
    await tester.tap(find.byKey(recover));
    await tester.pumpAndSettle();
    SessionStreamManager.release(client.device.id);
    await tester.tap(find.byKey(confirm));
    await tester.pumpAndSettle();
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.get(legacyKey), 'old draft');
    expect(prefs.get(pairedKey), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  test('ambiguous host IDs, changed credentials or a re-pair lose legacy access', () async {
    final ambiguous = await upgrade(duplicates: true);
    expect(ambiguous.devices, hasLength(2));
    expect(ambiguous.devices.any((d) => d.legacyDrafts), isFalse);
    final repo = await upgrade();
    final previous = repo.devices.single;
    expect(previous.legacyDrafts, isTrue);
    expect(previous.copyWith(sharedKey: 'different').legacyDrafts, isFalse);
    expect(previous.copyWith(clientDeviceId: 'different').legacyDrafts, isFalse);
    await repo.addOrUpdateFromParsed(
      ParsedLink(mode: previous.mode, endpoint: previous.endpoint, suggestedName: 'Studio'),
      clientDeviceId: 'device-B',
      sharedKey: 'replacement',
    );
    await repo.load();
    expect(repo.devices.single.id, previous.id);
    expect(repo.devices.single.legacyDrafts, isFalse);
  });

  testWidgets('re-pairing the same host does not carry drafts across credentials', (tester) async {
    Future<void> open() async {
      await tester.pumpWidget(chat());
      await tester.pump();
      client.checks.last.complete(row('A'));
      await tester.pump();
    }

    await open();
    final previousVoiceTarget = VoiceService.instance.target;
    expect(previousVoiceTarget, isNotNull);
    await tester.enterText(find.byType(TextField), 'device A draft');
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    await open();
    expect(find.text('device A draft'), findsOneWidget);
    SessionStreamManager.release(client.device.id);
    await tester.pump();
    expect(find.byType(TextField), findsNothing);
    expect(VoiceService.instance.target, isNull);
    await tester.pumpWidget(const SizedBox());
    BridgeEventBus.release(client.device.id);
    client = _Fixture('device-B');
    await open();
    expect(VoiceService.instance.target, isNotNull);
    expect(VoiceService.instance.target, isNot(previousVoiceTarget));
    expect(find.text('device A draft'), findsNothing);
    expect(find.byType(TextField), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  Future<void> settleRoute(WidgetTester tester, {required bool streaming}) async {
    if (!streaming) {
      await tester.pumpAndSettle();
      return;
    }
    // The active stream continues to animate while routes change.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
  }

  Future<void> openAbove(WidgetTester tester, AgentSession next, {bool streaming = false}) async {
    final navigation = Navigator.of(tester.element(find.byType(TextField)));
    unawaited(
      navigation.push<void>(
        MaterialPageRoute<void>(
          builder: (_) => ChatScreen(client: client, session: next, allSessions: [next]),
        ),
      ),
    );
    await tester.pump();
    BridgeEventBus.forDevice(client.device.id).disconnect();
    expect(client.calls.last, next.id);
    client.checks.last.complete(next);
    await settleRoute(tester, streaming: streaming);
    expect(find.byType(TextField), findsOneWidget);
  }

  Future<void> backBelow(WidgetTester tester, {bool streaming = false}) async {
    Navigator.pop(tester.element(find.byType(TextField)));
    await settleRoute(tester, streaming: streaming);
    expect(find.byType(TextField), findsOneWidget);
  }

  AgentSession canonical(String id, {String dir = '/work/app', String access = 'chat'}) =>
      AgentSession.fromJson({
        ...row(id, dir: dir, level: access).toSummaryJson(),
        'canonicalSessionId': 'canonical-A',
      });

  String editor(WidgetTester tester) =>
      tester.widget<TextField>(find.byType(TextField)).controller!.text;

  Future<void> tapSend(WidgetTester tester) async {
    await tester.pump();
    await tester.tap(find.byKey(const Key('chat-send')));
    await tester.pump();
  }

  for (final kind in ['same', 'differentId', 'project', 'origin', 'provider', 'canonical']) {
    testWidgets('returning through B isolates the original conversation and draft: $kind', (
      tester,
    ) async {
      final prefs = await SharedPreferences.getInstance();
      final root = row('A', body: 'original history');
      final top = AgentSession.fromJson({
        ...row(
          kind == 'differentId' ? 'C' : 'A',
          dir: kind == 'project' ? '/work/moved' : '/work/app',
          origin: kind == 'origin' ? 'cli' : 'desktop',
          provider: kind == 'provider' ? 'codex' : 'antigravity',
        ).toSummaryJson(),
        if (kind == 'canonical') 'canonicalSessionId': 'another-thread',
        'messages': [
          {'role': 'assistant', 'id': 'top', 'content': 'top history'},
        ],
      });
      ChatDraft saved(AgentSession s) => ChatDraft(prefs, client.device, s.sendTarget);
      await openComposer(tester, root);
      await tester.enterText(find.byType(TextField), 'bottom unsent');
      await openAbove(tester, row('B', body: 'another chat'));
      await openAbove(tester, top);
      await backBelow(tester);
      await backBelow(tester);
      final history = tester
          .widgetList<ChatBubble>(find.byType(ChatBubble))
          .map((b) => b.message.content)
          .toList();
      expect(editor(tester), 'bottom unsent');
      expect(saved(root).text, 'bottom unsent');
      if (kind == 'same' || kind == 'differentId') {
        expect(history, [kind == 'same' ? 'top history' : 'original history']);
        expect(mgr.activeVisibleSessionId, 'A');
        await tapSend(tester);
      } else {
        expect(history, isEmpty);
        expect(client.calls, ['A', 'B', 'A', 'A']);
        expect(mgr.activeVisibleSessionId, isNull);
        await tapSend(tester);
        expect(client.sent, isEmpty);
        expect(mgr.stateOf('A').queue, isEmpty);
        expect(saved(root).text, 'bottom unsent');
        expect(saved(top).text, isEmpty);
        client.checks.last.complete(top);
        await tester.pumpAndSettle();
        expect(find.byType(TextField), findsNothing);
        expect(find.byType(ChatBubble), findsNothing);
        expect(mgr.stateOf('A').messages.single.content, 'top history');
        await tester.tap(find.byKey(const Key('chat-retry')));
        await tester.pump();
        client.checks.last.complete(root);
        await tester.pumpAndSettle();
        expect(editor(tester), 'bottom unsent');
        expect(mgr.activeVisibleSessionId, 'A');
        await tapSend(tester);
      }
      expect(client.sent, ['bottom unsent']);
      expect(client.targets.single, root.sendTarget);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('older permission lookup and retry cannot replace a running successor', (
    tester,
  ) async {
    final root = row('A', body: 'original history');
    final successor = row('A', dir: '/work/other', run: 'next', mine: true);
    final prefs = await SharedPreferences.getInstance();
    await openComposer(tester, root);
    await tester.enterText(find.byType(TextField), 'keep this local');
    final navigation = Navigator.of(tester.element(find.byType(TextField)));
    final bus = BridgeEventBus.forDevice(client.device.id);
    bus.emitForTest(const BridgeHubEvent(type: 'project_access_changed'));
    await tester.pump();
    final late = client.checks.last;
    expect(late.isCompleted, isFalse);
    unawaited(
      navigation.push<void>(
        MaterialPageRoute<void>(
          builder: (_) => ChatScreen(client: client, session: successor, allSessions: [successor]),
        ),
      ),
    );
    await tester.pump();
    bus.disconnect();
    client.checks.last.complete(successor);
    await settleRoute(tester, streaming: true);
    final live = client.streams.single;
    final state = mgr.stateOf('A');
    final epoch = state.recoveryEpoch;
    expect(live.hasListener, isTrue);
    late.complete(root);
    await tester.pump();
    expect(state.recoveryEpoch, epoch);
    expect(live.hasListener, isTrue);
    expect(editor(tester), isEmpty);
    navigation.pop();
    await settleRoute(tester, streaming: true);
    expect(client.checks.last.isCompleted, isFalse);
    client.checks.last.complete(successor);
    await tester.pump();
    expect(find.byType(ChatBubble), findsNothing);
    expect(find.byType(TextField), findsNothing);
    expect(ChatDraft(prefs, client.device, root.sendTarget).text, 'keep this local');
    expect(ChatDraft(prefs, client.device, successor.sendTarget).text, isEmpty);
    expect(state.recoveryEpoch, epoch);
    expect(live.hasListener, isTrue);
    expect(client.cancelled, isEmpty);
    expect(client.sent, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  for (final mode in ['no conflict', 'conflict', 'conflict and double tap']) {
    testWidgets('send requires a rendered version of the draft: $mode', (tester) async {
      final root = canonical('A', access: 'control');
      final prefs = await SharedPreferences.getInstance();
      await openComposer(tester, root);
      await tester.enterText(find.byType(TextField), 'my current text');
      await tester.pump();
      if (mode != 'no conflict') {
        final alias = ChatDraft(prefs, client.device, canonical('Alias').sendTarget)
          ..edit('unseen edit', restrictToChat: true);
        expect(await alias.save(), isTrue);
      }
      final send = find.byKey(const Key('chat-send'));
      await tester.tap(send);
      if (mode == 'conflict and double tap') await tester.tap(send);
      await tester.pump();
      if (mode == 'no conflict') {
        expect(client.sent, ['my current text']);
      } else {
        expect(client.sent, isEmpty);
        expect(mgr.stateOf('A').queue, isEmpty);
        expect(editor(tester), 'unseen edit');
        expect(ChatDraft(prefs, client.device, root.sendTarget).hasAlternate, isTrue);
        await tapSend(tester);
        expect(client.sent, ['unseen edit']);
        expect(client.targets.single, canonical('Alias').sendTarget);
      }
      await tester.pumpWidget(const SizedBox());
    });
  }

  for (final mode in ['clean', 'openStream', 'keepEditing', 'clear', 'nextQueued', 'stackedAlias']) {
    testWidgets('late rejection restores only an untouched composer: $mode', (tester) async {
      client = _Fixture('device-A', client.device.copyWith(sharedKey: 'test-pairing'));
      final prefs = await SharedPreferences.getInstance();
      final root = canonical('A', access: 'control');
      ChatDraft saved() => ChatDraft(prefs, client.device, root.sendTarget);
      await openComposer(tester, root);
      await tester.enterText(find.byType(TextField), 'initial turn');
      await tapSend(tester);
      client.streams.single.add(const BridgeStreamEvent(type: 'status', runId: 'r1'));
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'old pending turn');
      await tapSend(tester);
      expect(client.streams, hasLength(2));
      final untouched = mode == 'clean' || mode == 'openStream';
      if (mode == 'stackedAlias') {
        await openAbove(tester, canonical('alias'), streaming: true);
      }
      if (!untouched) {
        await tester.enterText(find.byType(TextField), 'new user text');
        if (mode == 'clear') await tester.enterText(find.byType(TextField), '');
        if (mode == 'nextQueued') await tapSend(tester);
      }
      await tester.pump(const Duration(milliseconds: 500));
      final reply = client.streams.last;
      expect(reply.hasListener, isTrue);
      reply.add(const BridgeStreamEvent(type: 'error', text: 'rejected by fixture'));
      if (mode != 'openStream') unawaited(reply.close());
      await tester.pump();
      // The await-for cancellation can finish outside the simulated clock.
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(reply.hasListener, isFalse);
      if (mode == 'stackedAlias') await backBelow(tester, streaming: true);
      final expected = switch (mode) {
        'clean' || 'openStream' => 'old pending turn',
        'clear' || 'nextQueued' => '',
        _ => 'new user text',
      };
      expect(editor(tester), expected);
      expect(saved().text, expected);
      expect(saved().hasAlternate, !untouched);
      expect(
        mgr.stateOf('A').queue.map((q) => q.rawText),
        mode == 'nextQueued' ? ['new user text'] : isEmpty,
      );
      if (!untouched) {
        await tester.tap(find.byKey(const Key('switch_draft_copy')));
        await tester.pump();
        expect(editor(tester), 'old pending turn');
        expect(saved().chatOnly, isTrue);
        expect(saved().hasAlternate, expected.isNotEmpty);
      }
      expect(client.sent, ['initial turn', 'old pending turn']);
      await tester.pumpWidget(const SizedBox());
    });
  }

  Future<void> startPendingTurn(WidgetTester tester, AgentSession root, {bool httpReply = false}) async {
    client = _Fixture('device-A', client.device.copyWith(sharedKey: base64.encode(List.filled(32, 2))));
    await openComposer(tester, root);
    await tester.enterText(find.byType(TextField), 'first turn');
    await tapSend(tester);
    client.streams.single.add(const BridgeStreamEvent(type: 'status', runId: 'r1'));
    await tester.pump();
    client.forwardPrompt = httpReply;
    await tester.enterText(find.byType(TextField), 'pending text');
    await tapSend(tester);
    await tester.pump();
  }

  Future<void> finishReceipt(WidgetTester tester) async {
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(client.sent, ['first turn', 'pending text']);
  }

  const copy = Key('switch_draft_copy');
  for (final mode in ['editing', 'saved', 'cleared', 'otherProject', 'returned']) {
    testWidgets('an alias keeps its local editor on a late rejection: $mode', (tester) async {
      final root = canonical('A', access: 'control');
      final top = canonical('Alias', dir: mode == 'otherProject' ? '/other' : '/work/app');
      final prefs = await SharedPreferences.getInstance();
      ChatDraft saved(AgentSession s) => ChatDraft(prefs, client.device, s.sendTarget);
      await startPendingTurn(tester, root);
      final reply = client.streams.last;
      await openAbove(tester, top, streaming: true);
      await tester.enterText(find.byType(TextField), 'my edit');
      if (mode == 'saved' || mode == 'cleared') {
        await tester.pump(const Duration(milliseconds: 500));
      }
      if (mode == 'cleared') await tester.enterText(find.byType(TextField), '');
      if (mode == 'returned') await backBelow(tester, streaming: true);
      final expected = mode == 'cleared' ? '' : 'my edit';
      expect(editor(tester), expected);
      reply.add(const BridgeStreamEvent(type: 'error', text: 'fixture rejected'));
      unawaited(reply.close());
      await finishReceipt(tester);
      expect(editor(tester), expected);
      expect(saved(top).text, expected);
      expect(find.byKey(copy), mode == 'otherProject' ? findsNothing : findsOneWidget);
      if (mode == 'otherProject') expect(saved(top).hasAlternate, isFalse);
      if (mode != 'returned') await backBelow(tester, streaming: true);
      expect(editor(tester), mode == 'otherProject' ? '' : expected);
      expect(saved(root).hasAlternate, isTrue);
      await tester.tap(find.byKey(copy));
      await tester.pump();
      expect(editor(tester), 'pending text');
      expect(saved(root).chatOnly, isTrue);
      await tester.pumpWidget(const SizedBox());
    });
  }

  for (final mode in ['editing', 'saved', 'empty', 'sameId', 'twoAliases', 'otherProject']) {
    testWidgets('a late HTTP refusal updates the front composer before its first tap: $mode', (
      tester,
    ) async {
      final root = canonical('A', access: 'control');
      final top = mode == 'sameId'
          ? root
          : canonical('Alias', dir: mode == 'otherProject' ? '/other' : '/work/app');
      final prefs = await SharedPreferences.getInstance();
      ChatDraft saved(AgentSession s) => ChatDraft(prefs, client.device, s.sendTarget);
      final reply = Completer<http.Response>();
      final calls = <String>[];
      addTearDown(() => DirectBridgeClient.resetConnectionPool(client.device.id));
      await http.runWithClient(() async {
        await startPendingTurn(tester, root, httpReply: true);
        if (mode == 'twoAliases') await openAbove(tester, canonical('B'), streaming: true);
        await openAbove(tester, top, streaming: true);
        final input = mode == 'empty' ? '' : 'foreground';
        if (input.isNotEmpty) await tester.enterText(find.byType(TextField), input);
        if (mode != 'editing') await tester.pump(const Duration(milliseconds: 500));
        reply.complete(http.Response('{}', 409));
        await tester.pump();
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump();
        await tester.pump(Duration(milliseconds: mode == 'editing' ? 100 : 2000));
        await tester.pump();
        expect(client.httpReply?.httpStatus, 409);
        expect(client.sent, ['first turn', 'pending text']);
        expect(saved(root).hasAlternate, isTrue);
        expect(editor(tester), input);
        expect(find.byKey(copy), mode == 'otherProject' ? findsNothing : findsOneWidget);
        expect(find.byType(SnackBar), findsNothing);
        if (input.isEmpty) {
          await tester.tap(find.byKey(copy));
          await tester.pump();
          expect(editor(tester), 'pending text');
          expect(saved(top).chatOnly, isTrue);
        } else {
          client.forwardPrompt = false;
          final send = find.byKey(const Key('chat-send')).hitTestable();
          expect(send, findsOneWidget);
          await tester.tap(send);
          await tester.pump();
          expect(client.sent, ['first turn', 'pending text', input]);
          expect(client.targets.last, top.sendTarget);
          expect(editor(tester), isEmpty);
          expect(saved(root).hasAlternate, isTrue);
        }
        expect(calls, ['POST /api/v1/sessions/A/messages']);
        await tester.pumpWidget(const SizedBox());
      }, () => MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/api/v1/events') {
          return http.Response('', 200);
        }
        calls.add('${request.method} ${request.url.path}');
        return reply.future;
      }));
    });
  }

  for (final merge in [false, true]) {
    testWidgets('a durable receipt replaces only its own local stop notice, merge=$merge', (tester) async {
      final live = row('A', provider: 'codex', mine: true);
      mgr.syncDetails(live);
      await mgr.sendPrompt(client: client, session: live, rawText: 'question');
      final stream = client.streams.single;
      stream.add(const BridgeStreamEvent(type: 'status', runId: 'r1'));
      await tester.pump();
      expect(await mgr.stop('A', client: client, expectedRunId: 'r1'), isTrue);
      stream.add(const BridgeStreamEvent(type: 'error', runId: 'r1', outcome: 'cancelled', text: 'local stop'));
      await stream.close();
      await tester.pump();
      final st = mgr.stateOf('A');
      expect(st.messages.where(st.isStopNotice), hasLength(1));
      ChatMessage persisted(String id, String run, String role) => ChatMessage.fromJson({
        'id': id, 'role': role, 'content': role == 'user' ? 'question' : 'stored stop',
        'runId': run, if (role == 'assistant') 'outcome': 'cancelled',
      });
      void refresh(List<ChatMessage> rows) {
        if (merge) {
          mgr.mergeTailHistory('A', rows, const [], totalMessages: rows.length);
        } else {
          mgr.seedHistory('A', rows, const []);
        }
      }
      final old = [persisted('old-u', 'r0', 'user'), persisted('old-a', 'r0', 'assistant'),
        persisted('new-u', 'r1', 'user')];
      refresh(old);
      expect(st.messages.where(st.isStopNotice), hasLength(1));
      refresh([...old, persisted('new-a', 'r1', 'assistant')]);
      expect(st.messages.where(st.isStopNotice), isEmpty);
      expect(st.messages.map((m) => m.id), ['old-u', 'old-a', 'new-u', 'new-a']);
    });
  }

  for (final change in ['copy', 'primary', 'restriction']) {
    testWidgets('same-frame copy merge requires unchanged text and rights: $change', (tester) async {
      final root = canonical('A', access: 'control');
      final prefs = await SharedPreferences.getInstance();
      await openComposer(tester, root);
      await tester.enterText(find.byType(TextField), 'reviewed');
      await tester.pump(const Duration(milliseconds: 500));
      final other = ChatDraft(prefs, client.device, root.sendTarget)
        ..edit(change == 'primary' ? 'replacement' : 'reviewed', restrictToChat: change == 'restriction')
        ..keepCopy('late refusal');
      expect(await other.save(), isTrue);
      final send = find.byKey(const Key('chat-send'));
      await tester.tap(send);
      await tester.tap(send);
      await tester.pump();
      expect(client.sent, change == 'copy' ? ['reviewed'] : isEmpty);
      expect(mgr.stateOf('A').queue, isEmpty);
      expect(find.byKey(copy), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  }

  Future<void> startPolicyCheck(WidgetTester tester) async {
    BridgeEventBus.forDevice(client.device.id).emitForTest(
      const BridgeHubEvent(type: 'project_access_changed'),
    );
    await tester.pump();
    expect(client.checks.last.isCompleted, isFalse);
  }

  for (final mode in [
    'baseline', 'beforeUpload', 'imageOnly', 'caption', 'laterEdit', 'alias', 'otherProject',
    'reopen', 'auth403', 'active403', 'denied', 'readOnly', 'unpaired',
  ]) {
    testWidgets('restore only the original image and caption after a refused POST: $mode', (
      tester,
    ) async {
      client = _Fixture('device-A', client.device.copyWith(sharedKey: base64.encode(List.filled(32, 2))));
      final root = canonical('A', access: 'control');
      final reply = Completer<http.Response>();
      final calls = <String>[];
      final prefs = await SharedPreferences.getInstance();
      final caption = mode == 'imageOnly' ? '' : 'check this image';
      final status = mode.endsWith('403') ? 403 : 409;
      addTearDown(() => DirectBridgeClient.resetConnectionPool(client.device.id));
      await http.runWithClient(() async {
        await openComposer(tester, root);
        await attachImage(tester);
        if (caption.isNotEmpty) await tester.enterText(find.byType(TextField), caption);
        client.forwardPrompt = true;
        client.uploading = Completer<String>();
        await tapSend(tester);
        expect(client.uploads, [root.sendTarget]);
        void completeUpload() => client.uploading!.complete('/work/app/fixture.png');
        if (mode != 'beforeUpload') {
          completeUpload();
          await tester.pump();
          expect(calls, ['POST /api/v1/sessions/A/messages']);
          expect(client.sent.single, contains('/work/app/fixture.png'));
        }
        if (mode != 'baseline' && mode != 'active403') {
          await startPolicyCheck(tester);
          if (mode == 'denied') {
            client.checks.last.completeError(const SessionAccessDenied());
          } else if (mode == 'unpaired') {
            SessionStreamManager.release(client.device.id);
          } else {
            client.checks.last.complete(mode == 'readOnly' ? canonical('A', access: 'view') : root);
          }
          await settleRoute(tester, streaming: true);
          if (mode == 'beforeUpload') completeUpload();
          if (mode == 'alias' || mode == 'otherProject') {
            final other = canonical('B', dir: mode == 'alias' ? '/work/app' : '/else');
            await openAbove(tester, other, streaming: true);
          }
          if (mode == 'laterEdit') await tester.enterText(find.byType(TextField), 'new text');
          if (mode == 'reopen') await tester.pumpWidget(const SizedBox());
        }
        reply.complete(http.Response('{}', status));
        await tester.pump();
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await settleRoute(tester, streaming: true);
        final q = mgr.stateOf('A').queue;
        expect(calls, hasLength(mode == 'beforeUpload' ? 0 : 1));
        expect(client.uploads, hasLength(1));
        expect(find.text('fixture.png'), findsNothing);
        if (mode == 'baseline' || mode == 'beforeUpload') {
          expect(q.single.interrupted, isTrue);
          expect(q.single.image?.name, 'fixture.png');
          expect(q.single.rawText, caption);
          expect(find.byKey(copy), findsNothing);
        } else if (status == 403 || const {'denied', 'readOnly', 'unpaired'}.contains(mode)) {
          expect(q, isEmpty);
          expect(find.byKey(copy), findsNothing);
          await tester.pumpWidget(const SizedBox());
          await openComposer(tester, root);
          expect(find.byKey(copy), findsNothing);
          expect(find.text('fixture.png'), findsNothing);
          expect(editor(tester), isEmpty);
        } else {
          expect(q, isEmpty);
          expect(client.httpReply?.httpStatus, 409);
          if (mode == 'otherProject') {
            expect(find.byKey(copy), findsNothing);
            await backBelow(tester);
          } else if (mode == 'reopen') {
            await openComposer(tester, root);
          }
          expect(editor(tester), mode == 'laterEdit' ? 'new text' : '');
          expect(find.byKey(copy), findsOneWidget);
          await tester.tap(find.byKey(copy));
          await tester.pump();
          expect(editor(tester), caption);
          expect(find.text('fixture.png'), findsOneWidget);
          expect(client.sent, hasLength(1));
          expect(client.uploads, hasLength(1));
          final saved = ChatDraft(prefs, client.device, root.sendTarget);
          expect(saved.hasAlternate, mode == 'laterEdit');
          if (caption.isNotEmpty) expect(saved.chatOnly, isTrue);
          if (mode == 'laterEdit') {
            saved.switchAlternate();
            expect(saved.text, 'new text');
          }
          if (mode == 'reopen') {
            await tester.pumpWidget(const SizedBox());
            await openComposer(tester, root);
            expect(find.text('fixture.png'), findsNothing);
            await tester.tap(find.byKey(copy));
            await tester.pump();
            expect(find.text('fixture.png'), findsOneWidget);
            expect(editor(tester), caption);
            expect(client.sent, hasLength(1));
          }
          // Even a pure image on a control route must not regain write access.
          if (mode == 'imageOnly' || mode == 'caption') {
            client.forwardPrompt = false;
            await tapSend(tester);
            expect(client.uploads.last, canonical('A').sendTarget);
            expect(client.targets.last, canonical('A').sendTarget);
            expect(client.sent, hasLength(2));
            expect(client.sent.last, client.sent.first);
          }
        }
        await tester.pumpWidget(const SizedBox());
      }, () => MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/api/v1/events') {
          return http.Response('', 200);
        }
        calls.add('${request.method} ${request.url.path}');
        return reply.future;
      }));
    });
  }

  group('image draft lifecycle', () {
    final root = canonical('A', access: 'control');
    final other = row('B', level: 'control');

    for (final mode in [
      'same', 'pending', 'chat', 'denied', 'readOnly', 'moved', 'cancel', 'changed',
      'exitPending', 'unpair', 'regrant', 'pendingDeny', 'pendingView', 'timeout',
    ]) {
      testWidgets('picker across policy refresh: $mode', (tester) async {
        await openComposer(tester, root);
        await tester.enterText(find.byType(TextField), 'caption');
        await tester.pump(const Duration(milliseconds: 500));
        final picker = Completer<bool>();
        await attachImage(tester, picker: picker);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        await startPolicyCheck(tester);
        final check = client.checks.last;
        if (mode == 'denied' || mode == 'regrant') {
          check.completeError(const SessionAccessDenied());
        } else if (mode == 'readOnly') {
          check.complete(canonical('A', access: 'view'));
        } else if (mode == 'moved') {
          check.complete(canonical('A', dir: '/else'));
        } else if (!mode.startsWith('pending') && mode != 'exitPending' && mode != 'timeout') {
          check.complete(mode == 'chat' ? canonical('A') : root);
        }
        if (check.isCompleted) await tester.pumpAndSettle();
        if (mode == 'changed') await tester.enterText(find.byType(TextField), 'new caption');
        if (mode == 'unpair') SessionStreamManager.release(client.device.id);
        if (mode == 'regrant') {
          await startPolicyCheck(tester);
          client.checks.last.complete(root);
          await tester.pumpAndSettle();
        }
        picker.complete(mode != 'cancel');
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        if (!check.isCompleted) {
          expect(find.text('fixture.png'), findsNothing);
          expect(find.byKey(copy), findsNothing);
          if (mode == 'exitPending') await tester.pumpWidget(const SizedBox());
          if (mode == 'pendingDeny') {
            check.completeError(const SessionAccessDenied());
          } else if (mode == 'pendingView') {
            check.complete(canonical('A', access: 'view'));
          } else if (mode == 'timeout') {
            check.completeError(TimeoutException('fixture timeout'));
          } else {
            check.complete(root);
          }
        }
        await tester.pumpAndSettle();
        expect(client.uploads, isEmpty);
        expect(client.sent, isEmpty);
        if (const {'same', 'pending', 'chat'}.contains(mode)) {
          expect(find.text('fixture.png'), findsOneWidget);
          expect(editor(tester), 'caption');
          expect(find.byKey(copy), findsNothing);
          client.uploading = Completer<String>()..complete('/work/app/fixture.png');
          await tapSend(tester);
          final target = (mode == 'chat' ? canonical('A') : root).sendTarget;
          expect(client.uploads.single, target);
          expect(client.targets.single, target);
        } else if (const {'exitPending', 'changed', 'timeout'}.contains(mode)) {
          if (mode == 'timeout') await tester.pumpWidget(const SizedBox());
          if (mode != 'changed') await openComposer(tester, root);
          if (mode == 'changed') expect(editor(tester), 'new caption');
          expect(find.text('fixture.png'), findsNothing);
          await tester.tap(find.byKey(copy));
          await tester.pump();
          expect(find.text('fixture.png'), findsOneWidget);
          expect(editor(tester), 'caption');
          expect(client.sent, isEmpty);
        } else {
          expect(find.text('fixture.png'), findsNothing);
          await tester.pumpWidget(const SizedBox());
          await openComposer(tester, root);
          expect(find.byKey(copy), findsNothing);
          expect(find.text('fixture.png'), findsNothing);
        }
        await tester.pumpWidget(const SizedBox());
      });
    }

    Future<void> upload(WidgetTester tester, String caption) async {
      await openComposer(tester, root);
      await attachImage(tester);
      if (caption.isNotEmpty) await tester.enterText(find.byType(TextField), caption);
      client.uploading = Completer<String>()..complete('/work/app/fixture.png');
      await tapSend(tester);
      expect(client.sent, hasLength(1));
      await startPolicyCheck(tester);
      client.checks.last.complete(root);
      await settleRoute(tester, streaming: true);
    }

    Future<void> refuse(WidgetTester tester) async {
      final first = client.streams.single;
      first.add(const BridgeStreamEvent(type: 'error', httpStatus: 409));
      unawaited(first.close());
      await settleRoute(tester, streaming: true);
    }

    Future<void> recover(WidgetTester tester, String caption, {
      String name = 'fixture.png',
      int sends = 1,
    }) async {
      expect(find.text(name), findsNothing);
      expect(find.byKey(copy), findsOneWidget);
      await tester.tap(find.byKey(copy));
      await tester.pump();
      expect(find.text(name), findsOneWidget);
      expect(editor(tester), caption);
      expect(mgr.stateOf('A').queue, isEmpty);
      expect(client.uploads, hasLength(sends));
      expect(client.sent, hasLength(sends));
    }

    Future<void> remove(WidgetTester tester) async {
      await tester.tap(find.byIcon(Icons.close_rounded).last);
      await tester.pump();
    }

    for (final mode in [
      'direct', 'waitPolicy', 'exitPending', 'exitTimeout', 'cancel', 'denied', 'readOnly',
      'otherProject', 'drawerBack', 'drawerClose', 'drawerPolicy', 'drawerImageOnly',
      'drawerEdit', 'drawerRevoke', 'drawerUnpair',
    ]) {
      testWidgets('recovered attachment on leaving the editor: $mode', (tester) async {
        final caption = mode == 'drawerImageOnly' ? '' : 'caption';
        await upload(tester, caption);
        await refuse(tester);
        if (mode.startsWith('drawer')) {
          await tester.pumpWidget(const SizedBox());
          await tester.pumpWidget(chat(initial: root, sessions: [root, other]));
          BridgeEventBus.forDevice(client.device.id).disconnect();
          await tester.pump();
          expect(find.byKey(copy), findsNothing);
          client.checks.last.complete(root);
          await tester.pumpAndSettle();
        }
        await recover(tester, caption);
        if (mode == 'cancel') await remove(tester);
        if (mode == 'otherProject') {
          await openAbove(tester, canonical('Alias', dir: '/else'));
          expect(find.byKey(copy), findsNothing);
          expect(find.text('fixture.png'), findsNothing);
          expect(editor(tester), isEmpty);
          await backBelow(tester);
        }
        if (mode.startsWith('drawer')) {
          if (mode == 'drawerEdit') await tester.enterText(find.byType(TextField), 'edited A');
          await switchTo(tester, 'A', other);
          expect(find.byKey(copy), findsNothing);
          expect(find.text('fixture.png'), findsNothing);
          expect(editor(tester), isEmpty);
          if (mode == 'drawerBack') {
            await switchTo(tester, 'B', root);
            expect(find.text('fixture.png'), findsOneWidget);
          } else if (mode == 'drawerRevoke') {
            mgr.syncDetails(canonical('Alias', access: 'view'));
          } else if (mode == 'drawerUnpair') {
            SessionStreamManager.release(client.device.id);
          } else if (mode == 'drawerEdit') {
            await tester.enterText(find.byType(TextField), 'unrelated B');
          }
        }
        if (const {'waitPolicy', 'exitPending', 'exitTimeout', 'denied', 'readOnly', 'drawerPolicy'}
            .contains(mode)) {
          await startPolicyCheck(tester);
          expect(find.text('fixture.png'), findsNothing);
          expect(find.byKey(copy), findsNothing);
          if (mode == 'denied') {
            client.checks.last.completeError(const SessionAccessDenied());
          } else if (mode == 'exitTimeout') {
            client.checks.last.completeError(TimeoutException('fixture timeout'));
          } else if (mode == 'readOnly') {
            client.checks.last.complete(canonical('A', access: 'view'));
          } else if (mode != 'exitPending') {
            client.checks.last.complete(mode == 'drawerPolicy' ? other : root);
          }
          await settleRoute(tester, streaming: true);
        }
        await tester.pumpWidget(const SizedBox());
        if (mode == 'exitPending') {
          client.checks.last.complete(root);
          await tester.pump();
        }
        await openComposer(tester, root);
        expect(find.text('fixture.png'), findsNothing);
        if (const {'denied', 'cancel', 'readOnly', 'drawerRevoke', 'drawerUnpair'}.contains(mode)) {
          expect(find.byKey(copy), findsNothing);
        } else {
          await recover(tester, mode == 'drawerEdit' ? 'edited A' : caption);
        }
        expect(client.uploads, hasLength(1));
        expect(client.sent, hasLength(1));
        await tester.pumpWidget(const SizedBox());
      });
    }

    for (final mode in [
      'aliasHandoff', 'sameHandoff', 'otherProject', 'rotate', 'release', 'cancelNew',
      'retainBoth', 'newDeny',
    ]) {
      testWidgets('overlapping photos and captions: $mode', (tester) async {
        final alias = canonical('Alias', dir: mode == 'otherProject' ? '/else' : '/work/app');
        await upload(tester, 'first caption');
        final handoff = const {'aliasHandoff', 'sameHandoff', 'otherProject'}.contains(mode);
        if (handoff) await openAbove(tester, mode == 'sameHandoff' ? root : alias);
        if (const {'cancelNew', 'retainBoth', 'newDeny'}.contains(mode)) {
          await attachImage(tester, name: 'second.png');
        }
        await tester.enterText(find.byType(TextField), 'second caption');
        await refuse(tester);
        expect(editor(tester), 'second caption');
        expect(find.text('fixture.png'), findsNothing);
        final original = client;
        if (mode == 'rotate' || mode == 'release') {
          await tester.pumpWidget(const SizedBox());
          if (mode == 'release') {
            SessionStreamManager.release(client.device.id);
          } else {
            client = _Fixture('device-A', client.device.copyWith(sharedKey: base64.encode(List.filled(32, 3))));
          }
          await openComposer(tester, root);
          expect(find.byKey(copy), findsNothing);
          expect(find.text('fixture.png'), findsNothing);
          if (mode == 'rotate') {
            expect(editor(tester), isEmpty);
            expect(client.sent, isEmpty);
            expect(client.uploads, isEmpty);
          }
        } else if (handoff) {
          if (mode == 'otherProject') {
            expect(find.byKey(copy), findsNothing);
            await backBelow(tester);
          }
          await recover(tester, 'first caption');
          if (mode != 'otherProject') {
            await backBelow(tester);
            await recover(tester, 'first caption');
          }
        } else {
          expect(find.text('second.png'), findsOneWidget);
          expect(find.byKey(copy), findsNothing);
          if (mode == 'newDeny') {
            await startPolicyCheck(tester);
            client.checks.last.completeError(const SessionAccessDenied());
            await settleRoute(tester, streaming: true);
            await tester.pumpWidget(const SizedBox());
            await openComposer(tester, root);
            expect(find.byKey(copy), findsNothing);
            expect(find.text('fixture.png'), findsNothing);
            expect(find.text('second.png'), findsNothing);
          } else if (mode == 'cancelNew') {
            await remove(tester);
            await recover(tester, 'first caption');
            final prefs = await SharedPreferences.getInstance();
            final draft = ChatDraft(prefs, client.device, root.sendTarget);
            expect(draft.hasAlternate, isTrue);
            draft.switchAlternate();
            expect(draft.text, 'second caption');
          } else {
            await tester.pumpWidget(const SizedBox());
            await openComposer(tester, root);
            await recover(tester, 'first caption');
            await remove(tester);
            await recover(tester, 'second caption', name: 'second.png');
          }
        }
        expect(original.uploads, hasLength(1));
        expect(original.sent, hasLength(1));
        await tester.pumpWidget(const SizedBox());
      });
    }

    Future<void> reopen(WidgetTester tester, AgentSession session) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 500));
      await openComposer(tester, session);
    }

    DraftCopy? pendingPhoto() => mgr.imageDraft(root, ChatDraft.keyFor(client.device, root.sendTarget));

    for (final change in ['project', 'origin', 'provider', 'canonical']) {
      testWidgets('a reused public ID with another $change cannot claim a photo', (tester) async {
        await upload(tester, 'original');
        await refuse(tester);
        await reopen(tester, AgentSession.fromJson({
          ...row(
            root.id,
            dir: change == 'project' ? '/else/app' : '/work/app',
            origin: change == 'origin' ? 'cli' : 'desktop',
            provider: change == 'provider' ? 'codex' : 'antigravity',
            level: 'control',
          ).toSummaryJson(),
          'canonicalSessionId': change == 'canonical' ? 'canonical-B' : 'canonical-A',
        }));
        expect(find.byKey(copy), findsNothing);
        expect(find.text('fixture.png'), findsNothing);
        expect(editor(tester), isEmpty);
        await tester.enterText(find.byType(TextField), 'other');
        await reopen(tester, root);
        await recover(tester, 'original');
        expect(pendingPhoto(), isNull);
        await tester.pumpWidget(const SizedBox());
      });
    }

    for (final mode in [
      'repeat', 'alias', 'aliasEdit', 'sameEdit', 'twoImages', 'staleDenial', 'aliasRevoked',
    ]) {
      testWidgets('a claimed photo has a single editor: $mode', (tester) async {
        final alias = canonical('Alias', access: 'control');
        await upload(tester, 'original');
        await refuse(tester);
        await recover(tester, 'original');
        if (mode == 'repeat') {
          for (final page in [root, alias, root]) {
            await reopen(tester, page);
            await recover(tester, 'original');
          }
        } else if (mode == 'staleDenial') {
          await startPolicyCheck(tester);
          final stale = client.checks.last;
          await startPolicyCheck(tester);
          client.checks.last.complete(root);
          await settleRoute(tester, streaming: true);
          stale.completeError(const SessionAccessDenied());
          await settleRoute(tester, streaming: true);
        } else if (mode == 'aliasRevoked') {
          mgr.syncDetails(canonical('Alias', access: 'view'));
          await tester.pumpAndSettle();
          expect(find.text('fixture.png'), findsNothing);
        } else {
          await openAbove(tester, mode == 'sameEdit' ? root : alias);
          expect(find.byKey(copy), findsNothing);
          expect(find.text('fixture.png'), findsNothing);
          if (mode == 'twoImages') await attachImage(tester, name: 'second.png');
          if (mode != 'alias') await tester.enterText(find.byType(TextField), 'other');
          await backBelow(tester);
        }
        await reopen(tester, root);
        if (mode == 'aliasRevoked') {
          expect(find.byKey(copy), findsNothing);
        } else {
          // The upper page closes first, returning its own caption with its photo.
          if (mode == 'twoImages') {
            await recover(tester, 'other', name: 'second.png');
            await remove(tester);
          }
          await recover(tester, 'original');
        }
        expect(pendingPhoto(), isNull);
        expect(client.sent, hasLength(1));
        expect(client.uploads, hasLength(1));
        await tester.pumpWidget(const SizedBox());
      });
    }

    for (final mode in [
      'accepted', 'late409', 'closed', 'forbidden', 'active409', 'timeout', 'newEdit', 'revoked',
    ]) {
      testWidgets('manual photo retry keeps at most one edited copy: $mode', (tester) async {
        await upload(tester, 'original');
        await refuse(tester);
        await recover(tester, 'original');
        await tester.enterText(find.byType(TextField), 'edited');
        await tapSend(tester);
        expect(client.sent.last, contains('edited'));
        expect(client.targets.last, canonical('A').sendTarget);
        expect(client.uploads.last, canonical('A').sendTarget);
        final retry = client.streams.last;
        if (mode != 'active409') {
          await startPolicyCheck(tester);
          if (mode == 'revoked') {
            client.checks.last.completeError(const SessionAccessDenied());
          } else {
            client.checks.last.complete(root);
          }
          await settleRoute(tester, streaming: true);
        }
        if (mode == 'newEdit') await tester.enterText(find.byType(TextField), 'later');
        if (mode == 'closed') await tester.pumpWidget(const SizedBox());
        if (mode == 'accepted') {
          retry.add(const BridgeStreamEvent(type: 'done', runId: 'accepted'));
        } else if (mode == 'timeout') {
          await tester.pump(const Duration(seconds: 67));
        } else {
          retry.add(BridgeStreamEvent(type: 'error', httpStatus: mode == 'forbidden' ? 403 : 409));
        }
        unawaited(retry.close());
        await settleRoute(tester, streaming: true);
        if (mode == 'newEdit') expect(editor(tester), 'later');
        await reopen(tester, root);
        final queue = mgr.stateOf(root.id).queue;
        if (mode == 'active409') {
          expect(queue.single.image?.name, 'fixture.png');
          expect(queue.single.rawText, 'edited');
          expect(queue.single.interrupted, isTrue);
        } else {
          expect(queue, isEmpty);
        }
        if (const {'late409', 'closed', 'timeout', 'newEdit'}.contains(mode)) {
          await recover(tester, 'edited', sends: 2);
        } else {
          expect(find.text('fixture.png'), findsNothing);
          expect(find.byKey(copy), findsNothing);
        }
        expect(pendingPhoto(), isNull);
        expect(client.sent, hasLength(2));
        expect(client.uploads, hasLength(2));
        await tester.pumpWidget(const SizedBox());
      });
    }
  });

  for (final mode in [
    'firstSecond', 'secondFirst', 'accepted', 'deadline', 'secondDenied',
    'otherProject', 'alias', 'samePublic', 'localQueue', 'queueAck',
  ]) {
    testWidgets('overlapping first receipts preserve exactly their own drafts: $mode', (tester) async {
      final root = canonical('A', access: 'control');
      final alias = canonical('Alias', dir: mode == 'otherProject' ? '/else' : '/work/app');
      final prefs = await SharedPreferences.getInstance();
      final queued = mode == 'localQueue' || mode == 'queueAck';
      await openComposer(tester, root);
      Future<void> send(String text) async {
        await tester.enterText(find.byType(TextField), text);
        await tapSend(tester);
      }
      Future<void> recheck() async {
        await startPolicyCheck(tester);
        client.checks.last.complete(root);
        await settleRoute(tester, streaming: true);
      }
      void finish(StreamController<BridgeStreamEvent> stream, {int status = 409}) {
        stream.add(status == 200
            ? const BridgeStreamEvent(type: 'status', runId: 'firstOk')
            : BridgeStreamEvent(type: 'error', httpStatus: status));
        unawaited(stream.close());
      }

      await send('one');
      final first = client.streams.single;
      if (!queued) await recheck();
      await send('two');
      final second = client.streams.last;
      final st = mgr.stateOf('A');
      if (queued) expect(st.queue.single.rawText, 'two');
      await recheck();
      if (const {'alias', 'otherProject', 'samePublic'}.contains(mode)) {
        await openAbove(tester, mode == 'samePublic' ? root : alias, streaming: true);
      }
      await tester.enterText(find.byType(TextField), 'background');
      await tester.pump(const Duration(milliseconds: 500));
      await tester.enterText(find.byType(TextField), 'new edit');
      final expected = {'new edit'};
      if (mode == 'secondFirst') finish(second);
      if (mode == 'deadline') await tester.pump(const Duration(seconds: 66));
      final accepted = mode == 'accepted' || mode == 'queueAck';
      finish(first, status: accepted ? 200 : 409);
      if (!accepted) expected.add('one');
      if (!queued) {
        if (mode != 'secondFirst') finish(second, status: mode == 'secondDenied' ? 403 : 409);
        if (mode != 'secondDenied') expected.add('two');
      }
      await settleRoute(tester, streaming: true);
      expect(editor(tester), 'new edit');
      if (mode == 'otherProject') {
        expect(find.byKey(copy), findsNothing);
        await backBelow(tester, streaming: true);
        expected.remove('new edit');
      }
      final texts = <String>{};
      for (int i = 0; i < 5; i++) {
        final text = editor(tester);
        if (text.isNotEmpty && !texts.add(text)) break;
        if (text == 'one' || text == 'two') {
          expect(ChatDraft(prefs, client.device, root.sendTarget).chatOnly, isTrue);
        }
        if (find.byKey(copy).evaluate().isEmpty) break;
        await tester.tap(find.byKey(copy));
        await tester.pump();
      }
      expect(client.sent, queued ? ['one'] : ['one', 'two']);
      expect(st.queue.map((item) => item.rawText), queued ? ['two'] : isEmpty);
      expect(texts, expected);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('out-of-order photo replies cannot swap images or move across pairings', (tester) async {
    final root = canonical('A', access: 'control');
    final alias = canonical('B');
    final other = canonical('C', dir: '/other');
    final key = ChatDraft.keyFor(client.device, root.sendTarget);
    final rotated = ChatDraft.keyFor(client.device.copyWith(sharedKey: 'replacement'), root.sendTarget);
    final photos = [
      for (int i = 1; i <= 2; i++) PickedImage(name: 'same.png', bytes: Uint8List.fromList([i])),
    ];
    mgr.syncDetails(root);
    mgr.syncDetails(alias);
    mgr.syncDetails(other);
    for (final photo in photos) {
      client.uploading = Completer<String>()..complete('/work/app/same.png');
      await mgr.enqueueOrSend(client: client, session: root, rawText: 'same caption', image: photo);
      mgr.pauseSession(root.id);
      mgr.syncDetails(root);
    }
    expect(client.streams, hasLength(2));
    client.streams.last.add(const BridgeStreamEvent(type: 'error', httpStatus: 409));
    await tester.pump();
    final second = mgr.imageDraft(alias, key)!;
    expect(second.image, same(photos.last));
    expect(mgr.imageDraft(root, rotated), isNull);
    expect(mgr.imageDraft(other, key), isNull);
    expect(mgr.takeRecoveryDrafts(root, key), isEmpty);
    await tester.pump(const Duration(seconds: 66));
    final first = mgr.imageDraft(root, key)!;
    expect(first.image, same(photos.first));
    expect(mgr.imageDraft(alias, key, consume: second), isNull);
    expect(mgr.imageDraft(alias, key, consume: first), same(first));
    expect(mgr.imageDraft(root, key, consume: first), isNull);
    expect(mgr.imageDraft(root, key), same(second));
    mgr.forgetDraftReceipts(alias);
    expect(mgr.imageDraft(root, key, consume: second), isNull);
    expect(mgr.stateOf(root.id).queue, isEmpty);
    expect(client.sent, hasLength(2));
  });

  for (final mode in [
    'beforeApproval', 'same', 'newEdit', 'chatOnly', 'recheckTwice', 'covered',
    'denied', 'readOnly', 'unpaired', 'http401', 'http403', 'http503',
  ]) {
    testWidgets('first POST settlement across a permission refresh: $mode', (tester) async {
      client = _Fixture('device-A', client.device.copyWith(sharedKey: base64.encode(List.filled(32, 2))));
      final root = canonical('A', access: 'control');
      final prefs = await SharedPreferences.getInstance();
      ChatDraft saved() => ChatDraft(prefs, client.device, root.sendTarget);
      final reply = Completer<http.Response>();
      final calls = <String>[];
      final status = mode.startsWith('http') ? int.parse(mode.substring(4)) : 409;
      addTearDown(() => DirectBridgeClient.resetConnectionPool(client.device.id));
      await http.runWithClient(() async {
        await openComposer(tester, root);
        client.forwardPrompt = true;
        await tester.enterText(find.byType(TextField), 'first request');
        await tapSend(tester);
        await tester.pump();
        expect(calls, ['POST /api/v1/sessions/A/messages']);
        expect(editor(tester), isEmpty);
        Future<void> respond() async {
          reply.complete(http.Response('{}', status));
          await tester.pump();
          await tester.runAsync(() => Future<void>.delayed(Duration.zero));
          await tester.pump(const Duration(milliseconds: 600));
          await tester.pump();
        }

        await startPolicyCheck(tester);
        if (mode == 'beforeApproval') {
          await respond();
          expect(find.byKey(copy), findsNothing);
          expect(saved().hasAlternate, isFalse);
        }
        if (mode == 'recheckTwice') {
          final obsolete = client.checks.last;
          await startPolicyCheck(tester);
          obsolete.complete(root);
          await tester.pump();
          expect(find.byType(TextField), findsNothing);
        }
        if (mode == 'denied') {
          client.checks.last.completeError(const SessionAccessDenied());
        } else if (mode == 'unpaired') {
          SessionStreamManager.release(client.device.id);
        } else if (mode == 'readOnly') {
          client.checks.last.complete(canonical('A', access: 'view'));
        } else {
          client.checks.last.complete(mode == 'chatOnly' ? canonical('A') : root);
        }
        await settleRoute(tester, streaming: true);
        if (mode == 'newEdit') await tester.enterText(find.byType(TextField), 'later draft');
        if (mode == 'covered') await openAbove(tester, row('B', dir: '/other'));
        if (!reply.isCompleted) await respond();
        if (mode == 'covered') {
          expect(editor(tester), isEmpty);
          expect(find.byKey(copy), findsNothing);
          await backBelow(tester);
        }
        expect(mgr.stateOf('A').queue, isEmpty);
        expect(saved().text, mode == 'newEdit' ? 'later draft' : '');
        if (const {'denied', 'readOnly', 'unpaired', 'http401', 'http403'}.contains(mode)) {
          expect(saved().hasAlternate, isFalse);
          await tester.pumpWidget(const SizedBox());
          await openComposer(tester, root);
          expect(find.byKey(copy), findsNothing);
          expect(editor(tester), isEmpty);
        } else {
          expect(client.httpReply?.httpStatus, status);
          expect(editor(tester), mode == 'newEdit' ? 'later draft' : '');
          expect(find.byKey(copy), findsOneWidget);
          await tester.tap(find.byKey(copy));
          await tester.pump();
          expect(editor(tester), 'first request');
          expect(saved().chatOnly, isTrue);
          expect(saved().hasAlternate, mode == 'newEdit');
        }
        expect(calls, hasLength(1));
        expect(client.sent, ['first request']);
        await tester.pumpWidget(const SizedBox());
      }, () => MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/api/v1/events') {
          return http.Response('', 200);
        }
        calls.add('${request.method} ${request.url.path}');
        return reply.future;
      }));
    });
  }

  for (final kind in ['queued', 'status', 'failed', 'transport_lost', 'timeout', 'closed', 'revoked']) {
    testWidgets('a detached first receipt cannot affect a successor: $kind', (tester) async {
      final root = canonical('A', access: 'control');
      final moved = canonical('A', dir: '/other', access: 'control');
      final prefs = await SharedPreferences.getInstance();
      ChatDraft saved(AgentSession s) => ChatDraft(prefs, client.device, s.sendTarget);
      await openComposer(tester, root);
      await tester.enterText(find.byType(TextField), 'old request');
      await tapSend(tester);
      final first = client.streams.single;
      await openAbove(tester, moved, streaming: true);
      await tester.enterText(find.byType(TextField), 'other request');
      await tapSend(tester);
      final successor = client.streams.last;
      successor.add(const BridgeStreamEvent(type: 'status', runId: 'other-run'));
      await tester.pump();
      if (kind == 'revoked') mgr.forgetDraftReceipts(canonical('Alias'));
      if (kind == 'timeout') {
        await tester.pump(const Duration(seconds: 66));
      } else if (kind == 'closed') {
        unawaited(first.close());
      } else {
        first.add(kind == 'failed'
            ? const BridgeStreamEvent(type: 'error', runId: 'old-run', outcome: 'failed')
            : BridgeStreamEvent(type: kind == 'revoked' ? 'error' : kind));
      }
      await tester.pump();
      expect(first.hasListener, isFalse);
      expect(successor.hasListener, isTrue);
      expect(mgr.stateOf('A').liveRunId, 'other-run');
      expect(saved(moved).hasAlternate, isFalse);
      expect(saved(root).hasAlternate, isFalse);
      expect(find.byKey(copy), findsNothing);
      expect(mgr.stateOf('A').queue, isEmpty);
      await backBelow(tester, streaming: true);
      client.checks.last.complete(root);
      await settleRoute(tester, streaming: true);
      final unknown = const {'transport_lost', 'timeout', 'closed'}.contains(kind);
      expect(find.byKey(copy), unknown ? findsOneWidget : findsNothing);
      if (unknown) {
        await tester.tap(find.byKey(copy));
        await tester.pump();
        expect(editor(tester), 'old request');
        expect(saved(root).chatOnly, isTrue);
      }
      expect(client.sent, ['old request', 'other request']);
      await tester.pumpWidget(const SizedBox());
    });
  }

  for (final mode in [
    'baseline', 'recheck', 'recheckWithNewText', 'moved', 'movedAfterReturn',
    'whileChecking', 'denied', 'deniedAfterReply', 'readOnly', 'unpaired',
    'http401', 'http403', 'http503',
  ]) {
    testWidgets('only the verified composer can recover a late HTTP refusal: $mode', (tester) async {
      final root = canonical('A', access: 'control');
      final moved = canonical('A', dir: '/work/moved', access: 'control');
      final prefs = await SharedPreferences.getInstance();
      ChatDraft saved(AgentSession s) => ChatDraft(prefs, client.device, s.sendTarget);
      final calls = <String>[];
      final reply = Completer<http.Response>();
      final status = mode.startsWith('http') ? int.parse(mode.substring(4)) : 409;
      addTearDown(() => DirectBridgeClient.resetConnectionPool(client.device.id));
      await http.runWithClient(() async {
        await startPendingTurn(tester, root, httpReply: true);
        expect(calls, ['POST /api/v1/sessions/A/messages']);
        Future<void> returnToOriginal() async {
          await backBelow(tester, streaming: true);
          client.checks.last.complete(root);
          await settleRoute(tester, streaming: true);
        }
        if (mode.startsWith('moved')) {
          await openAbove(tester, moved, streaming: true);
          if (mode == 'movedAfterReturn') await returnToOriginal();
        } else if (mode == 'unpaired') {
          SessionStreamManager.release(client.device.id);
          await tester.pump();
        } else if (mode != 'baseline') {
          await startPolicyCheck(tester);
          if (mode == 'denied') {
            client.checks.last.completeError(const SessionAccessDenied());
          } else if (mode == 'readOnly') {
            client.checks.last.complete(canonical('A', access: 'view'));
          } else if (mode != 'whileChecking' && mode != 'deniedAfterReply') {
            client.checks.last.complete(root);
          }
          await settleRoute(tester, streaming: true);
          if (mode == 'recheckWithNewText') await tester.enterText(find.byType(TextField), 'new text');
        }

        reply.complete(http.Response('{}', status));
        await finishReceipt(tester);
        expect(client.httpReply?.type, 'error');
        expect(client.httpReply?.httpStatus, status);
        expect(calls, hasLength(1));
        expect(saved(moved).text, isEmpty);
        expect(saved(moved).hasAlternate, isFalse);
        if (mode == 'moved' || mode == 'whileChecking' || mode == 'deniedAfterReply') {
          expect(saved(root).hasAlternate, isFalse);
          expect(find.byKey(copy), findsNothing);
          if (mode == 'moved') {
            expect(editor(tester), isEmpty);
            await returnToOriginal();
          } else {
            if (mode == 'deniedAfterReply') {
              client.checks.last.completeError(const SessionAccessDenied());
            } else {
              client.checks.last.complete(root);
            }
            await settleRoute(tester, streaming: true);
          }
        }
        if (mode.startsWith('denied') || mode == 'readOnly' || mode == 'unpaired' ||
            mode.startsWith('http')) {
          expect(saved(root).text, isEmpty);
          expect(saved(root).hasAlternate, isFalse);
          await tester.pumpWidget(const SizedBox());
          await openComposer(tester, root);
          expect(find.byKey(copy), findsNothing);
          expect(editor(tester), isEmpty);
        } else if (mode == 'baseline') {
          expect(editor(tester), 'pending text');
          expect(saved(root).hasAlternate, isFalse);
        } else {
          final expected = mode == 'recheckWithNewText' ? 'new text' : '';
          expect(editor(tester), expected);
          expect(saved(root).text, expected);
          expect(saved(root).hasAlternate, isTrue);
          expect(mgr.stateOf('A').queue, isEmpty);
          await tester.tap(find.byKey(copy));
          await tester.pump();
          expect(editor(tester), 'pending text');
          expect(saved(root).chatOnly, isTrue);
          expect(saved(root).hasAlternate, expected.isNotEmpty);
        }
        expect(calls, hasLength(1));
        await tester.pumpWidget(const SizedBox());
      }, () => MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/api/v1/events') {
          return http.Response('', 200);
        }
        calls.add('${request.method} ${request.url.path}');
        return reply.future;
      }));
    });
  }

  for (final kind in ['error', 'queued', 'status', 'failed', 'transport_lost']) {
    testWidgets('rechecked dispatch handles a late stream event exactly once: $kind', (tester) async {
      final root = canonical('A', access: 'control');
      await startPendingTurn(tester, root);
      final reply = client.streams.last;
      await startPolicyCheck(tester);
      client.checks.last.complete(root);
      await settleRoute(tester, streaming: true);
      reply.add(kind == 'failed'
          ? const BridgeStreamEvent(type: 'error', runId: 'r2', outcome: 'failed')
          : BridgeStreamEvent(type: kind));
      unawaited(reply.close());
      await finishReceipt(tester);
      expect(mgr.stateOf('A').queue, isEmpty);
      expect(editor(tester), isEmpty);
      expect(find.byKey(copy), kind == 'error' ? findsOneWidget : findsNothing);
      await tester.pumpWidget(const SizedBox());
    });
  }

  for (final mode in ['backgroundOnly', 'backgroundConflict', 'imageConflict']) {
    testWidgets('background draft reconciliation preserves the original attachment: $mode', (
      tester,
    ) async {
      final prefs = await SharedPreferences.getInstance();
      final root = canonical('A', access: 'control');
      ChatDraft saved() => ChatDraft(prefs, client.device, root.sendTarget);
      await openComposer(tester, root);
      if (mode == 'imageConflict') await attachImage(tester);
      await tester.enterText(find.byType(TextField), 'my unsaved words');
      final conflict = mode != 'backgroundOnly';
      if (conflict) {
        final alias = saved()..edit('alias text', restrictToChat: true);
        expect(await alias.save(), isTrue);
      }
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      final expected = conflict ? 'alias text' : 'my unsaved words';
      expect(editor(tester), expected);
      expect(saved().text, expected);
      expect(saved().hasAlternate, conflict);
      expect(
        find.byKey(const Key('restore_draft_image')),
        mode == 'imageConflict' ? findsOneWidget : findsNothing,
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      BridgeEventBus.forDevice(client.device.id).disconnect();
      await tester.pump();
      if (!client.checks.last.isCompleted) client.checks.last.complete(root);
      await tester.pump();
      expect(editor(tester), expected);
      expect(client.sent, isEmpty);
      expect(client.uploads, isEmpty);
      await tester.pumpWidget(const SizedBox());
    });
  }

  for (final relation in ['same', 'alias', 'otherProject']) {
    for (final operation in ['update', 'clear']) {
      testWidgets('draft stacked $relation $operation', (tester) async {
        final root = canonical('A');
        final above = canonical(
          relation == 'alias' ? 'Alias' : 'A',
          dir: relation == 'otherProject' ? '/work/other' : '/work/app',
        );
        final prefs = await SharedPreferences.getInstance();
        String read(AgentSession s) => ChatDraft(prefs, client.device, s.sendTarget).text;
        await openComposer(tester, root);
        await tester.enterText(find.byType(TextField), 'first window');
        await tester.pump(const Duration(milliseconds: 500));
        expect(read(root), 'first window');
        await openAbove(tester, above);
        expect(
          find.text('first window'),
          relation == 'otherProject' ? findsNothing : findsOneWidget,
        );
        await tester.enterText(find.byType(TextField), 'second window');
        await tester.pump(const Duration(milliseconds: 500));
        if (operation == 'clear') {
          await tester.enterText(find.byType(TextField), '');
          await tester.pump(const Duration(milliseconds: 500));
        }
        final saved = operation == 'clear' ? '' : 'second window';
        expect(read(above), saved);
        await backBelow(tester);
        final before = tester.widget<TextField>(find.byType(TextField)).controller!.text;
        expect(before, relation == 'otherProject' ? 'first window' : saved);
        await tester.enterText(find.byType(TextField), 'latest edit after return');
        await tester.pump(const Duration(milliseconds: 600));
        expect(read(root), 'latest edit after return');
        await tester.pumpWidget(const SizedBox());
        await openComposer(tester, root);
        final reopened = tester.widget<TextField>(find.byType(TextField)).controller!.text;

        expect(client.sent, isEmpty);
        await tester.pumpWidget(const SizedBox());
        if (relation == 'otherProject') expect(read(above), saved);
        expect(reopened, 'latest edit after return');
      });
    }
  }

  for (final mode in ['newerText', 'cleared', 'otherProject']) {
    testWidgets('draft old route dispose $mode', (tester) async {
      final root = canonical('A');
      final above = canonical('Alias', dir: mode == 'otherProject' ? '/work/other' : '/work/app');
      final prefs = await SharedPreferences.getInstance();
      String read(AgentSession s) => ChatDraft(prefs, client.device, s.sendTarget).text;
      await openComposer(tester, root);
      await tester.enterText(find.byType(TextField), 'seed');
      await tester.pump(const Duration(milliseconds: 500));
      await openAbove(tester, above);
      final saved = mode == 'cleared' ? '' : 'newest value';
      await tester.enterText(find.byType(TextField), saved);
      await tester.pump(const Duration(milliseconds: 500));
      await backBelow(tester);
      await tester.pumpWidget(const SizedBox());
      expect(read(above), saved);
      expect(read(root), mode == 'otherProject' ? 'seed' : saved);
      expect(client.sent, isEmpty);
    });
  }

  for (final transition in [
    'chat-control',
    'control-chat-control',
    'chat-view-control',
    'chat-other',
    'chat-denied',
    'chat-clear-control',
  ]) {
    testWidgets('draft active policy $transition', (tester) async {
      final first = canonical('A', access: transition.startsWith('control') ? 'control' : 'chat');
      final prefs = await SharedPreferences.getInstance();
      final bus = BridgeEventBus.forDevice(client.device.id);
      await openComposer(tester, first);
      await tester.enterText(find.byType(TextField), 'private before policy');
      await tester.pump(const Duration(milliseconds: 100));
      for (final level in transition.split('-').skip(1)) {
        if (level == 'clear') continue;
        final calls = client.calls.length;
        bus.emitForTest(const BridgeHubEvent(type: 'project_access_changed'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(client.calls.length, calls + 1);
        expect(find.byType(TextField), findsNothing);
        if (level == 'denied') {
          client.checks.last.completeError(const SessionAccessDenied());
        } else {
          client.checks.last.complete(
            canonical(
              'A',
              access: level == 'other' ? 'control' : level,
              dir: level == 'other' ? '/work/other' : '/work/app',
            ),
          );
        }
        await tester.pumpAndSettle();
        if (level == 'view' || level == 'other' || level == 'denied') {
          expect(find.byType(TextField), findsNothing);
          expect(find.text('private before policy'), findsNothing);
        }
        expect(client.sent, isEmpty);
      }
      if (transition.endsWith('control')) {
        expect(find.text('private before policy'), findsOneWidget);
        final clear = transition == 'chat-clear-control';
        if (clear) await tester.enterText(find.byType(TextField), '');
        await tester.enterText(
          find.byType(TextField),
          clear ? 'fresh control text' : 'private before policy edited',
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('chat-send')));
        await tester.pump();
        expect(
          client.targets.single,
          canonical('A', access: clear ? 'control' : 'chat').sendTarget,
        );
        expect(ChatDraft(prefs, client.device, first.sendTarget).text, isEmpty);
      } else {
        await tester.pumpWidget(const SizedBox());
        final other = canonical('A', access: 'control', dir: '/work/other');
        await openComposer(tester, other);
        expect(find.text('private before policy'), findsNothing);
        await tester.pumpWidget(const SizedBox());
        await openComposer(tester, first);
        expect(find.text('private before policy'), findsOneWidget);
        expect(client.sent, isEmpty);
      }
      await tester.pumpWidget(const SizedBox());
    });
  }

  for (final mode in ['newer', 'policy', 'confirmChat', 'ignore']) {
    testWidgets('draft legacy paired $mode', (tester) async {
      await upgrade(hasNewer: true);
      final prefs = await SharedPreferences.getInstance();
      final current = row('A', dir: '/work/new', level: 'control');
      final slot = ChatDraft(prefs, client.device, current.sendTarget);
      if (mode == 'ignore') {
        slot.edit('saved scoped', restrictToChat: true);
        expect(await slot.save(), isTrue);
      }
      await openComposer(tester, current);
      expect(find.text('new draft'), findsNothing);
      expect(find.text('old draft'), findsNothing);
      if (mode == 'ignore') {
        expect(find.byKey(recover), findsNothing);
        expect(find.text('saved scoped'), findsOneWidget);
      } else {
        await tester.tap(find.byKey(recover));
        await tester.pumpAndSettle();
        expect(find.textContaining('/work/new'), findsWidgets);
        if (mode == 'newer') {
          slot.edit('updated elsewhere', restrictToChat: true);
          expect(await slot.save(), isTrue);
        }
        if (mode == 'policy') {
          BridgeEventBus.forDevice(client.device.id)
              .emitForTest(const BridgeHubEvent(type: 'project_access_changed'));
          await tester.pump();
          client.checks.last.complete(row('A', dir: '/work/new', level: 'view'));
          await tester.pumpAndSettle();
        }
        await tester.tap(find.byKey(confirm));
        await tester.pumpAndSettle();
        expect(client.sent, isEmpty);
        if (mode == 'confirmChat') {
          expect(find.text('new draft'), findsOneWidget);
          expect(prefs.get(pairedKey), isNull);
          await tester.tap(find.byKey(const Key('chat-send')));
          await tester.pump();
          expect(client.targets.single, row('A', dir: '/work/new').sendTarget);
        } else {
          expect(find.text('new draft'), findsNothing);
          expect(prefs.get(pairedKey), 'new draft');
          expect(
            ChatDraft(prefs, client.device, current.sendTarget).text,
            mode == 'newer' ? 'updated elsewhere' : '',
          );
        }
      }
      expect(prefs.get(legacyKey), 'old draft');
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('draft switches before both debounces, respecting the lower permission', (
    tester,
  ) async {
    final root = canonical('A', access: 'control');
    final above = canonical('Alias');
    final prefs = await SharedPreferences.getInstance();
    await openComposer(tester, root);
    await tester.enterText(find.byType(TextField), 'first window');
    await openAbove(tester, above);
    expect(find.text('first window'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'newer window');
    await backBelow(tester);
    expect(find.text('newer window'), findsOneWidget);
    expect(ChatDraft(prefs, client.device, root.sendTarget).chatOnly, isTrue);
    await tester.tap(find.byKey(const Key('chat-send')));
    await tester.pump();
    expect(client.targets.single, above.sendTarget);
    expect(client.sent.single, 'newer window');
    await tester.pumpWidget(const SizedBox());
  });

  for (final event in ['timer', 'close', 'send']) {
    testWidgets('draft concurrent edit during $event keeps both versions for explicit review', (
      tester,
    ) async {
      const alternate = Key('switch_draft_copy');
      final root = canonical('A', access: 'control');
      final prefs = await SharedPreferences.getInstance();
      ChatDraft read(AgentSession s) => ChatDraft(prefs, client.device, s.sendTarget);
      await openComposer(tester, root);
      await tester.enterText(find.byType(TextField), 'unsaved input');
      await tester.pump();
      final external = read(canonical('Alias'))..edit('saved elsewhere', restrictToChat: true);
      expect(await external.save(), isTrue);
      if (event == 'send') {
        await tester.tap(find.byKey(const Key('chat-send')));
        await tester.pump();
      } else if (event == 'timer') {
        await tester.pump(const Duration(milliseconds: 500));
      }
      if (event != 'close') {
        expect(find.text('saved elsewhere'), findsOneWidget);
        expect(find.byKey(alternate), findsOneWidget);
      }
      await tester.pumpWidget(const SizedBox());
      expect(read(root).text, 'saved elsewhere');
      expect(read(root).hasAlternate, isTrue);
      expect(read(canonical('A', dir: '/other')).hasAlternate, isFalse);
      final rotated = client.device.copyWith(sharedKey: 'new test pairing');
      expect(ChatDraft(prefs, rotated, root.sendTarget).hasAlternate, isFalse);
      await openComposer(tester, root);
      expect(find.text('saved elsewhere'), findsOneWidget);
      await tester.tap(find.byKey(alternate));
      await tester.pumpAndSettle();
      expect(find.text('unsaved input'), findsOneWidget);
      expect(read(root).text, 'unsaved input');
      expect(read(root).chatOnly, isTrue);
      expect(client.sent, isEmpty);
      await tester.tap(find.byKey(const Key('chat-send')));
      await tester.pump();
      expect(client.sent.single, 'unsaved input');
      expect(client.targets.single, canonical('A').sendTarget);
      expect(read(root).text, isEmpty);
      await tester.tap(find.byKey(alternate));
      await tester.pump(); // The first turn is still streaming.
      expect(find.text('saved elsewhere'), findsOneWidget);
      expect(find.byKey(alternate), findsNothing);
      expect(client.sent, hasLength(1));
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('draft changed by another route cannot silently inherit an attachment', (
    tester,
  ) async {
    final root = canonical('A');
    await openComposer(tester, root);
    await tester.enterText(find.byType(TextField), 'review this photo');
    await attachImage(tester);
    await openAbove(tester, canonical('Alias'));
    expect(find.text('fixture.png'), findsNothing);
    await tester.enterText(find.byType(TextField), 'unrelated prompt');
    await backBelow(tester);
    expect(find.text('unrelated prompt'), findsOneWidget);
    expect(find.text('fixture.png'), findsNothing);
    await tester.tap(find.byKey(const Key('restore_draft_image')));
    await tester.pumpAndSettle();
    expect(find.text('fixture.png'), findsOneWidget);
    expect(client.uploads, isEmpty);
    expect(client.sent, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  test(
    'draft revalidation does not revive stale text after a clear or a permission change',
    () async {
      final prefs = await SharedPreferences.getInstance();
      ChatDraft read() => ChatDraft(prefs, client.device, canonical('A').sendTarget);
      final original = read()..edit('old', restrictToChat: false);
      expect(await original.save(), isTrue);
      final stale = read()..edit('old', restrictToChat: true);
      final newer = read()..edit('', restrictToChat: false);
      expect(await newer.save(), isTrue);
      stale.reconcile();
      expect(stale.text, isEmpty);
      expect(stale.hasAlternate, isFalse);
      expect(stale.needsSave, isFalse);
      final other = read()..edit('fresh', restrictToChat: true);
      expect(await other.save(), isTrue);
      original.edit('', restrictToChat: false);
      original.reconcile();
      expect(original.text, 'fresh');
      expect(original.hasAlternate, isFalse);
      expect(original.needsSave, isFalse);
    },
  );

  testWidgets('legacy tasks explain missing controls, but do not block chat', (tester) async {
    final session = AgentSession.fromJson(
      row('A', level: 'control').toSummaryJson(),
      rawQueue: [
        {'id': 'old', 'prompt': 'pending'},
      ],
    );
    await tester.pumpWidget(chat(initial: session));
    await tester.pump();
    client.checks.single.complete(session);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('task_control_upgrade')), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
    await mgr.flushNextQueued('A', client: client, expectedId: 'srv:old');
    await mgr.removeQueued('A', 'srv:old', client: client);
    expect(client.flushed, isEmpty);
    expect(client.removed, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  test('a live task without a run ID never triggers a session-wide cancel', () async {
    final session = AgentSession.fromJson({
      ...row('A', level: 'control').toSummaryJson(),
      'hasLiveRun': true,
      'canCancel': true,
    });
    mgr.syncDetails(session);
    final state = mgr.stateOf('A');
    expect(state.needsControlUpgrade, isTrue);
    expect(state.canCancel, isFalse);
    expect(await mgr.stop('A', client: client), isFalse);
    expect(client.cancelled, isEmpty);
  });

  testWidgets('legacy run ID from an event is not proof of targeted cancellation', (tester) async {
    final session = AgentSession.fromJson({
      ...row('A', level: 'control').toSummaryJson(),
      'hasLiveRun': true,
      'runId': 'discovery-id',
    });
    mgr.syncDetails(session);
    mgr.attachLiveStream(client: client, session: session);
    client.streams.single.add(
      const BridgeStreamEvent(type: 'delta', text: 'legacy', runId: 'discovery-id'),
    );
    await tester.pump();
    final state = mgr.stateOf('A');
    expect(state.liveRunId, 'discovery-id');
    expect(state.needsControlUpgrade, isTrue);
    expect(state.canCancel, isFalse);
    expect(await mgr.stop('A', client: client), isFalse);
    expect(client.cancelled, isEmpty);
    mgr.revokeSession('A');
  });

  testWidgets('queue mutations target only the approved ids, preserving new and legacy tasks', (
    tester,
  ) async {
    mgr.syncDetails(row('A', level: 'control'));
    const first = ServerQueuedTurn(id: 'one', prompt: 'one', canRemove: true);
    const second = ServerQueuedTurn(id: 'two', prompt: 'two', canRemove: true);
    const legacy = ServerQueuedTurn(id: 'legacy', prompt: 'old host');
    const other = ServerQueuedTurn(id: 'theirs', prompt: 'other device', canRemove: false);
    final st = mgr.stateOf('A');
    mgr.syncServerQueue('A', [first, legacy, other]);
    final snapshot = st.combinedQueue;
    await mgr.flushNextQueued('A', client: client, expectedId: 'srv:two');
    expect(client.flushed, isEmpty);
    await mgr.flushNextQueued('A', client: client, expectedId: 'srv:one');
    expect(client.flushed, ['one']);
    client.pending = [first, second, legacy, other];
    mgr.syncServerQueue('A', client.pending);
    await mgr.clearQueue('A', visible: snapshot, client: client);
    expect(client.removed, ['one']);
    expect(st.serverQueue.map((q) => q.id), ['two', 'legacy', 'theirs']);
    await mgr.flushNextQueued('A', client: client, expectedId: 'srv:one');
    expect(client.flushed, ['one']);
    await mgr.removeQueued('A', 'srv:legacy', client: client);
    expect(client.removed, ['one']);
  });

  for (final dark in [false, true]) {
    testWidgets('360dp composer shows the full model with keyboard, dark=$dark', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 640);
      tester.view.viewInsets = const FakeViewPadding(bottom: 250);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        theme: dark ? AppTheme.dark() : AppTheme.light(),
        home: ChatScreen(
          client: client,
          session: row('A'),
          availableModels: const [
            ModelOption(id: 'neon', name: 'Gemini Neon',
              reasoningLevels: ['low', 'medium'], defaultReasoning: 'medium'),
          ],
        ),
      ));
      BridgeEventBus.forDevice(client.device.id).disconnect();
      await tester.pump();
      client.checks.last.complete(row('A'));
      await tester.pumpAndSettle();
      final name = find.descendant(
        of: find.byKey(const ValueKey('composer-model')),
        matching: find.textContaining('Gemini Neon'),
      );
      expect(tester.renderObject<RenderParagraph>(name).didExceedMaxLines, isFalse);
      expect(tester.getBottomLeft(name).dy, lessThan(390));
      await tester.tap(find.byKey(const ValueKey('composer-model')));
      await tester.pumpAndSettle();
      expect(find.text('Gemini Neon'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  for (final dark in [false, true]) {
    testWidgets('typing keeps the queue summary, then restores its tasks, dark=$dark', (t) async {
      t.view.devicePixelRatio = 2;
      t.view.physicalSize = const Size(720, 1280);
      t.view.padding = const FakeViewPadding(top: 48);
      t.view.viewPadding = const FakeViewPadding(top: 48);
      addTearDown(t.view.reset);
      final session = row('A', provider: 'codex', origin: 'cli', level: 'control');
      await t.pumpWidget(MaterialApp(
        theme: dark ? AppTheme.dark() : AppTheme.light(),
        home: ChatScreen(
          client: client,
          session: session,
          availableModels: const [ModelOption(id: 'qa-local', name: 'QA Local')],
        ),
      ));
      BridgeEventBus.forDevice(client.device.id).disconnect();
      await t.pump();
      client.checks.single.complete(session);
      await t.pumpAndSettle();
      mgr.syncServerQueue('A', const [
        ServerQueuedTurn(id: 'q1', prompt: 'First', canRemove: true, interrupted: true),
        ServerQueuedTurn(id: 'q2', prompt: 'Second', canRemove: true),
      ]);
      await t.pumpAndSettle();
      final toggle = find.byKey(const Key('queue-toggle'));
      await t.tap(toggle);
      await t.pumpAndSettle();
      expect(toggle.hitTestable(), findsOneWidget);
      expect(find.byType(ListTile), findsWidgets);
      t.view.viewInsets = const FakeViewPadding(bottom: 498);
      await t.pump();
      await t.enterText(find.byType(TextField), 'Keep this draft');
      await t.pumpAndSettle();
      expect(toggle.hitTestable(), findsOneWidget);
      expect(find.byType(ListTile), findsNothing);
      expect(find.text('清空'), findsNothing);
      expect(t.getRect(find.byType(TextField)).bottom, lessThanOrEqualTo(391));
      await t.tap(toggle);
      t.view.resetViewInsets();
      await t.pumpAndSettle();
      expect(find.byType(ListTile), findsWidgets);
      expect(find.text('Keep this draft'), findsOneWidget);
      expect(mgr.stateOf('A').combinedQueue.map((q) => q.id), ['srv:q1', 'srv:q2']);
      expect(client.sent, isEmpty);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('360dp with enlarged Chinese text keeps queue, keyboard and composer usable', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 640);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.3)),
          child: child!,
        ),
        home: ChatScreen(client: client, session: row('A')),
      ),
    );
    await tester.pump();
    client.checks.single.complete(row('A', body: '中文会话正文和长段落。'));
    await tester.pump();
    mgr.syncServerQueue(
      'A',
      List.generate(
        20,
        (i) => ServerQueuedTurn(
          id: i.toString(),
          prompt: '排队任务需要核对',
          canRemove: i.isEven,
          interrupted: i.isEven,
        ),
      ),
    );
    await tester.pump();
    final toggle = find.byKey(const Key('queue-toggle'));
    expect(toggle, findsOneWidget);
    await tester.tap(toggle);
    await tester.pump();
    expect(find.byType(ListTile), findsWidgets);
    expect(tester.takeException(), isNull);
    tester.view.viewInsets = const FakeViewPadding(bottom: 280);
    await tester.pump();
    await tester.enterText(find.byType(TextField), '未完成的草稿');
    await tester.pump();
    expect(tester.getBottomLeft(find.byType(TextField)).dy, lessThanOrEqualTo(360));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('permission recheck interrupts an upload without losing or auto-sending the draft', (
    tester,
  ) async {
    client.uploading = Completer<String>();
    final image = PickedImage(name: 'review.png', bytes: Uint8List(4));
    final send = mgr.enqueueOrSend(
      client: client,
      session: row('A'),
      rawText: 'private',
      image: image,
    );
    mgr.pauseSession('A');
    client.uploading!.complete('/work/app/review.png');
    await send;
    final state = mgr.stateOf('A');
    expect(state.queue.single.image, same(image));
    expect(state.queue.single.interrupted, isTrue);
    expect(client.sent, isEmpty);
    mgr.revokeSession('A');
    expect(state.queue, isEmpty);
  });

  testWidgets('a later turn rejected on refresh clears history even without a policy event', (
    tester,
  ) async {
    await tester.pumpWidget(chat());
    await tester.pump();
    client.checks.last.complete(row('A', run: 'r1', body: 'private'));
    await tester.pump();
    client.streams.single.add(
      const BridgeStreamEvent(type: 'user_prompt', text: 'later', runId: 'r2'),
    );
    await tester.pump();
    expect(client.checks, hasLength(2));
    client.checks.last.completeError(const SessionAccessDenied('rejected'));
    await tester.pump();
    expect(mgr.stateOf('A').accessFailure, isA<SessionAccessDenied>());
    await tester.pump();
    expect(find.text('rejected'), findsOneWidget);
    expect(find.byType(ChatBubble), findsNothing);
    expect(find.byType(TextField), findsNothing);
    expect(VoiceService.instance.target, isNull);
    expect(mgr.stateOf('A').messages, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('switching sessions clears search and ignores late access callbacks', (tester) async {
    final sessions = [row('A'), row('B')];
    await tester.pumpWidget(chat(sessions: sessions));
    await tester.pump();
    client.checks.first.complete(row('A', body: 'first private'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(PopupMenuButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.byWidgetPredicate((w) => w is PopupMenuItem && w.value == 'search'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'close-on-back');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('close-on-back'), findsNothing);
    expect(find.byType(ChatScreen), findsOneWidget);
    await tester.tap(find.byType(PopupMenuButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.byWidgetPredicate((w) => w is PopupMenuItem && w.value == 'search'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'search-only-A');
    await tester.pump();
    await tester.tap(find.text('thread-A'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('thread-B'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(client.calls.last, 'B');
    expect(find.text('search-only-A'), findsNothing);
    expect(find.byType(ChatBubble), findsNothing);
    client.checks.last.complete(row('B', body: 'second'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    expect(tester.widget<ChatBubble>(find.byType(ChatBubble)).message.content, 'second');
    expect(
      VoiceService.instance.target,
      SessionLink('B', client.device.id, client.device.clientDeviceId).encode(),
    );
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('one history check, timeout exits waiting, retry supports read-only', (tester) async {
    await tester.pumpWidget(chat());
    await tester.pump();
    expect(client.calls, ['A']);
    expect(find.text('thread-A'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    expect(VoiceService.instance.target, isNull);
    client.checks.single.completeError(TimeoutException('fixture'));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byKey(const Key('chat-retry')), findsOneWidget);
    await tester.tap(find.byKey(const Key('chat-retry')));
    await tester.tap(find.byKey(const Key('chat-retry')));
    await tester.pump();
    expect(client.calls, ['A', 'A']);
    client.checks.last.complete(row('A', level: 'view', body: 'read only'));
    await tester.pump();
    expect(find.byType(TextField), findsNothing);
    final bubble = tester.widget<ChatBubble>(find.byType(ChatBubble));
    expect(bubble.onRetry, isNull);
    expect(bubble.onQuote, isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
