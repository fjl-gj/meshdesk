import 'dart:convert';

import 'package:cryptography/dart.dart';

import '../models/bridge_models.dart';
import '../models/remote_device.dart';

// The public IDs can survive a re-pair. Never put credentials, paths or
// session titles in browser state. Compute this once per immutable host.
final _bindings = Expando<String>();
String workspaceKey(List<Object?> parts) =>
    base64Url.encode(const DartSha256().hashSync(utf8.encode(jsonEncode(parts))).bytes);

String pairingKey(RemoteDevice host) => _bindings[host] ??= workspaceKey([
  host.id,
  host.clientDeviceId,
  host.sharedKey,
  if (!host.hasE2ee) host.endpoint,
]);

// Keep the exact path returned by Studio. No case folding, symlink resolution,
// or inference from a project name, a repository URL or the phone's OS.
bool isProjectDirectory(String dir) {
  if (dir.isEmpty || dir != dir.trim() || dir.contains('\x00')) return false;
  if (!dir.startsWith('/') && !RegExp(r'^(?:[A-Za-z]:[/\\]|\\\\[^\\]+\\[^\\]+)').hasMatch(dir)) {
    return false;
  }
  return !dir.split(RegExp(r'[/\\]')).any((s) => s == '.' || s == '..');
}

/// An older host can omit the runtime. An explicit, unrecognised runtime
/// must never be converted into the host's default or another runtime.
bool canCreateFromSession(AgentSession session) =>
    session.canCreateHere &&
    isProjectDirectory(session.workdir) &&
    (session.originForm.isEmpty || session.origin.isNotEmpty);

String sessionPinKey(String binding, AgentSession session) {
  final target = session.sendTarget;
  return 'session-v2-${workspaceKey([binding, target.workdir, target.providerId, target.originForm, target.canonicalSessionId])}';
}
