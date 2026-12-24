import 'package:flutter_test/flutter_test.dart';
import 'package:meshdesk_mobile/models/bridge_models.dart';
import 'package:meshdesk_mobile/services/app_preferences.dart';
import 'package:meshdesk_mobile/services/dock_alert_center.dart';
import 'package:meshdesk_mobile/services/task_outcome.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'background policy covers normal tasks and preserves starred opt-out',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = AppPreferences.instance;
      await prefs.load();
      final active = {'normal', 'important'};
      final starred = {'important', 'idle'};
      expect(
        backgroundTasksFor(active, starred, all: prefs.backgroundTasks),
        active,
      );
      await prefs.update(backgroundTasks: false);
      await prefs.load();
      expect(backgroundTasksFor(active, starred, all: prefs.backgroundTasks), {
        'important',
      });
      expect(backgroundTasksFor({}, starred, all: true), isEmpty);
      await prefs.update(backgroundTasks: true);
    },
  );

  test('a recovered finish cannot terminate a newer turn or invent a legacy result', () {
    final runs = TaskRuns();
    bool collect(String run) => runs.reconcile('s', run, TaskOutcome.succeeded, baseline: false);
    expect(runs.reconcile('s', 'old', TaskOutcome.succeeded, baseline: true), isFalse);
    expect(collect('old'), isFalse);
    expect(runs.start('s', 'new'), isTrue);
    expect(collect('missed'), isTrue);
    expect(collect('missed'), isFalse);
    expect(collect(''), isFalse);
    expect(runs.running, {'s'});
    runs.suspend();
    expect(runs.running, isEmpty);
    expect(collect(''), isFalse);
    expect(collect('new'), isTrue);
    expect(collect('new'), isFalse);
  });

  test('late events, poll duplicates and host-local session collisions', () {
    final a = TaskRuns(), b = TaskRuns();
    expect(a.start('x', 'r1'), isTrue);
    expect(a.start('x', 'r1'), isFalse);
    b.start('x', 'r1');
    expect(a.finish('x', 'r1'), isTrue);
    expect(a.finish('x', 'r1'), isFalse);
    expect(a.start('x', 'r1'), isFalse);
    expect(a.start('x', 'r2'), isTrue);
    expect(a.finish('x', 'r1'), isFalse);
    expect(a.running, {'x'});
    expect(b.running, {'x'});
    expect(b.finish('x', 'r1'), isTrue);
    expect(a.finish('x', 'r2'), isTrue);
    expect(a.running, isEmpty);
    expect(a.finish('never observed', 'r3'), isFalse);
  });

  test(
    'hub, replay and snapshot preserve outcome without interpreting error text',
    () {
      final dock = DockAlertCenter.instance;
      for (final status in TaskOutcome.values) {
        final wire = {
          'id': 's',
          'type': 'session_finished',
          'sessionId': 's',
          'outcome': status.name,
          'runId': 'turn',
          'updatedAt': '2026-12-01T00:00:00Z',
        };
        final hub = BridgeHubEvent.fromJson(wire);
        final stream = BridgeStreamEvent.fromJson(wire);
        final snapshot = AgentSession.fromJson(wire);
        expect([hub.runId, stream.runId, snapshot.runId], everyElement('turn'));
        expect([
          hub.outcome,
          stream.outcome,
          snapshot.outcome,
        ], everyElement(status.name));
        dock.markSessionCompletedUnread('s', deviceId: 'a', outcome: status);
        final notify = ![
          TaskOutcome.rejected,
          TaskOutcome.cancelled,
        ].contains(status);
        expect(dock.unreadOutcome('a', 's'), notify ? status : null);
        expect(dock.unreadOutcome('b', 's'), isNull);
      }
      dock.forgetHost('a');
      expect(
        TaskOutcome.parse(BridgeHubEvent.fromJson({}).outcome),
        TaskOutcome.unknown,
      );
    },
  );
}
