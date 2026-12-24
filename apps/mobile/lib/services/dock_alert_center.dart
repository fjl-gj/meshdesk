import 'package:material_ui/material_ui.dart';

import 'task_outcome.dart';

/// Semantic event-driven notification state for the bottom floating dock.
/// Keeps the dock clean at rest and only highlights meaningful live events.
class DockAlertCenter extends ChangeNotifier {
  DockAlertCenter._();
  static final DockAlertCenter instance = DockAlertCenter._();

  Set<String> _offlineHostIds = const {};
  Set<String> _ackedHostIds = const {};

  Set<String> _issueRelayIds = const {};
  Set<String> _ackedRelayIds = const {};

  String? _availableUpdateTag;
  String? _ackedUpdateTag;

  int _runningCount = 0;
  final Map<(String?, String), TaskOutcome> _unreadDoneSessionIds = {};

  bool get hasHostWarning =>
      _offlineHostIds.any((id) => !_ackedHostIds.contains(id));

  bool get hasRelayWarning =>
      _issueRelayIds.any((id) => !_ackedRelayIds.contains(id));

  bool get hasUpdateNotice =>
      _availableUpdateTag != null && _availableUpdateTag != _ackedUpdateTag;

  String? get availableUpdateTag => _availableUpdateTag;

  int get runningSessionCount => _runningCount;
  int get unreadDoneCount => _unreadDoneSessionIds.length;
  bool isSessionUnread(String sessionId, {String? deviceId}) =>
      _unreadDoneSessionIds.containsKey((deviceId, sessionId));

  TaskOutcome? unreadOutcome(String? deviceId, String id) =>
      _unreadDoneSessionIds[(deviceId, id)];

  void forgetHost(String id) {
    final before = unreadDoneCount;
    _unreadDoneSessionIds.removeWhere((key, _) => key.$1 == id);
    if (before != unreadDoneCount) notifyListeners();
  }

  void reportHostOffline(Set<String> offlineIds) {
    final next = Set<String>.from(offlineIds);
    // Re-arm acked hosts that came back online so future drops alert again.
    _ackedHostIds = _ackedHostIds.intersection(next);
    if (_setEquals(_offlineHostIds, next)) return;
    _offlineHostIds = next;
    notifyListeners();
  }

  void reportRelayIssues(Set<String> issueIds) {
    final next = Set<String>.from(issueIds);
    _ackedRelayIds = _ackedRelayIds.intersection(next);
    if (_setEquals(_issueRelayIds, next)) return;
    _issueRelayIds = next;
    notifyListeners();
  }

  void reportUpdateAvailable(String? tag) {
    final clean = (tag == null || tag.trim().isEmpty) ? null : tag.trim();
    if (_availableUpdateTag == clean) return;
    _availableUpdateTag = clean;
    notifyListeners();
  }

  void updateRunningCount(int count) {
    final next = count < 0 ? 0 : count;
    if (_runningCount == next) return;
    _runningCount = next;
    notifyListeners();
  }

  void markSessionCompletedUnread(String sessionId, {
    String? deviceId, TaskOutcome outcome = TaskOutcome.succeeded,
  }) {
    if (sessionId.isEmpty) return;
    final key = (deviceId, sessionId);
    if (!outcome.notify) {
      markSessionRead(sessionId, deviceId: deviceId);
      return;
    }
    if (_unreadDoneSessionIds[key] != outcome) {
      _unreadDoneSessionIds[key] = outcome;
      notifyListeners();
    }
  }

  void markSessionRead(String sessionId, {String? deviceId}) {
    if (_unreadDoneSessionIds.remove((deviceId, sessionId)) != null) {
      notifyListeners();
    }
  }

  void markTabVisited(int tabIndex) {
    var changed = false;
    if (tabIndex == 1) {
      if (hasHostWarning) {
        _ackedHostIds = Set<String>.from(_offlineHostIds);
        changed = true;
      }
      if (hasRelayWarning) {
        _ackedRelayIds = Set<String>.from(_issueRelayIds);
        changed = true;
      }
    } else if (tabIndex == 3 && hasUpdateNotice) {
      _ackedUpdateTag = _availableUpdateTag;
      changed = true;
    }
    if (changed) notifyListeners();
  }

  bool _setEquals(Set<String> a, Set<String> b) =>
      a.length == b.length && a.containsAll(b);
}
