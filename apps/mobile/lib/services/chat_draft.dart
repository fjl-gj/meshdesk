import 'dart:convert';

import 'package:cryptography/dart.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/bridge_models.dart';
import '../models/remote_device.dart';

/// One verified composer. Aliases share the canonical chat, while a reused
/// public ID never carries text into a different project or source.
class ChatDraft {
  ChatDraft(this._prefs, RemoteDevice device, SessionTarget target)
    : key = keyFor(device, target),
      _persistent = device.clientDeviceId?.isNotEmpty == true {
    if (_persistent) _load();
  }

  static ({String text, bool chatOnly, List<String> copies}) _decode(Object? value) {
    const empty = (text: '', chatOnly: false, copies: <String>[]);
    if (value is! String) return empty;
    try {
      final fields = jsonDecode(value);
      if (fields is Map && fields['text'] is String) {
        final alternates = fields['alternates'];
        return (
          text: fields['text'] as String,
          chatOnly: fields['access'] != 'control',
          copies: alternates is List
              ? alternates.whereType<String>().where((s) => s.isNotEmpty).toList()
              : const <String>[],
        );
      }
    } on FormatException {
      // Never insert a damaged record or treat it as plain prompt text.
    }
    return empty;
  }

  void _load() {
    _dirty = false;
    _edited = false;
    final record = _decode(_saved = _prefs.get(key));
    text = record.text;
    chatOnly = record.chatOnly;
    _alternates
      ..clear()
      ..addAll(record.copies);
  }

  // A replacement credential may reuse both IDs. Keep the credential itself
  // out of preference names and encode every field with its boundary intact.
  static String keyFor(RemoteDevice device, SessionTarget target) {
    final identity = jsonEncode([
      device.id,
      device.clientDeviceId,
      device.sharedKey,
      target.providerId,
      target.workdir,
      target.originForm,
      target.canonicalSessionId,
    ]);
    final digest = const DartSha256().hashSync(utf8.encode(identity));
    return 'meshdesk_draft_v2_${base64Url.encode(digest.bytes)}';
  }

  final SharedPreferences _prefs;
  final String key;
  final bool _persistent;
  Object? _saved;
  bool _dirty = false;
  bool _edited = false;
  final _alternates = <String>[];
  String text = '';
  bool chatOnly = false;

  bool get changedElsewhere => _persistent && _prefs.get(key) != _saved;
  // A background receipt may add a recovery copy while the foreground
  // composer is being edited. Only this change can be merged before a tap
  // without asking the user to review a different prompt or access level.
  bool get onlyCopiesChanged {
    if (!changedElsewhere) return false;
    final before = _decode(_saved);
    final after = _decode(_prefs.get(key));
    return after.copies.isNotEmpty &&
        before.text == after.text &&
        before.chatOnly == after.chatOnly;
  }

  bool get hasAlternate => _alternates.isNotEmpty;
  bool get needsSave => _persistent && _dirty;

  // Reload the current value before editing a resumed route. A pending user
  // edit may be saved alongside it, but a stale clear or permission-only
  // update must never replace (or resurrect) another composer's text.
  void reconcile() {
    if (!changedElsewhere) return;
    final base = _decode(_saved);
    final edited = _edited;
    final local = text;
    final restricted = chatOnly;
    final additions = _dirty ? _alternates.where((s) => !base.copies.contains(s)).toList() : const <String>[];
    _load();
    // A background rejection can append a copy during the foreground
    // debounce. Only a different primary text conflicts with a local edit.
    // An explicit clear is an edit too. Never relax a newer restriction.
    if (edited && text == base.text) {
      edit(local, restrictToChat: restricted);
      _alternates.remove(local);
    } else if (edited && local != text) {
      keepCopy(local);
    } else if (restricted && text == local) {
      edit(text, restrictToChat: true);
    }
    for (final copy in additions) {
      keepCopy(copy);
    }
  }

  // A rejected turn can arrive after a newer edit, clear or send. Keep it
  // available for explicit recovery without taking over the current editor.
  void keepCopy(String value) {
    if (value.isEmpty || value == text || _alternates.contains(value)) return;
    _alternates.add(value);
    _dirty = true;
  }

  // Keep both versions in one scoped record. Switching is always explicit,
  // and a conflict copy is restored with chat access only.
  void switchAlternate() {
    if (!hasAlternate || changedElsewhere) return;
    final next = _alternates.removeAt(0);
    if (text.isNotEmpty && text != next && !_alternates.contains(text)) {
      _alternates.add(text);
    }
    edit(next, restrictToChat: true);
    _dirty = true;
  }

  // Editing an existing draft cannot raise its access. Clearing it completely
  // starts a fresh prompt with today's permissions.
  bool edit(String next, {required bool restrictToChat}) {
    final restricted = next.isNotEmpty && (chatOnly || restrictToChat);
    if (text == next && restricted == chatOnly) return false;
    if (text != next) _edited = true;
    text = next;
    chatOnly = restricted;
    _dirty = true;
    return true;
  }

  Future<bool> save() async {
    // SharedPreferences updates its cache synchronously. Compare before any
    // await so a late debounce/dispose cannot erase a newer alias's draft.
    if (!needsSave || changedElsewhere) return false;
    final encoded = text.isEmpty && !hasAlternate
        ? null
        : jsonEncode({
            'text': text,
            'access': chatOnly ? 'chat' : 'control',
            if (hasAlternate) 'alternates': _alternates,
          });
    final wasEdited = _edited;
    _dirty = false;
    _edited = false;
    _saved = encoded;
    try {
      final ok = await (encoded == null ? _prefs.remove(key) : _prefs.setString(key, encoded));
      if (ok) return _prefs.get(key) == encoded;
    } catch (_) {
      // Leave legacy recovery sources in place on a failed write.
    }
    if (_saved == encoded) {
      _dirty = true;
      _edited = _edited || wasEdited;
    }
    return false;
  }
}
