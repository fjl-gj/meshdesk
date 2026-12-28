import 'package:flutter_test/flutter_test.dart';
import 'package:meshdesk_mobile/models/remote_device.dart';
import 'package:meshdesk_mobile/services/chat_draft.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final device = RemoteDevice(
    id: 'test-host',
    name: 'Studio',
    mode: ConnectionMode.directBridge,
    endpoint: 'https://example.invalid',
    clientDeviceId: 'paired-client',
    createdAt: DateTime.utc(2026),
  );
  late SharedPreferences prefs;
  ChatDraft read({String origin = 'desktop'}) => ChatDraft(prefs, device, (
    providerId: 'codex',
    workdir: '/project',
    originForm: origin,
    canonicalSessionId: 'thread',
    projectAccess: 'control',
  ));

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  for (final input in ['new text', '']) {
    test('copy-only update during a local ${input.isEmpty ? "clear" : "edit"} preserves intent', () async {
      final seed = read()..edit('previous', restrictToChat: false);
      expect(await seed.save(), isTrue);
      final active = read()..edit(input, restrictToChat: false);
      final background = read()
        ..edit('previous', restrictToChat: true)
        ..keepCopy('refused');
      expect(await background.save(), isTrue);
      expect(await active.save(), isFalse);
      active.reconcile();
      expect(active.text, input);
      expect(active.chatOnly, input.isNotEmpty);
      expect(await active.save(), isTrue);
      final reopened = read();
      expect(reopened.text, input);
      expect(reopened.chatOnly, input.isNotEmpty);
      expect(read(origin: 'cli').hasAlternate, isFalse);
      reopened.switchAlternate();
      expect(reopened.text, 'refused');
      expect(reopened.chatOnly, isTrue);
      expect(reopened.hasAlternate, input.isNotEmpty);
    });
  }

  test('independent rejected copies merge without resurrecting consumed copies', () async {
    final first = read()..keepCopy('first');
    final second = read()..keepCopy('second');
    expect(await first.save(), isTrue);
    second.reconcile();
    expect(await second.save(), isTrue);
    final late = read()..keepCopy('third');
    final active = read()..switchAlternate();
    expect(active.text, 'first');
    active.edit('', restrictToChat: false);
    expect(await active.save(), isTrue);
    late.reconcile();
    expect(await late.save(), isTrue);
    final reopened = read();
    for (final text in ['second', 'third']) {
      reopened.switchAlternate();
      expect(reopened.text, text);
      expect(reopened.chatOnly, isTrue);
      reopened.edit('', restrictToChat: false);
    }
    expect(reopened.hasAlternate, isFalse);
  });

  test('a real primary edit still wins over a stale clear despite a late copy', () async {
    final original = read()..edit('original', restrictToChat: false);
    expect(await original.save(), isTrue);
    final stale = read()
      ..edit('', restrictToChat: false)
      ..keepCopy('refused');
    final other = read()..edit('newer', restrictToChat: true);
    expect(await other.save(), isTrue);
    stale.reconcile();
    expect(await stale.save(), isTrue);
    final reopened = read();
    expect(reopened.text, 'newer');
    expect(reopened.chatOnly, isTrue);
    reopened.switchAlternate();
    expect(reopened.text, 'refused');
    expect(reopened.chatOnly, isTrue);
  });
}
