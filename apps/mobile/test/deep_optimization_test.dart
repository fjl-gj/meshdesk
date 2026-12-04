import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:meshdesk_mobile/app_theme.dart';
import 'package:meshdesk_mobile/models/bridge_models.dart';
import 'package:meshdesk_mobile/models/relay_server.dart';
import 'package:meshdesk_mobile/models/remote_device.dart';
import 'package:meshdesk_mobile/screens/fullscreen_code_screen.dart';
import 'package:meshdesk_mobile/services/endpoint_router.dart';
import 'package:meshdesk_mobile/services/session_snapshot_cache.dart';
import 'package:meshdesk_mobile/services/session_stream_manager.dart';
import 'package:meshdesk_mobile/services/voice_service.dart';
import 'package:meshdesk_mobile/widgets/chat_search_bar.dart';
import 'package:meshdesk_mobile/widgets/create_session_sheet.dart';
import 'package:meshdesk_mobile/widgets/git_commit_sheet.dart';
import 'package:meshdesk_mobile/widgets/relay_server_card.dart';
import 'package:meshdesk_mobile/widgets/voice_recording_overlay.dart';
import 'package:meshdesk_mobile/widgets/tool_trace_card.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('EndpointRouter prioritizes LAN over Relay and fails over cleanly', () async {
    SharedPreferences.setMockInitialValues({});
    final dev = RemoteDevice(
      id: 'dev_router_1',
      name: 'PC',
      mode: ConnectionMode.directBridge,
      endpoint: 'https://relay.example.com/r/node1',
      createdAt: DateTime(2026),
    );
    expect(EndpointRouter.isLanEndpoint('http://192.168.1.9:7890'), isTrue);
    expect(EndpointRouter.isLanEndpoint('https://relay.example.com/r/node1'), isFalse);

    await EndpointRouter.instance.recordDiscoveredRoutes(
      dev.id,
      lanEndpoints: ['http://192.168.1.9:7890'],
      relayEndpoint: 'https://relay.example.com/r/node1',
    );
    final cands = EndpointRouter.instance.candidatesFor(dev);
    expect(cands.first, 'http://192.168.1.9:7890');
    expect(cands.last, 'https://relay.example.com/r/node1');

    EndpointRouter.instance.markActive(dev.id, 'http://192.168.1.9:7890');
    expect(EndpointRouter.instance.activeRouteKindFor(dev), 'lan');
    EndpointRouter.instance.markFailed(dev, 'http://192.168.1.9:7890');
    expect(EndpointRouter.instance.activeRouteKindFor(dev), 'relay');
  });

  testWidgets('ToolTraceCard expands reasoning thought and tool steps', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: ToolTraceCard(
            thought: 'Checking endpoint router failover paths.',
            steps: [
              ToolTraceStep(
                toolName: 'run_command',
                detail: 'go test ./...',
                timestamp: DateTime(2026),
              ),
            ],
          ),
        ),
      ),
    );
    expect(find.textContaining('1'), findsOneWidget);
    await tester.tap(find.byType(InkWell).first);
    await tester.pumpAndSettle();
    expect(find.text('Checking endpoint router failover paths.'), findsOneWidget);
    expect(find.textContaining('go test ./...'), findsOneWidget);
  });

  testWidgets('CreateSessionSheet picks reasoning effort when model supports it',
      (tester) async {
    CreateSessionInput? result;
    const providers = [
      AgentProviderInfo(
        id: 'codex',
        name: 'Codex',
        available: true,
        models: [
          ModelOption(
            id: 'gpt-5.3-codex',
            name: 'GPT-5.3 Codex',
            reasoningLevels: ['low', 'medium', 'high'],
            defaultReasoning: 'medium',
          ),
        ],
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Builder(
          builder: (ctx) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () async {
                  result = await showModalBottomSheet<CreateSessionInput>(
                    context: ctx,
                    isScrollControlled: true,
                    builder: (_) => const CreateSessionSheet(
                      providers: providers,
                      defaultWorkdir: '/repo',
                    ),
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    final highBtn = find.text('深度').evaluate().isNotEmpty
        ? find.text('深度')
        : find.text('High');
    await tester.tap(highBtn);
    await tester.pumpAndSettle();
    final startBtn = find.textContaining('开始对话').evaluate().isNotEmpty
        ? find.textContaining('开始对话')
        : find.textContaining('Start with');
    await tester.tap(startBtn);
    await tester.pumpAndSettle();
    expect(result, isNotNull);
    expect(result!.model, 'gpt-5.3-codex');
    expect(result!.reasoningEffort, 'high');
  });

  test('EndpointRouter skips LAN immediately on cellular transport', () async {
    SharedPreferences.setMockInitialValues({});
    final dev = RemoteDevice(
      id: 'dev_cell_1',
      name: 'PC',
      mode: ConnectionMode.directBridge,
      endpoint: 'http://192.168.1.9:7890',
      createdAt: DateTime(2026),
    );
    await EndpointRouter.instance.recordDiscoveredRoutes(
      dev.id,
      lanEndpoints: ['http://192.168.1.9:7890'],
      relayEndpoint: 'https://relay.example.com/r/node1',
    );
    EndpointRouter.instance.markActive(dev.id, 'http://192.168.1.9:7890');
    EndpointRouter.instance.setNetworkTransport('cellular');
    expect(EndpointRouter.instance.activeRouteKindFor(dev), 'relay');
    expect(EndpointRouter.instance.candidatesFor(dev), ['https://relay.example.com/r/node1']);
    EndpointRouter.instance.setNetworkTransport('wifi');
  });

  test('SessionSnapshotCache saves and restores bounded message tail', () async {
    SharedPreferences.setMockInitialValues({});
    final msgs = [
      ChatMessage(id: 'm1', role: 'user', content: 'hi', createdAt: DateTime(2026)),
      ChatMessage(id: 'm2', role: 'assistant', content: 'hello', createdAt: DateTime(2026)),
    ];
    await SessionSnapshotCache.instance.save(
      'sess_snap_1',
      msgs,
      startIndex: 10,
      totalMessages: 12,
      hasMore: true,
    );
    final loaded = await SessionSnapshotCache.instance.load('sess_snap_1');
    expect(loaded, isNotNull);
    expect(loaded!.messages.length, 2);
    expect(loaded.messages.last.content, 'hello');
    expect(loaded.startIndex, 10);
    expect(loaded.hasMore, isTrue);
  });

  test('VoiceService.extractSpokenSummary cleans code blocks and long paths', () {
    final codeOnly = VoiceService.extractSpokenSummary('```dart\nvoid main() {}\n```');
    expect(codeOnly.isNotEmpty, isTrue);
    final withPath = VoiceService.extractSpokenSummary(
      '已更新 e:\\apps\\repo\\lib\\chat_screen.dart 并修复对齐。',
    );
    expect(withPath.contains('e:\\apps'), isFalse);
    expect(withPath.contains('chat_screen.dart'), isTrue);
  });

  test('EndpointRouter fails over across multiple backup Relay profiles', () async {
    SharedPreferences.setMockInitialValues({});
    final dev = RemoteDevice(
      id: 'dev_multi_rly',
      name: 'PC',
      mode: ConnectionMode.directBridge,
      endpoint: 'https://relay1.example.com/r/n1',
      createdAt: DateTime(2026),
    );
    await EndpointRouter.instance.recordDiscoveredRoutes(
      dev.id,
      relayEndpoints: [
        'https://relay1.example.com/r/n1',
        'https://relay2.example.com/r/n1',
      ],
    );
    EndpointRouter.instance.markActive(dev.id, 'https://relay1.example.com/r/n1');
    EndpointRouter.instance.markFailed(dev, 'https://relay1.example.com/r/n1');
    expect(EndpointRouter.instance.activeBaseFor(dev), 'https://relay2.example.com/r/n1');
  });

  test('VoiceService persists continuousLoop hands-free setting', () async {
    SharedPreferences.setMockInitialValues({});
    await VoiceService.instance.saveConfig(continuousLoop: true);
    expect(VoiceService.instance.continuousLoop, isTrue);
    await VoiceService.instance.saveConfig(continuousLoop: false);
    expect(VoiceService.instance.continuousLoop, isFalse);
  });

  testWidgets('FullscreenCodeScreen renders numbered lines and quotes to chat',
      (tester) async {
    String? quoted;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: FullscreenCodeScreen(
          title: 'main.dart',
          content: 'void main() {\n  print(1);\n}',
          onQuoteToChat: (s) => quoted = s,
        ),
      ),
    );
    expect(find.text('main.dart'), findsOneWidget);
    expect(find.text('1'), findsOneWidget);
    expect(find.text('3'), findsOneWidget);
    await tester.tap(find.byTooltip('引用到对话提问').evaluate().isNotEmpty
        ? find.byTooltip('引用到对话提问')
        : find.byTooltip('Quote to chat'));
    await tester.pumpAndSettle();
    expect(quoted, contains('void main()'));
  });

  test('SessionSnapshotCache preserves persisted thought and toolSteps', () async {
    SharedPreferences.setMockInitialValues({});
    final msgs = [
      ChatMessage(
        id: 'm_trace',
        role: 'assistant',
        content: 'All checks pass.',
        thought: 'Inspect main.go and run tests',
        toolSteps: const [
          SavedToolStep(toolName: 'read_file', summary: 'main.go'),
          SavedToolStep(toolName: 'run_command', summary: 'go test ./...'),
        ],
        createdAt: DateTime(2026),
      ),
    ];
    await SessionSnapshotCache.instance.save(
      'sess_trace_1',
      msgs,
      startIndex: 0,
      totalMessages: 1,
      hasMore: false,
    );
    final loaded = await SessionSnapshotCache.instance.load('sess_trace_1');
    expect(loaded, isNotNull);
    expect(loaded!.messages.single.thought, 'Inspect main.go and run tests');
    expect(loaded.messages.single.toolSteps.length, 2);
    expect(loaded.messages.single.toolSteps.last.toolName, 'run_command');
  });

  test('matchMessageIndices and formatTranscriptMarkdown cover content and thoughts', () {
    final msgs = [
      ChatMessage(id: '1', role: 'user', content: 'Fix relay timeout', createdAt: DateTime(2026)),
      ChatMessage(
        id: '2',
        role: 'assistant',
        content: 'Updated EndpointRouter retry backoff.',
        thought: 'Checked yamux keepalive interval',
        createdAt: DateTime(2026),
      ),
    ];
    expect(matchMessageIndices(msgs, 'yamux'), [1]);
    expect(matchMessageIndices(msgs, 'RELAY'), [0]);
    final sess = AgentSession(
      id: 's1',
      providerId: 'codex',
      title: 'Relay Fix',
      workdir: '/repo',
      updatedAt: DateTime(2026),
    );
    final md = formatTranscriptMarkdown(sess, msgs);
    expect(md, contains('# Relay Fix'));
    expect(md, contains('Checked yamux keepalive interval'));
    expect(md, contains('Updated EndpointRouter retry backoff.'));
  });

  testWidgets('RelayServerCard deduplicates host in title and fits 360px cleanly',
      (tester) async {
    tester.view.physicalSize = const Size(360, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    const srv = RelayServer(
      id: 'r1',
      name: '默认中继 (203.0.113.10:9443)',
      url: 'http://203.0.113.10:9443',
      secret: 'sec',
    );
    const probe = RelayProbeResult(
      online: true,
      code: 'ok',
      latencyMs: 109,
      version: '0.10.3',
      diagnosis: '连接正常，口令校验通过',
      nodes: [RelayNodeItem(id: 'workstation', connectedAt: '2026-12-04T00:00:00Z')],
    );

    await tester.pumpWidget(
      ShadApp(
        theme: ShadThemeData(
          brightness: Brightness.light,
          colorScheme: const ShadZincColorScheme.light(),
        ),
        home: Theme(
          data: AppTheme.light(),
          child: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(16),
              child: RelayServerCard(
                server: srv,
                probe: probe,
                loading: false,
                latestRelayVersion: '0.10.3',
                onProbe: () {},
                onUpdate: () {},
                onEdit: () {},
                onDelete: () {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('默认中继'), findsOneWidget);
    expect(find.text('HTTP'), findsOneWidget);
    expect(find.text('203.0.113.10:9443'), findsOneWidget);
    expect(find.textContaining('http://'), findsNothing);
    expect(find.text('109ms'), findsOneWidget);
    expect(find.text('v0.10.3'), findsOneWidget);
    expect(find.text('workstation'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('resolveVoiceDragAction maps WeChat drag zones accurately', () {
    expect(resolveVoiceDragAction(const Offset(0, -10)), VoiceReleaseAction.send);
    expect(resolveVoiceDragAction(const Offset(-30, -80)), VoiceReleaseAction.cancel);
    expect(resolveVoiceDragAction(const Offset(0, -70)), VoiceReleaseAction.cancel);
    // Natural right-thumb upward arc still cancels cleanly instead of misfiring.
    expect(resolveVoiceDragAction(const Offset(40, -50)), VoiceReleaseAction.cancel);
    expect(
      resolveVoiceDragAction(const Offset(10, -36), previous: VoiceReleaseAction.cancel),
      VoiceReleaseAction.cancel,
    );
    expect(resolveVoiceDragAction(const Offset(80, -80)), VoiceReleaseAction.editText);
  });

  test('suggestCommitMessage formats concise local commit drafts', () {
    const f1 = GitFileChange(path: 'lib/chat_screen.dart', status: 'M', added: 5, deleted: 1, untracked: false);
    const f2 = GitFileChange(path: 'lib/voice.dart', status: 'A', added: 10, deleted: 0, untracked: true);
    expect(suggestCommitMessage([f1]), 'chore: update chat_screen.dart');
    expect(suggestCommitMessage([f2]), 'chore: add voice.dart');
    expect(suggestCommitMessage([f1, f2]), 'chore: update 2 files (chat_screen.dart, voice.dart)');
  });

  test('SessionStreamManager.mergeTailHistory propagates updated thought & toolSteps', () {
    final mgr = SessionStreamManager.instance;
    const sid = 'sess_merge_trace_1';
    mgr.seedHistory(
      sid,
      [
        ChatMessage(id: 'm1', role: 'assistant', content: 'Done', createdAt: DateTime(2026)),
      ],
      const [],
    );
    final changed = mgr.mergeTailHistory(
      sid,
      [
        ChatMessage(
          id: 'm1',
          role: 'assistant',
          content: 'Done',
          thought: 'Verified all tests',
          toolSteps: const [SavedToolStep(toolName: 'run_command', summary: 'go test')],
          createdAt: DateTime(2026),
        ),
      ],
      const [],
      totalMessages: 1,
    );
    expect(changed, isTrue);
    expect(mgr.stateOf(sid).messages.single.thought, 'Verified all tests');
    expect(mgr.stateOf(sid).messages.single.toolSteps.length, 1);
  });

  test('EndpointRouter activeBaseFor skips uncached LAN directly on cellular', () async {
    SharedPreferences.setMockInitialValues({});
    final dev = RemoteDevice(
      id: 'dev_cold_5g',
      name: 'PC',
      mode: ConnectionMode.directBridge,
      endpoint: 'http://192.168.1.50:7890',
      createdAt: DateTime(2026),
    );
    await EndpointRouter.instance.recordDiscoveredRoutes(
      dev.id,
      relayEndpoint: 'https://relay.example.com/r/cold',
    );
    EndpointRouter.instance.setNetworkTransport('cellular');
    expect(EndpointRouter.instance.activeBaseFor(dev), 'https://relay.example.com/r/cold');
    EndpointRouter.instance.setNetworkTransport('wifi');
  });

  testWidgets('VoiceRecordingOverlay renders wave bubble and drag targets cleanly',
      (tester) async {
    final notifier = ValueNotifier<VoiceOverlayState>(
      const VoiceOverlayState(
        seconds: 4,
        level: 0.65,
        waveTick: 3,
        action: VoiceReleaseAction.editText,
      ),
    );
    addTearDown(notifier.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: VoiceRecordingOverlay(stateListenable: notifier),
        ),
      ),
    );
    expect(find.text('00:04'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
