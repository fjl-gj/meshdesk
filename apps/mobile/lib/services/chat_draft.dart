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
    if (!_persistent) return;
    final value = _saved = _prefs.get(key);
    if (value is! String) return;
    try {
      final fields = jsonDecode(value);
      if (fields is Map && fields['text'] is String) {
        text = fields['text'] as String;
        chatOnly = fields['access'] != 'control';
      }
    } on FormatException {
      // Never insert a damaged record or treat it as plain prompt text.
    }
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
  String text = '';
  bool chatOnly = false;

  // Editing an existing draft cannot raise its access. Clearing it completely
  // starts a fresh prompt with today's permissions.
  bool edit(String next, {required bool restrictToChat}) {
    final restricted = next.isNotEmpty && (chatOnly || restrictToChat);
    if (text == next && restricted == chatOnly) return false;
    text = next;
    chatOnly = restricted;
    _dirty = true;
    return true;
  }

  Future<bool> save() async {
    // SharedPreferences updates its cache synchronously. Compare before any
    // await so a late debounce/dispose cannot erase a newer alias's draft.
    if (!_persistent || !_dirty || _prefs.get(key) != _saved) return false;
    final encoded = text.isEmpty
        ? null
        : jsonEncode({'text': text, 'access': chatOnly ? 'chat' : 'control'});
    _dirty = false;
    _saved = encoded;
    try {
      final ok = await (encoded == null ? _prefs.remove(key) : _prefs.setString(key, encoded));
      if (ok) return _prefs.get(key) == encoded;
    } catch (_) {
      // Leave legacy recovery sources in place on a failed write.
    }
    if (_saved == encoded) _dirty = true;
    return false;
  }
}
