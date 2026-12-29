import '../l10n/app_strings.dart';

enum TaskOutcome {
  succeeded,
  failed,
  rejected,
  cancelled,
  unknown;

  static TaskOutcome parse(String value) => switch (value) {
    'succeeded' => succeeded,
    'failed' => failed,
    'rejected' => rejected,
    'cancelled' => cancelled,
    _ => unknown,
  };

  // Rejection and cancellation are decisions, not completed work.
  bool get notify => this != rejected && this != cancelled;

  String get badge => switch (this) {
    failed => S.t('失败', 'Failed'),
    rejected => S.t('已拒绝', 'Rejected'),
    cancelled => S.t('已取消', 'Cancelled'),
    succeeded => S.t('刚完成', 'Done'),
    unknown => S.t('已结束', 'Ended'),
  };

  String message(String title) => switch (this) {
    succeeded => S.t('$title 已完成，点击查看结果', '$title completed — tap to review'),
    failed => S.t('$title 执行失败，点击查看详情', '$title failed — tap to inspect'),
    rejected => S.t('$title 审批已拒绝', '$title was rejected'),
    cancelled => S.t('$title 已取消', '$title was cancelled'),
    unknown => S.t('$title 已结束，点击查看详情', '$title ended — tap to inspect'),
  };
}

Set<String> backgroundTasksFor(
  Set<String> active,
  Set<String> starred, {
  required bool all,
}) => all ? active : active.intersection(starred);

/// One tracker per PC. Both the event stream and the periodic snapshot can
/// report the same turn. A late finish must never end a newer queued turn.
class TaskRuns {
  final _active = <String, String>{};
  int _revision = 0;
  int get revision => _revision;
  final _finished = <String>{};
  Set<String> get running => _active.keys.toSet();
  bool isRunning(String id) => _active.containsKey(id);

  bool start(String id, String runId) {
    if (runId.isNotEmpty && _finished.contains(runId)) return false;
    if (_active[id] == runId) return false;
    _active[id] = runId;
    _revision++;
    return true;
  }

  bool finish(String id, String runId) {
    final active = _active[id];
    if (active == null) return false;
    if (active.isNotEmpty && active != runId) return false;
    remove(id);
    remember(runId);
    return true;
  }

  void remember(String runId) {
    if (runId.isEmpty) return;
    _finished.add(runId);
    // Cover a complete Bridge replay plus overlapping live events.
    if (_finished.length > 512) _finished.remove(_finished.first);
  }

  /// Missing a start is normal during reconnect. Only a distinct terminal
  /// ID with a known outcome is sufficient evidence of a missed short turn.
  bool reconcile(String id, String runId, TaskOutcome outcome, {required bool baseline}) {
    if (runId.isNotEmpty && _finished.contains(runId)) return false;
    if (finish(id, runId)) return true;
    if (runId.isEmpty || outcome == TaskOutcome.unknown) return false;
    remember(runId);
    return !baseline;
  }

  // Losing the PC is not a terminal event. A fresh snapshot will establish
  // liveness again, or supply an identified outcome for reconciliation.
  void suspend() {
    if (_active.isNotEmpty) _revision++;
    _active.clear();
  }

  void remove(String id) {
    if (_active.remove(id) != null) _revision++;
  }

  void retain(Iterable<String> ids) {
    if (_active.isEmpty) return;
    final visible = ids.toSet();
    final size = _active.length;
    _active.removeWhere((id, _) => !visible.contains(id));
    if (size != _active.length) _revision++;
  }
}
