import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class WorkspacePrefs extends ChangeNotifier {
  WorkspacePrefs._();
  static final WorkspacePrefs instance = WorkspacePrefs._();

  static const _kPinnedProjects = 'meshdesk_pinned_projects';
  static const _kPinnedSessions = 'meshdesk_pinned_sessions';
  static const _kHiddenSessions = 'meshdesk_hidden_sessions';
  static const _kWatchedSessions = 'meshdesk_watched_sessions';

  bool _loaded = false;
  final Set<String> _pinnedProjects = {};
  final Set<String> _pinnedSessions = {};
  final Set<String> _hiddenSessions = {};
  final Set<String> _watchedSessions = {};

  Set<String> get pinnedProjects => _pinnedProjects;
  Set<String> get pinnedSessions => _pinnedSessions;
  Set<String> get hiddenSessions => _hiddenSessions;
  Set<String> get watchedSessions => _watchedSessions;

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    final prefs = await SharedPreferences.getInstance();
    _pinnedProjects.addAll(prefs.getStringList(_kPinnedProjects) ?? const []);
    _pinnedSessions.addAll(prefs.getStringList(_kPinnedSessions) ?? const []);
    _hiddenSessions.addAll(prefs.getStringList(_kHiddenSessions) ?? const []);
    _watchedSessions.addAll(prefs.getStringList(_kWatchedSessions) ?? const []);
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
    if (!_watchedSessions.remove(id)) _watchedSessions.add(id);
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_kWatchedSessions, _watchedSessions.toList());
  }

  Future<void> mergeWatchedFromSync(Iterable<String> ids) async {
    var added = false;
    for (final id in ids) {
      if (id.isNotEmpty && _watchedSessions.add(id)) added = true;
    }
    if (!added) return;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_kWatchedSessions, _watchedSessions.toList());
  }

  Future<void> hideSession(String id) async {
    _hiddenSessions.add(id);
    _pinnedSessions.remove(id);
    _watchedSessions.remove(id);
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_kHiddenSessions, _hiddenSessions.toList());
    await prefs.setStringList(_kPinnedSessions, _pinnedSessions.toList());
    await prefs.setStringList(_kWatchedSessions, _watchedSessions.toList());
  }

  Future<void> restoreAllHidden() async {
    _hiddenSessions.clear();
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kHiddenSessions);
  }
}
