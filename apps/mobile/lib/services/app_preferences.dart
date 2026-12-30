import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum StartTabPref { auto, sessions, hosts }

class AppPreferences extends ChangeNotifier {
  AppPreferences._();
  static final AppPreferences instance = AppPreferences._();

  static const _kStartTab = 'meshdesk_pref_start_tab_v1';
  static const _kDefaultProjects = 'meshdesk_pref_default_projects_v1';
  static const _kSyncInterval = 'meshdesk_pref_sync_interval_v1';
  static const _kMsgLimit = 'meshdesk_pref_msg_limit_v1';
  static const _kBackgroundTasks = 'meshdesk_pref_background_tasks_v1';
  static const _kKeepWatching = 'meshdesk_pref_keep_watching_v1';
  static const _kTaskNotif = 'meshdesk_pref_task_notif_v1';
  static const _kHaptic = 'meshdesk_pref_haptic_v1';

  StartTabPref _startTab = StartTabPref.auto;
  bool _defaultProjectsView = true;
  int _syncIntervalSeconds = 10;
  int _initialMessageLimit = 5;
  bool _backgroundTasks = true;
  bool get backgroundTasks => _backgroundTasks;
  bool _keepWatching = false;
  bool get supportsIdleWatch => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  bool get keepWatching => supportsIdleWatch && _backgroundTasks && _keepWatching;
  bool _taskNotificationsEnabled = true;
  bool _hapticEnabled = true;

  StartTabPref get startTab => _startTab;
  bool get defaultProjectsView => _defaultProjectsView;
  int get syncIntervalSeconds => _syncIntervalSeconds;
  int get initialMessageLimit => _initialMessageLimit;
  bool get taskNotificationsEnabled => _taskNotificationsEnabled;
  bool get hapticEnabled => _hapticEnabled;

  void hapticSelection() {
    if (_hapticEnabled) HapticFeedback.selectionClick();
  }

  void hapticLight() {
    if (_hapticEnabled) HapticFeedback.lightImpact();
  }

  void hapticMedium() {
    if (_hapticEnabled) HapticFeedback.mediumImpact();
  }

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    _startTab = switch (prefs.getString(_kStartTab)) {
      'sessions' => StartTabPref.sessions,
      'hosts' => StartTabPref.hosts,
      _ => StartTabPref.auto,
    };
    _defaultProjectsView = prefs.getBool(_kDefaultProjects) ?? true;
    final iv = prefs.getInt(_kSyncInterval) ?? 10;
    _syncIntervalSeconds = (iv == 5 || iv == 10 || iv == 30) ? iv : 10;
    final lim = prefs.getInt(_kMsgLimit) ?? 5;
    _initialMessageLimit = (lim == 5 || lim == 15 || lim == 30) ? lim : 5;
    _backgroundTasks = prefs.getBool(_kBackgroundTasks) ?? true;
    _keepWatching = _backgroundTasks && (prefs.getBool(_kKeepWatching) ?? false);
    _taskNotificationsEnabled = prefs.getBool(_kTaskNotif) ?? true;
    _hapticEnabled = prefs.getBool(_kHaptic) ?? true;
    notifyListeners();
  }

  Future<void> update({
    StartTabPref? startTab,
    bool? defaultProjectsView,
    int? syncIntervalSeconds,
    int? initialMessageLimit,
    bool? backgroundTasks,
    bool? keepWatching,
    bool? taskNotificationsEnabled,
    bool? hapticEnabled,
  }) async {
    if (startTab != null) _startTab = startTab;
    if (defaultProjectsView != null) _defaultProjectsView = defaultProjectsView;
    if (syncIntervalSeconds != null) _syncIntervalSeconds = syncIntervalSeconds;
    if (initialMessageLimit != null) _initialMessageLimit = initialMessageLimit;
    if (backgroundTasks != null) _backgroundTasks = backgroundTasks;
    _keepWatching = _backgroundTasks && (keepWatching ?? _keepWatching);
    if (taskNotificationsEnabled != null) {
      _taskNotificationsEnabled = taskNotificationsEnabled;
    }
    if (hapticEnabled != null) _hapticEnabled = hapticEnabled;
    notifyListeners();

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kStartTab, _startTab.name);
    await prefs.setBool(_kDefaultProjects, _defaultProjectsView);
    await prefs.setInt(_kSyncInterval, _syncIntervalSeconds);
    await prefs.setInt(_kMsgLimit, _initialMessageLimit);
    await prefs.setBool(_kBackgroundTasks, _backgroundTasks);
    await prefs.setBool(_kKeepWatching, _keepWatching);
    await prefs.setBool(_kTaskNotif, _taskNotificationsEnabled);
    await prefs.setBool(_kHaptic, _hapticEnabled);
  }

  /// Clears cached session lists and input drafts without touching hosts, keys, or settings.
  Future<int> clearRuntimeCaches() async {
    final prefs = await SharedPreferences.getInstance();
    final keys = prefs.getKeys().where(
          (k) =>
              k.startsWith('meshdesk_sessions_') ||
              k.startsWith('meshdesk_draft_') ||
              k.startsWith('meshdesk_chat_snap_v1_') ||
              k.startsWith('meshdesk_turn_review_v1_') ||
              k == 'meshdesk_chat_snap_index_v1' ||
              k.startsWith('meshdesk_providers_'),
        );
    var removed = 0;
    for (final k in keys.toList()) {
      if (await prefs.remove(k)) removed++;
    }
    return removed;
  }
}
