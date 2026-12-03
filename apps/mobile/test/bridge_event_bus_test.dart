import 'package:flutter_test/flutter_test.dart';
import 'package:meshdesk_mobile/models/bridge_models.dart';
import 'package:meshdesk_mobile/services/bridge_event_bus.dart';

void main() {
  test('BridgeHubEvent parses JSON fields accurately', () {
    final evt = BridgeHubEvent.fromJson({
      'seq': 42,
      'type': 'queue_changed',
      'sessionId': 'sess-abc',
      'running': true,
      'queueCount': 3,
      'source': 'desktop',
      'ts': 1700000000000,
    });
    expect(evt.seq, 42);
    expect(evt.type, 'queue_changed');
    expect(evt.sessionId, 'sess-abc');
    expect(evt.running, isTrue);
    expect(evt.queueCount, 3);
    expect(evt.source, 'desktop');
  });

  test('BridgeEventBus broadcasts hub events to multiple listeners', () async {
    final received = <String>[];
    final sub1 = BridgeEventBus.instance.events.listen((e) => received.add('1:${e.type}'));
    final sub2 = BridgeEventBus.instance.events.listen((e) => received.add('2:${e.type}'));

    BridgeEventBus.instance.emitForTest(
      const BridgeHubEvent(type: 'session_started', sessionId: 's1', running: true),
    );
    await Future<void>.delayed(Duration.zero);

    expect(received, ['1:session_started', '2:session_started']);
    await sub1.cancel();
    await sub2.cancel();
  });
}
