import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/bridge_models.dart';
import '../models/remote_device.dart';
import 'workspace_identity.dart';

class WorkspacePrefs extends ChangeNotifier {
  WorkspacePrefs._();
  static final WorkspacePrefs instance = WorkspacePrefs._();

  static const _kPinnedProjects = 'meshdesk_pinned_projects';
  static const _kPinnedSessions = 'meshdesk_pinned_sessions';
  static const _kHiddenSessions = 'meshdesk_hidden_sessions';
  static const _kWatchedSessions = 'meshdesk_watched_sessions';
  static const _pinOwner = 'meshdesk_legacy_pin_owner_';
  final _pinOwners = <String, String>{};

  static const _kUnwatched = 'meshdesk_unwatched_sessions';
  final Set<String> _unwatched = {};
  Future<void>? _loading;
  final Set<String> _pinnedProjects = {};
  final Set<String> _pinnedSessions = {};
  final Set<String> _hiddenSessions = {};
  final Set<String> _watchedSessions = {};

  Set<String> get pinnedProjects => _pinnedProjects;
  Set<String> get pinnedSessions => _pinnedSessions;
  Set<String> get hiddenSessions => _hiddenSessions;
  Set<String> get watchedSessions => _watchedSessions;

  Future<void> ensureLoaded() => _loading ??= _load();

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    _pinnedProjects.addAll(prefs.getStringList(_kPinnedProjects) ?? const []);
    _pinnedSessions.addAll(prefs.getStringList(_kPinnedSessions) ?? const []);
    for (final key in prefs.getKeys().where((key) => key.startsWith(_pinOwner))) {
      final owner = prefs.get(key);
      if (owner is String) _pinOwners[key.substring(_pinOwner.length)] = owner;
    }
    _hiddenSessions.addAll(prefs.getStringList(_kHiddenSessions) ?? const []);
    _unwatched.addAll(prefs.getStringList(_kUnwatched) ?? const []);
    _watchedSessions.addAll(prefs.getStringList(_kWatchedSessions) ?? const []);
    _watchedSessions.removeAll(_unwatched);
    notifyListeners();
  }

  bool isProjectPinned(String name) => _pinnedProjects.contains(name);
  bool isSessionPinned(String id) => _pinnedSessions.contains(id);
  bool isSessionHidden(String id) => _hiddenSessions.contains(id);
  bool isSessionWatched(String id) => _watchedSessions.contains(id);

  Future<void> togglePinProject(String name) async {
    if (!_pinnedProjects.remove(name)) _pinnedProjects.add(name);
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_kPinnedProjects, _pinnedProjects.toList());
  }

  Future<void> togglePinSession(String id) async {
    if (!_pinnedSessions.remove(id)) _pinnedSessions.add(id);
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_kPinnedSessions, _pinnedSessions.toList());
  }

  Future<void> toggleWatchSession(String id) async {
    await ensureLoaded();
    if (_watchedSessions.remove(id)) {
      _unwatched.add(id);
    } else {
      _unwatched.remove(id);
      _watchedSessions.add(id);
    }
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_kUnwatched, _unwatched.toList());
    await prefs.setStringList(_kWatchedSessions, _watchedSessions.toList());
  }

  Future<void> mergeWatchedFromSync(Iterable<String> ids) async {
    await ensureLoaded();
    var added = false;
    for (final id in ids) {
      if (id.isNotEmpty && !_unwatched.contains(id) && !_hiddenSessions.contains(id) && _watchedSessions.add(id)) added = true;
    }
    if (!added) return;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_kWatchedSessions, _watchedSessions.toList());
  }

  Future<void> mergePins(Iterable<String> sessions, Iterable<String> projects) async {
    await ensureLoaded();
    _pinnedSessions.addAll(sessions.where((s) => !_hiddenSessions.contains(s)));
    _pinnedProjects.addAll(projects);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_kPinnedSessions, _pinnedSessions.toList());
    await prefs.setStringList(_kPinnedProjects, _pinnedProjects.toList());
    notifyListeners();
  }

  Future<void> hideSession(String id, {String? pin}) async {
    _hiddenSessions.add(id);
    _pinnedSessions.remove(id);
    if (pin != null) _pinnedSessions.remove(pin);
    _watchedSessions.remove(id);
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_kHiddenSessions, _hiddenSessions.toList());
    await prefs.setStringList(_kPinnedSessions, _pinnedSessions.toList());
    await prefs.setStringList(_kWatchedSessions, _watchedSessions.toList());
  }

  // Old preferences did not carry a host. Only migrate when unambiguous.
  Future<void> migrateSingleHost(String deviceId) async {
    await ensureLoaded();
    final prefs = await SharedPreferences.getInstance();
    var changed = false;
    for (final entry in {
      _kPinnedSessions: _pinnedSessions, _kHiddenSessions: _hiddenSessions,
      _kWatchedSessions: _watchedSessions, _kUnwatched: _unwatched,
      _kPinnedProjects: _pinnedProjects,
    }.entries) {
      final old = entry.value.where((id) => !id.startsWith('host:')).toList();
      if (old.isEmpty) continue;
      entry.value.removeAll(old);
      entry.value.addAll(old.map(forDevice(deviceId).key));
      await prefs.setStringList(entry.key, entry.value.toList());
      changed = true;
    }
    if (changed) notifyListeners();
  }

  HostWorkspacePrefs forDevice(String? id) => HostWorkspacePrefs(this, id);

  // Older pins carry the host ID only. On the first replacement, reserve
  // them for their original pairing, without deleting the user's bookmarks.
  Future<void> retainLegacyPinOwner(RemoteDevice previous) async {
    await ensureLoaded();
    if (_pinOwners.containsKey(previous.id)) return;
    final binding = pairingKey(previous);
    _pinOwners[previous.id] = binding;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('$_pinOwner${previous.id}', binding);
  }

  Future<void> _migrateSession(String from, String to) async {
    if (from == to) return;
    final lists = {
      _kPinnedSessions: _pinnedSessions, _kHiddenSessions: _hiddenSessions,
      _kWatchedSessions: _watchedSessions, _kUnwatched: _unwatched,
    };
    final updated = <String>{};
    for (final e in lists.entries) {
      if (!e.value.remove(from)) continue;
      updated.add(e.key);
      // A later explicit opt-out or hide wins over the legacy watch state.
      if (e.key == _kUnwatched && _watchedSessions.contains(to)) continue;
      e.value.add(to);
    }
    if (updated.isEmpty) return;
    if ((_unwatched.contains(to) || _hiddenSessions.contains(to)) && _watchedSessions.remove(to)) {
      updated.add(_kWatchedSessions);
    }
    if (_hiddenSessions.contains(to) && _pinnedSessions.remove(to)) updated.add(_kPinnedSessions);
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    for (final key in updated) {
      await prefs.setStringList(key, lists[key]!.toList());
    }
  }

  Future<void> restoreHiddenFor(String prefix) async {
    _hiddenSessions.removeWhere((key) => key.startsWith(prefix));
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_kHiddenSessions, _hiddenSessions.toList());
  }

  Future<void> restoreAllHidden() async {
    _hiddenSessions.clear();
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kHiddenSessions);
  }
}

class HostWorkspacePrefs {
  HostWorkspacePrefs(this._prefs, String? id)
      : _prefix = id == null ? '' : 'host:${Uri.encodeComponent(id)}:';
  final WorkspacePrefs _prefs;
  final String _prefix;
  String key(String id) => '$_prefix$id';
  Set<String> _local(Set<String> values) => {
    for (final id in values)
      if (id.startsWith(_prefix)) id.substring(_prefix.length),
  };
  Set<String> get pinnedProjects => _local(_prefs.pinnedProjects);
  Set<String> get pinnedSessions => _local(_prefs.pinnedSessions);
  Set<String> get watchedSessions => _local(_prefs.watchedSessions);
  Set<String> get hiddenSessions => _local(_prefs.hiddenSessions);
  static final _legacy = RegExp(r'^agy_[a-zA-Z0-9][a-zA-Z0-9._-]*$');
  Set<String> get legacyAntigravityIds => {
    ...pinnedSessions, ...watchedSessions, ...hiddenSessions, ..._local(_prefs._unwatched),
  }..removeWhere((id) => !_legacy.hasMatch(id));
  Future<void> migrateSession(String from, String to) => _prefs._migrateSession(key(from), key(to));
  bool isSessionWatched(String id) => _prefs.isSessionWatched(key(id));
  bool isSessionHidden(String id) => _prefs.isSessionHidden(key(id));
  bool isSessionPinned(String id) => _prefs.isSessionPinned(key(id));
  bool ownsLegacyPins(RemoteDevice device) {
    final owner = _prefs._pinOwners[device.id];
    return owner == null || owner == pairingKey(device);
  }
  String? sessionPin(AgentSession session, RemoteDevice? device) {
    if (_prefs.pinnedSessions.isEmpty) return null;
    if (device != null) {
      final scoped = sessionPinKey(pairingKey(device), session);
      if (isSessionPinned(scoped)) return scoped;
      if (!ownsLegacyPins(device)) return null;
    }
    return isSessionPinned(session.id) ? session.id : null;
  }
  bool isProjectPinned(String name) => _prefs.isProjectPinned(key(name));
  Future<void> togglePinProject(String name) => _prefs.togglePinProject(key(name));
  Future<void> togglePinSession(String id) => _prefs.togglePinSession(key(id));
  Future<void> toggleWatchSession(String id) => _prefs.toggleWatchSession(key(id));
  Future<void> hideSession(String id, {String? pin}) =>
      _prefs.hideSession(key(id), pin: pin == null ? null : key(pin));
  Future<void> mergeWatchedFromSync(Iterable<String> ids) =>
      _prefs.mergeWatchedFromSync(ids.where((id) => id.isNotEmpty).map(key));
  Future<void> restoreAllHidden() => _prefs.restoreHiddenFor(_prefix);
}
