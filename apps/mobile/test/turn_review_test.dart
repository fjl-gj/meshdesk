import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshdesk_mobile/app_theme.dart';
import 'package:meshdesk_mobile/l10n/app_strings.dart';
import 'package:meshdesk_mobile/models/bridge_models.dart';
import 'package:meshdesk_mobile/models/remote_device.dart';
import 'package:meshdesk_mobile/services/app_preferences.dart';
import 'package:meshdesk_mobile/services/session_snapshot_cache.dart';
import 'package:meshdesk_mobile/services/task_outcome.dart';
import 'package:meshdesk_mobile/services/turn_review.dart';
import 'package:meshdesk_mobile/widgets/add_device_sheet.dart';
import 'package:meshdesk_mobile/widgets/empty_device_view.dart';
import 'package:meshdesk_mobile/widgets/turn_result_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

RemoteDevice _computer({String phone = 'paired', int seed = 1}) => RemoteDevice(
  id: 'studio',
  name: 'Studio',
  mode: ConnectionMode.directBridge,
  endpoint: 'https://studio.example.invalid',
  clientDeviceId: phone,
  sharedKey: base64Encode(List.filled(32, seed)),
  createdAt: DateTime.utc(2026),
);

AgentSession _thread({String id = 'A', String directory = '/qa/app', String level = 'control'}) =>
    AgentSession.fromJson({
      'id': id,
      'providerId': 'antigravity',
      'projectAccess': level,
      'workdir': directory,
      'canonicalSessionId': id,
      'originForm': 'cli',
      'title': '调整输入区布局',
      'projectName': 'MeshDesk',
      'artifacts': [
        {'path': 'report.md', 'name': 'report.md', 'size': 2990},
      ],
    });

ChatMessage _msg({
  String id = 'a',
  String role = 'assistant',
  Object? run = 'run-001',
  Object? outcome = 'succeeded',
  String? content,
}) => ChatMessage.fromJson({
  'id': id,
  'role': role,
  'runId': run,
  'outcome': outcome,
  'createdAt': DateTime(2026, 12, 30, 9, 41).toIso8601String(),
  'content':
      content ??
      (role == 'user' ? '把输入框移到键盘上方，再检查一下小屏。' : '已调整输入区间距，键盘展开时仍能看到发送按钮。可在 http://localhost:5173 预览。'),
  if (role == 'assistant')
    'toolSteps': [
      {'toolName': 'command', 'summary': 'flutter test'},
      {'toolName': 'write', 'summary': 'report.md'},
    ],
  'thought': 'internal-only-detail',
});

TurnReview _review(ChatMessage answer) =>
    TurnReview.find([_msg(id: 'q', role: 'user', run: answer.runId), answer], answer)!;

void _viewport(WidgetTester t, Size size, double scale) {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = size;
  t.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(() {
    t.view.reset();
    t.platformDispatcher.clearTextScaleFactorTestValue();
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final original = AppStrings.instance.language;
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() async => AppStrings.instance.setLanguage(original));

  test('only an explicit outcome on a single matching reply is evidence', () {
    for (final bad in [
      null,
      '',
      ' ',
      'with space',
      1,
      true,
      ['run'],
      'r\n',
      'x' * 300,
    ]) {
      final msg = _msg(run: bad);
      expect(msg.runId, isEmpty);
      expect(_review(msg).execution, TaskOutcome.unknown);
    }
    for (final bad in [
      null,
      '',
      'ok',
      'published',
      'success',
      true,
      4,
      ['succeeded'],
    ]) {
      expect(_review(_msg(outcome: bad)).execution, TaskOutcome.unknown);
    }
    final msg = _msg();
    final q = _msg(id: 'q', role: 'user');
    expect(q.outcome, isEmpty);
    expect(TurnReview.find([msg], msg)!.execution, TaskOutcome.succeeded);
    expect(TurnReview.find([msg], msg)!.question, isNull);
    expect(TurnReview.find([q, msg], msg)!.question, same(q));
    for (final rows in [
      [q, msg, _msg(id: 'another')],
      [q, msg, _msg(run: 'other')],
      [q, q, msg],
      [msg, q],
    ]) {
      expect(TurnReview.find(rows, msg)!.execution, TaskOutcome.unknown);
    }
    expect(TurnReview.find([_msg(content: 'changed')], msg), isNull);
    expect(TurnReview.find([q], q), isNull);
    expect(_review(_msg(role: 'assistant', outcome: 'cancelled')).execution, TaskOutcome.cancelled);
  });

  test('manual acceptance is opt-in, bound to the precise pairing, turn and original text', () async {
    final host = _computer();
    final session = _thread();
    final review = _review(_msg());
    final key = review.acceptanceKey(host, session)!;
    expect(await TurnReview.accepted(key), isFalse);
    expect(await TurnReview.setAccepted(key, true, () => false), isFalse);
    expect(await TurnReview.accepted(key), isFalse);
    expect(await TurnReview.setAccepted(key, true, () => true), isTrue);
    expect(_review(_msg(id: 'server')).acceptanceKey(host, session), key);
    for (final other in [
      review.acceptanceKey(_computer(phone: 're-paired'), session),
      review.acceptanceKey(_computer(seed: 2), session),
      review.acceptanceKey(host, _thread(id: 'B')),
      review.acceptanceKey(host, _thread(directory: '/qa/other')),
      _review(_msg(run: 'other')).acceptanceKey(host, session),
      _review(_msg(content: 'changed')).acceptanceKey(host, session),
    ]) {
      expect(other, isNot(key));
      expect(await TurnReview.accepted(other!), isFalse);
    }
    for (final level in ['view', '', 'new-mode']) {
      expect(review.acceptanceKey(host, _thread(level: level)), isNull);
    }
    for (final status in ['failed', 'cancelled', 'rejected', '']) {
      expect(_review(_msg(outcome: status)).acceptanceKey(host, session), isNull);
    }
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getKeys(), {key});
    expect(prefs.getBool(key), isTrue);
    expect(key, isNot(contains('run-001')));
    expect(key, isNot(contains('/qa/app')));
    await AppPreferences.instance.clearRuntimeCaches();
    expect(await TurnReview.accepted(key), isFalse);
  });

  test('bounded cache keeps complete receipts and omits them for a truncated answer', () async {
    final cache = SessionSnapshotCache.instance;
    await cache.save(
      'test-108',
      [_msg(), _msg(id: 'b', run: 'long', content: '长' * 9000)],
      startIndex: 0,
      totalMessages: 2,
      hasMore: false,
    );
    final messages = (await cache.load('test-108'))!.messages;
    expect(messages.first.sameDetails(_msg()), isTrue);
    expect(messages.last.runId, isEmpty);
    expect(messages.last.outcome, isEmpty);
  });

  for (final (size, scale, language) in [
    (const Size(360, 760), 1.0, AppLanguage.zh),
    (const Size(320, 568), 1.35, AppLanguage.zh),
    (const Size(360, 640), 2.0, AppLanguage.en),
    (const Size(640, 360), 1.35, AppLanguage.en),
  ]) {
    for (final dark in [false, true]) {
      final variant = '${size.width.toInt()}-x$scale-${dark ? "dark" : "light"}';
      testWidgets('review layout $variant', (t) async {
        _viewport(t, size, scale);
        await AppStrings.instance.setLanguage(language);
        final review = _review(_msg());
        final session = _thread();
        final key = review.acceptanceKey(_computer(), session)!;
        ReviewDestination? chosen;
        await t.pumpWidget(
          MaterialApp(
            theme: dark ? AppTheme.dark() : AppTheme.light(),
            home: Scaffold(
              body: Builder(
                builder: (context) => Center(
                  child: TextButton(
                    onPressed: () async {
                      chosen = await showModalBottomSheet<ReviewDestination>(
                        context: context,
                        useSafeArea: true,
                        isScrollControlled: true,
                        backgroundColor: Colors.transparent,
                        builder: (_) => TurnResultSheet(
                          review: review,
                          files: session.artifacts,
                          steps: review.answer.toolSteps,
                          canControl: true,
                          acceptanceKey: key,
                          current: () => true,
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
        Future<void> tap(Finder finder) async {
          await t.ensureVisible(finder);
          await t.pumpAndSettle();
          await t.tap(finder);
          await t.pumpAndSettle();
        }

        await tap(find.text('open'));
        expect(find.text(S.t('执行成功', 'Execution succeeded')), findsOneWidget);
        expect(find.textContaining('internal-only-detail'), findsNothing);
        expect(await TurnReview.accepted(key), isFalse);
        final mark = find.text(S.t('标为已验收', 'Mark accepted'));
        final undo = find.text(S.t('撤销标记', 'Undo mark'));
        final list = find
            .descendant(of: find.byType(TurnResultSheet), matching: find.byType(Scrollable))
            .first;
        Future<void> reveal(Finder f) async {
          if (f.evaluate().isEmpty) {
            await t.scrollUntilVisible(f, 100, scrollable: list);
            await t.pumpAndSettle();
          }
        }

        await reveal(mark);
        await tap(mark);
        expect(await TurnReview.accepted(key), isTrue);
        await tap(find.byType(CloseButton));
        expect(chosen, isNull);
        await tap(find.text('open'));
        await reveal(undo);
        await tap(undo);
        expect(await TurnReview.accepted(key), isFalse);
        final tools = find.text(S.t('工具记录 · 2', 'Tool history · 2'));
        await reveal(tools);
        await tap(tools);
        expect(find.text('flutter test'), findsOneWidget);
        expect(find.textContaining('internal-only-detail'), findsNothing);
        final target = dark
            ? find.byIcon(Icons.difference_outlined)
            : scale > 1
            ? find.byIcon(Icons.language_rounded)
            : find.byIcon(Icons.insert_drive_file_outlined);
        await reveal(target);
        await tap(target);
        if (dark) {
          expect(chosen, isA<ReviewDiff>());
        } else if (scale > 1) {
          expect((chosen as ReviewWeb).url, 'http://localhost:5173');
        } else {
          expect((chosen as ReviewFile).file.path, 'report.md');
        }
        expect(t.takeException(), isNull);
      });

      testWidgets('pairing layout $variant', (t) async {
        _viewport(t, size, scale);
        await AppStrings.instance.setLanguage(language);
        var scans = 0, pastes = 0;
        await t.pumpWidget(
          MaterialApp(
            theme: dark ? AppTheme.dark() : AppTheme.light(),
            home: Scaffold(
              appBar: AppBar(title: Text(S.t('会话', 'Sessions'))),
              body: EmptyDeviceView(onScan: () => scans++, onManualAdd: () => pastes++),
            ),
          ),
        );
        final list = find.byType(Scrollable).first;
        for (final label in [
          S.t('扫码连接主机', 'Scan QR to connect'),
          S.t('粘贴配对链接', 'Paste a pairing link'),
          S.t('连接遇到问题？', 'Trouble connecting?'),
        ]) {
          final f = find.text(label);
          await t.scrollUntilVisible(f, 100, scrollable: list);
          await t.pumpAndSettle();
          await t.tap(f);
          await t.pumpAndSettle();
        }
        expect((scans, pastes), (1, 1));
        expect(find.textContaining(S.t('二维码仅可使用一次', 'A code works once')), findsOneWidget);
        expect(t.takeException(), isNull);
      });
    }
  }

  testWidgets('pairing confirmation names the host without revealing the pairing query', (t) async {
    await AppStrings.instance.setLanguage(AppLanguage.zh);
    await t.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(),
        home: const Scaffold(
          body: AddDeviceSheet(
            initialRaw: 'meshdesk-pair://demo.example.invalid/r/sample?code=test-only&pub=example&name=Demo',
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.textContaining('demo.example.invalid'), findsOneWidget);
    expect(find.textContaining('电脑授权的项目'), findsOneWidget);
    expect(find.textContaining('test-only'), findsNothing);
    expect(find.text('安全配对并保存'), findsOneWidget);
  });
}
