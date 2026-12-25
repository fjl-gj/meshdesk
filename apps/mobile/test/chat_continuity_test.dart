import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshdesk_mobile/app_theme.dart';
import 'package:meshdesk_mobile/models/bridge_models.dart';
import 'package:meshdesk_mobile/models/remote_device.dart';
import 'package:meshdesk_mobile/screens/chat_screen.dart';
import 'package:meshdesk_mobile/services/bridge_event_bus.dart';
import 'package:meshdesk_mobile/services/direct_bridge_client.dart';
import 'package:meshdesk_mobile/services/native_bridge.dart';
import 'package:meshdesk_mobile/services/session_stream_manager.dart';
import 'package:meshdesk_mobile/services/voice_service.dart';
import 'package:meshdesk_mobile/widgets/chat_bubble.dart';
import 'package:meshdesk_mobile/widgets/session_switcher_drawer.dart';
import 'package:shared_preferences/shared_preferences.dart';

AgentSession row(
  String id, {
  String origin = 'desktop',
  String dir = '/work/app',
  String level = 'chat',
  String run = '',
  String? body,
  bool mine = false,
}) => AgentSession.fromJson({
  'id': id,
  'providerId': 'antigravity',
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
  _Fixture([String identity = 'device-A'])
    : super(
        RemoteDevice(
          id: 'fixture-chat',
          name: 'Studio',
          mode: ConnectionMode.directBridge,
          endpoint: 'https://example.invalid',
          clientDeviceId: identity,
          createdAt: DateTime.utc(2026),
        ),
      );

  final calls = <String>[];
  final checks = <Completer<AgentSession>>[];
  final streams = <StreamController<BridgeStreamEvent>>[];
  final cancelled = <String>[];
  final sent = <String>[];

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
    String? model,
    String? reasoningEffort,
  }) {
    sent.add(prompt);
    return attachSessionStream(sessionId);
  }

  Completer<String>? uploading;
  @override
  Future<String> uploadImage({
    required String sessionId,
    required String fileName,
    required List<int> bytes,
    required String workdir,
  }) async => uploading?.future ?? (throw TimeoutException('upload'));

  @override
  Future<bool> cancelSession(String id, {String runId = ''}) async {
    cancelled.add(runId);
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
