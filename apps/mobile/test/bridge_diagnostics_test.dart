import 'package:flutter_test/flutter_test.dart';
import 'package:meshdesk_mobile/models/bridge_models.dart';

void main() {
  test('BridgeDiagnosticsSnapshot parses bridge diagnostics payload', () {
    final snap = BridgeDiagnosticsSnapshot.fromJson({
      'deviceName': 'Workstation',
      'version': '0.10.30',
      'goos': 'windows',
      'goarch': 'amd64',
      'uptimeSec': 3665,
      'pairMode': 'relay',
      'activeRuns': 2,
      'queuedTurns': 1,
      'pendingApprovals': 1,
      'allowedDirs': ['E:\\apps'],
      'logs': [
        {
          'at': '2026-12-03T12:00:00Z',
          'action': 'send_message',
          'sessionId': 's1',
          'provider': 'codex',
          'model': 'gpt-6-sol',
          'elapsedMs': 1450,
          'ok': true,
        },
        {
          'at': '2026-12-03T12:01:00Z',
          'action': 'send_message',
          'sessionId': 's2',
          'provider': 'claude',
          'elapsedMs': 320,
          'ok': false,
          'error': 'rate limit',
        },
      ],
    });
    expect(snap.deviceName, 'Workstation');
    expect(snap.uptimeSec, 3665);
    expect(snap.activeRuns, 2);
    expect(snap.logs.length, 2);
    expect(snap.logs.first.ok, isTrue);
    expect(snap.logs.last.error, 'rate limit');
  });
}
