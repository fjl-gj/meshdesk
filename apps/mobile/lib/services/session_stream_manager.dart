import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../l10n/app_strings.dart';
import '../models/bridge_models.dart';
import '../models/mobile_image_prompt.dart';
import 'app_preferences.dart';
import 'chat_draft.dart';
import 'direct_bridge_client.dart';
import 'dock_alert_center.dart';
import 'task_outcome.dart';
import 'native_bridge.dart';
import 'voice_service.dart';
import 'workspace_prefs.dart';

class ToolTraceStep {
  const ToolTraceStep({required this.toolName, required this.detail, required this.timestamp});

  final String toolName;
  final String detail;
  final DateTime timestamp;
}

class QueuedPrompt {
  const QueuedPrompt({
    required this.id,
    required this.rawText,
    this.image,
    this.target,
    this.model,
    this.reasoningEffort,
    this.canRemove = true,
    this.interrupted = false,
    this.wasRunning = false,
    required this.createdAt,
  });

  final String id;
  final String rawText;
  final PickedImage? image;
  final SessionTarget? target;
  final String? model;
  final String? reasoningEffort;
  final bool canRemove;
  final bool interrupted;
  final bool wasRunning;
  final DateTime createdAt;

  String get preview {
    final t = rawText.trim().replaceAll('\n', ' ');
    if (image != null && t.isEmpty) return '[图片: ${image!.name}]';
    if (image != null) return '[图片] $t';
    return t;
  }
}

typedef _ImageReceipt = ({String path, Stopwatch age});

// Only the exact interrupted queue item can reuse its confirmed upload.
// Keep the remote path out of drafts, preferences and the queue model.
typedef _ImageAttempt = ({
  String key,
  String sessionId,
  String userId,
  String replyId,
  _ImageReceipt? receipt,
});

class _SessionTick extends ValueNotifier<int> {
  _SessionTick() : super(0);
  bool get observed => hasListeners;
}

// An upload is not acceptance of the message that references it. Keep the
// original caption and bytes together, never the host's temporary file path.
class DraftCopy {
  const DraftCopy(this.text, [this.image]);
  final String text;
  final PickedImage? image;
}

// One editor owns the photo until it is sent, removed or returned for
// manual recovery. A parked photo keeps its own caption when the editor
// switches sessions or reconciles another page's text.
class ComposerImage {
  ComposerImage._(this._target, this.image, this.text, this.chatOnly);
  final SessionTarget _target;
  final PickedImage image;
  String text;
  bool chatOnly;
  bool parked = false;
}

// A dispatch can outlive its view. Receipts are never queued for execution.
class _DraftReceipt {
  _DraftReceipt(this.key, this.target, {this.pending});
  final String key;
  final SessionTarget target;
  DraftCopy? pending;
  DraftCopy? recovery;
  StreamSubscription<BridgeStreamEvent>? detached;
  Timer? deadline;

  void cancel() {
    pending = null;
    recovery = null;
    deadline?.cancel();
    deadline = null;
    unawaited(detached?.cancel());
    detached = null;
  }
}

class ActiveSessionState {
  ActiveSessionState();

  final List<ChatMessage> messages = [];
  final List<ArtifactItem> artifacts = [];
  final Map<String, List<ToolTraceStep>> toolTraces = {};
  final Map<String, StringBuffer> thoughts = {};
  final List<QueuedPrompt> queue = [];
  final List<ServerQueuedTurn> serverQueue = [];
  bool get hasPendingServerTurns => serverQueue.any((q) => !q.interrupted);
  final _tick = _SessionTick();
  ValueNotifier<int> get tick => _tick;
  bool get observed => _tick.observed;

  List<QueuedPrompt> get combinedQueue => [
    for (final sq in serverQueue)
      QueuedPrompt(
        id: 'srv:${sq.id}',
        canRemove: sq.id.isNotEmpty && sq.canRemove == true,
        interrupted: sq.interrupted,
        wasRunning: sq.wasRunning,
        rawText: switch (sq.source) {
          'telegram' => '[Telegram] ${sq.prompt}',
          'weixin' => '[微信] ${sq.prompt}',
          'desktop' => '[桌面] ${sq.prompt}',
          _ => sq.prompt,
        },
        createdAt: DateTime.now(),
      ),
    ...queue,
  ];
  DateTime lastTouched = DateTime.now();
  bool loadedOnce = false;
  bool streaming = false;
  bool _sendsCompletion = false;
  Object? _pendingCancel;
  String _stopRequestedRun = '';
  // The server history may contain only the question. A local stop result
  // belongs to this device/session and run, never to the next assistant reply.
  final _stopNotices = <String, ChatMessage>{};
  final _stopAnchors = <String, String>{};
  bool isStopNotice(ChatMessage message) => _stopNotices.containsValue(message);
  (String, String, String, String)? _stopScope;

  // A public ID can be rebound while an older route is still mounted.
  // The old route must neither read nor pause the replacement's stream.
  bool replaced(AgentSession session) =>
      _stopScope != null && _stopScope != session.sendTarget.scope;

  bool requiresRecheck(AgentSession session) =>
      replaced(session) ||
      (_lastSession != null && _lastSession!.projectAccess != session.projectAccess);

  bool acceptsInput(AgentSession session) =>
      session.canSend &&
      !replaced(session) &&
      _lastSession?.canSend != false &&
      accessFailure == null;

  void _bindSession(AgentSession session) {
    final scope = session.sendTarget.scope;
    if (!session.canSend || _stopScope != scope) _clearStops();
    _stopScope = scope;
    _lastSession = session;
  }

  void _clearStops() {
    _pendingCancel = null;
    _stopRequestedRun = '';
    _stopScope = null;
    if (_stopNotices.isNotEmpty) messages.removeWhere(isStopNotice);
    _stopNotices.clear();
    _stopAnchors.clear();
  }

  void _restoreStopNotices() {
    if (_stopNotices.isEmpty) return;
    // A newer Studio persists terminal receipts. Replace a local fallback
    // only when this exact run is in the verified history, not on idle.
    for (final reply in messages.toList()) {
      if (reply.role != 'assistant' || reply.outcome.isEmpty || reply.runId.isEmpty ||
          reply.id.startsWith('opt_') || reply.content.trim().isEmpty) {
        continue;
      }
      final notice = _stopNotices.remove(reply.runId);
      if (notice != null) {
        messages.remove(notice);
        _stopAnchors.remove(notice.id);
      }
    }
    for (final notice in _stopNotices.values) {
      if (messages.any((m) => m.id == notice.id)) continue;
      // Legacy replies may omit timestamps. Anchor the notice to the
      // persisted question when it replaces the optimistic user bubble.
      final anchor = _stopAnchors[notice.id];
      var index = messages.lastIndexWhere((m) =>
          anchor != null ? m.id == anchor : m.role == 'user' && !m.createdAt.isAfter(notice.createdAt));
      if (index < 0 && anchor == null) {
        index = messages.lastIndexWhere((m) => m.role == 'user');
      }
      if (index >= 0 && messages[index].id.isNotEmpty && !messages[index].id.startsWith('opt_')) {
        _stopAnchors[notice.id] = messages[index].id;
      }
      messages.insert(index < 0 ? messages.length : index + 1, notice);
    }
  }

  bool get cancelling => liveRunId.isNotEmpty && _stopRequestedRun == liveRunId;
  String liveRunId = '';
  // A refresh may change ownership while a stop is awaiting its HTTP reply.
  bool _cancelAllowed = false;
  bool get canCancel => _cancelAllowed && !cancelling;
  set canCancel(bool allowed) => _cancelAllowed = allowed;
  // Earlier development builds already provided precise controls without
  // advertising a version. Missing identifiers or rights never imply consent.
  bool get needsControlUpgrade {
    final full = _lastSession;
    if (full == null || !full.canSend || (full.taskControlVersion ?? 0) >= 2) return false;
    return ((!full.supportsRunControl || liveRunId.isEmpty) &&
            (full.running || (streaming && !_submitting))) ||
        serverQueue.any((q) => q.canRemove == null || q.id.isEmpty);
  }
  bool _submitting = false;
  _DraftReceipt? _firstReceipt;
  // Only the pre-dispatch upload can go directly into the interrupted queue.
  QueuedPrompt? _uploading;
  Object? accessFailure;
  Object? _pendingDispatch;
  bool get _queuePending => _pendingDispatch != null;
  int recoveryEpoch = 0;
  int startIndex = 0;
  int totalMessages = 0;
  bool hasMore = false;
  String? statusHint;
  DirectBridgeClient? _lastClient;
  AgentSession? _lastSession;
  StreamSubscription<BridgeStreamEvent>? _sub;
  String? _assistantId;
  Timer? _retryTimer;
  VoidCallback? _retryStream;
  bool _reconciling = false;
  bool _unconfirmed = false;
  bool get needsResultCheck => _unconfirmed && !streaming && !recovering;
  bool get queueDispatchBlocked => streaming || recovering || needsResultCheck;

  void _markUnconfirmed() {
    _unconfirmed = true;
    canCancel = false;
    statusHint = S.t('执行结果未确认，请刷新会话', 'Result unconfirmed. Refresh the session.');
  }

  // The gap between a lost stream and its first replay frame is not idle.
  bool get recovering => _retryStream != null || _reconciling || (_sub != null && !streaming);

  void _clearRecovery() {
    _retryTimer?.cancel();
    _retryTimer = null;
    _retryStream = null;
    _reconciling = false;
    _unconfirmed = false;
    _assistantId = null;
  }

  Timer? _throttleTimer;
  bool _dirty = false;
}

enum LocalTaskState { reconnecting, unconfirmed, interrupted, queued }

class SessionStreamManager extends ChangeNotifier {
  SessionStreamManager._();
  static final SessionStreamManager instance = SessionStreamManager._();
  static final _byHost = <String, SessionStreamManager>{};

  /// Bridge session ids belong to a single host, including queued prompts.
  static SessionStreamManager forDevice(String? id) =>
      id == null ? instance : _byHost.putIfAbsent(id, SessionStreamManager._);

  bool _released = false;
  bool get released => _released;

  // Stop the phone-side subscriptions and retries without cancelling a PC task.
  static void release(String id) {
    final manager = _byHost.remove(id);
    if (manager == null) return;
    manager._released = true;
    for (final receipt in manager._receipts) {
      receipt.cancel();
    }
    manager._receipts.clear();
    manager._composerImages.clear();
    unawaited(manager._draftChanges.close());
    for (final state in manager._states.values.toList()) {
      state.recoveryEpoch++;
      state._clearRecovery();
      state._throttleTimer?.cancel();
      unawaited(state._sub?.cancel());
      state._sub = null;
      state.streaming = false;
      state.statusHint = null;
      state._sendsCompletion = false;
      state._submitting = false;
      state.liveRunId = '';
      state.queue.clear();
      state._uploading = null;
      state._lastClient = null;
      state._lastSession = null;
      state._clearStops();
      state.messages.clear();
      state.artifacts.clear();
      state.thoughts.clear();
      state.toolTraces.clear();
      state.serverQueue.clear();
      state.canCancel = false;
      state.tick.value++;
    }
    manager._states.clear();
    manager.activeVisibleSessionId = null;
    manager._visibleOwner = null;
    manager._syncStreamingIds();
  }

  static void clearInactiveHistory() {
    for (final manager in [instance, ..._byHost.values]) {
      manager._states.removeWhere((id, state) {
        if (state.streaming ||
            state.recovering ||
            state.queue.isNotEmpty ||
            state.serverQueue.isNotEmpty ||
            id == manager.activeVisibleSessionId ||
            state.observed) {
          return false;
        }
        state._throttleTimer?.cancel();
        state.tick.dispose();
        return true;
      });
    }
  }

  static const int _maxCachedSessions = 15;

  final Map<String, ActiveSessionState> _states = {};
  final _receipts = <_DraftReceipt>{};
  final _imageAttempts = Expando<_ImageAttempt>();
  final _composerImages = <(Object, String), ComposerImage>{};
  final _draftChanges = StreamController<String>.broadcast();
  Stream<String> get draftChanges => _draftChanges.stream;

  // Aliases can have distinct public IDs and independent session ticks.
  // Wake only a composer with the same pairing and canonical draft key.
  void notifyDraftCopy(String key) {
    if (!_released) _draftChanges.add(key);
  }

  final ValueNotifier<Set<String>> streamingIdsNotifier = ValueNotifier<Set<String>>(const {});
  String? activeVisibleSessionId;
  Object? _visibleOwner;

  bool isVisible(Object owner) => identical(_visibleOwner, owner);

  void showSession(Object owner, String id) {
    if (_released) return;
    _visibleOwner = owner;
    activeVisibleSessionId = id;
  }

  void hideSession(Object owner) {
    if (!isVisible(owner)) return;
    _visibleOwner = null;
    activeVisibleSessionId = null;
  }
  bool appInBackground = false;
  bool _networkAvailable = true;

  // A changed Android path can leave a healthy-looking socket silent until
  // the heartbeat deadline. Reattach confirmed turns and pending GETs. A POST
  // waiting for its first acknowledgement must keep its receipt listener.
  void networkChanged({required bool available}) {
    _networkAvailable = available;
    for (final st in _states.values.toList()) {
      final retry = st._retryStream;
      if (retry != null) {
        st._retryTimer?.cancel();
        if (available) st._retryTimer = Timer(Duration.zero, retry);
        continue;
      }
      final client = st._lastClient;
      final session = st._lastSession;
      final assistantId = st._assistantId;
      final sub = st._sub;
      if (st._submitting || (st.streaming && st.liveRunId.isEmpty) ||
          sub == null || client == null || session == null || assistantId == null) {
        continue;
      }
      st._sub = null;
      st.streaming = st._sendsCompletion = false;
      _scheduleStreamRecovery(
        client: client,
        session: session,
        existingAssistantId: assistantId,
        attempt: 1,
      );
      unawaited(sub.cancel());
      _syncStreamingIds();
    }
  }

  ActiveSessionState stateOf(String sessionId) {
    final st = _states.putIfAbsent(sessionId, ActiveSessionState.new);
    st.lastTouched = DateTime.now();
    _evictIfNeeded();
    return st;
  }

  Listenable notifierFor(String sessionId) => stateOf(sessionId).tick;

  bool isStreaming(String sessionId) => _states[sessionId]?.streaming == true;

  // Browsing the catalog must not create a state per row or refresh the LRU.
  // A recycled public ID also must not inherit another project's queue.
  LocalTaskState? localTaskState(AgentSession session) {
    final st = _states[session.id];
    if (st == null || st._lastSession == null || st.requiresRecheck(session) ||
        st.accessFailure != null || !session.canView) {
      return null;
    }
    if (st.needsResultCheck) return LocalTaskState.unconfirmed;
    if (st.recovering) return LocalTaskState.reconnecting;
    if (!session.canSend) return null;
    if (st.queue.any((q) => q.interrupted) || st.serverQueue.any((q) => q.interrupted)) {
      return LocalTaskState.interrupted;
    }
    return st.queue.isNotEmpty || st.hasPendingServerTurns ? LocalTaskState.queued : null;
  }
  bool sendsCompletion(String sessionId) => _states[sessionId]?._sendsCompletion == true;

  Set<String> get streamingSessionIds =>
      _states.entries.where((e) => e.value.streaming).map((e) => e.key).toSet();

  void _syncStreamingIds() {
    final next = streamingSessionIds;
    final prev = streamingIdsNotifier.value;
    if (next.length != prev.length || !next.containsAll(prev)) {
      streamingIdsNotifier.value = next;
    }
  }

  void _emitSession(String sessionId, {bool immediate = true}) {
    final st = _states[sessionId];
    if (st == null) return;
    st.lastTouched = DateTime.now();
    if (immediate) {
      st._throttleTimer?.cancel();
      st._throttleTimer = null;
      st._dirty = false;
      st.tick.value++;
      notifyListeners();
      return;
    }
    st._dirty = true;
    if (st._throttleTimer != null) return;
    st._throttleTimer = Timer(const Duration(milliseconds: 65), () {
      st._throttleTimer = null;
      if (!st._dirty) return;
      st._dirty = false;
      st.tick.value++;
    });
  }

  void _evictIfNeeded() {
    if (_states.length <= _maxCachedSessions) return;
    final candidates =
        _states.entries
            .where(
              (e) =>
                  !e.value.streaming &&
                  !e.value.recovering &&
                  !e.value.observed &&
                  e.value.queue.isEmpty &&
                  e.key != activeVisibleSessionId,
            )
            .toList()
          ..sort((a, b) => a.value.lastTouched.compareTo(b.value.lastTouched));
    for (final e in candidates) {
      if (_states.length <= _maxCachedSessions) break;
      e.value._throttleTimer?.cancel();
      e.value.tick.dispose();
      _states.remove(e.key);
    }
  }

  void seedHistory(
    String sessionId,
    List<ChatMessage> messages,
    List<ArtifactItem> artifacts, {
    int? startIndex,
    int? totalMessages,
    bool? hasMore,
  }) {
    final st = stateOf(sessionId);
    final unchanged = st.loadedOnce &&
        !st.streaming && st.messages.length == messages.length &&
        _sameFiles(st.artifacts, artifacts) &&
        messages.asMap().entries.every((e) => st.messages[e.key].sameDetails(e.value));

    st.loadedOnce = true;
    st.artifacts
      ..clear()
      ..addAll(artifacts);
    if (!st.streaming) {
      st.messages
        ..clear()
        ..addAll(messages);
      st._restoreStopNotices();
      if (startIndex != null) st.startIndex = startIndex;
      if (totalMessages != null) st.totalMessages = totalMessages;
      if (hasMore != null) st.hasMore = hasMore;
    }
    if (!unchanged) {
      _emitSession(sessionId, immediate: true);
    }
  }

  void prependOlderHistory(
    String sessionId,
    List<ChatMessage> older, {
    required int startIndex,
    required int totalMessages,
    required bool hasMore,
  }) {
    final st = stateOf(sessionId);
    final existingIds = st.messages.map((m) => m.id).toSet();
    final fresh = older.where((m) => !existingIds.contains(m.id)).toList();
    if (fresh.isNotEmpty) {
      st.messages.insertAll(0, fresh);
    }
    st.startIndex = startIndex;
    st.totalMessages = totalMessages;
    st.hasMore = hasMore;
    _emitSession(sessionId, immediate: true);
  }

  static bool _isOptimisticId(String id) => id.startsWith('opt_u_') || id.startsWith('opt_a_');

  static bool _sameFiles(List<ArtifactItem> current, List<ArtifactItem> next) =>
      current.length == next.length &&
      next.asMap().entries.every((e) => current[e.key].sameFile(e.value));

  bool mergeTailHistory(
    String sessionId,
    List<ChatMessage> tail,
    List<ArtifactItem> artifacts, {
    required int totalMessages,
  }) {
    final st = stateOf(sessionId);
    if (st.streaming) return false;
    var changed = !_sameFiles(st.artifacts, artifacts);
    st.artifacts
      ..clear()
      ..addAll(artifacts);
    if (tail.isNotEmpty) {
      final existingReal = st.messages
          .where((m) => !_isOptimisticId(m.id))
          .map((m) => m.id)
          .toSet();
      final hasNewServerMsg =
          tail.any((m) => !existingReal.contains(m.id)) || totalMessages > st.totalMessages;
      if (hasNewServerMsg) {
        final beforeLen = st.messages.length;
        st.messages.removeWhere((m) => _isOptimisticId(m.id));
        if (st.messages.length != beforeLen) changed = true;
      }
    }
    for (final m in tail) {
      final idx = st.messages.indexWhere((e) => e.id == m.id);
      if (idx >= 0) {
        final cur = st.messages[idx];
        if (!cur.sameDetails(m)) {
          st.messages[idx] = m;
          changed = true;
        }
      } else {
        st.messages.add(m);
        changed = true;
      }
    }
    if (totalMessages > st.totalMessages) {
      st.totalMessages = totalMessages;
    }
    if (changed) {
      st._restoreStopNotices();
      _emitSession(sessionId, immediate: true);
    }
    return changed;
  }

  void dismissStopNotice(String sessionId, ChatMessage notice) {
    final st = _states[sessionId];
    if (st == null || !st.isStopNotice(notice)) return;
    st._stopNotices.removeWhere((_, m) => identical(m, notice));
    st._stopAnchors.remove(notice.id);
    st.messages.remove(notice);
    _emitSession(sessionId);
  }

  Future<bool> stop(String sessionId, {DirectBridgeClient? client, String? expectedRunId}) async {
    final st = _states[sessionId];
    if (_released ||
        st == null ||
        st.cancelling ||
        (expectedRunId != null && (expectedRunId.isEmpty || st.liveRunId != expectedRunId))) {
      return false;
    }
    final epoch = st.recoveryEpoch;
    final subscription = st._sub;
    final runId = st.liveRunId;
    if (client != null) {
      if (!st.canCancel || runId.trim().isEmpty) return false;
      // The stream can reconnect, finish, or roll over before the POST returns.
      // Record the intent on the run, not on the lifetime of this subscription.
      final pending = st._pendingCancel = Object();
      st._stopRequestedRun = runId;
      _emitSession(sessionId, immediate: true);
      var accepted = false;
      try {
        accepted = await client.cancelSession(sessionId, runId: runId);
      } catch (_) {
        // Leave a newer task or an already reconciled result untouched.
      }
      if (_released || _states[sessionId] != st || st._pendingCancel != pending) return accepted;
      st._pendingCancel = null;
      if (st._stopRequestedRun != runId) return accepted;
      if (!accepted) {
        st._stopRequestedRun = '';
        _emitSession(sessionId, immediate: true);
        return false;
      }
    }
    if (_released ||
        st.recoveryEpoch != epoch ||
        st._sub != subscription ||
        st.liveRunId != runId) {
      return true;
    }
    if (client != null && subscription != null && st.streaming) {
      // A successful stop request does not establish the provider's outcome.
      // Keep this exact subscription for its final event, including errors.
      st.statusHint = S.t('已请求停止，等待任务结果…', 'Stop requested. Waiting for the result…');
      _emitSession(sessionId, immediate: true);
      return true;
    }
    st.recoveryEpoch++;
    st._clearRecovery();
    unawaited(st._sub?.cancel());
    st._sub = null;
    st.streaming = false;
    st.canCancel = false;
    st.liveRunId = '';
    st._submitting = false;
    st.statusHint = null;
    _syncStreamingIds();
    _emitSession(sessionId, immediate: true);
    return true;
  }

  // A policy change invalidates subscriptions and in-flight uploads
  // immediately. Never advance a pending queue until access is verified.
  void pauseSession(String id, {bool notify = true}) {
    final st = _states[id];
    if (st == null) return;
    st.recoveryEpoch++;
    st._clearRecovery();
    final first = st._firstReceipt;
    st._firstReceipt = null;
    if (first != null && _receipts.contains(first) && st._sub != null) {
      // Stop publishing immediately, but distinguish a late acceptance from
      // a refusal. Bound the wait to opening the POST and its first frame
      // (20s + 45s). Never keep a detached conversation stream running.
      first.detached = st._sub;
      first.deadline = Timer(const Duration(seconds: 65), () => _finishFirst(first, null));
    } else {
      unawaited(st._sub?.cancel());
    }
    st._sub = null;
    st.streaming = false;
    st._sendsCompletion = false;
    st.canCancel = false;
    st.liveRunId = '';
    st._submitting = false;
    st._pendingDispatch = null;
    final upload = st._uploading;
    st._uploading = null;
    if (upload != null) st.queue.insert(0, upload);
    st._lastSession = null;
    st._lastClient = null;
    st.statusHint = null;
    _syncStreamingIds();
    if (notify) _emitSession(id);
  }

  // Authorization is tied to the canonical target. A different project may
  // reuse the same public ID without acquiring the old project's replies.
  void forgetDraftReceipts(AgentSession session) {
    _discardReceipts(session.sendTarget.scope);
  }

  void _discardReceipts((String, String, String, String) scope) {
    _composerImages.removeWhere((slot, image) {
      if (image._target.scope != scope) return false;
      notifyDraftCopy(slot.$2);
      return true;
    });
    _receipts.removeWhere((r) {
      if (r.target.scope != scope) return false;
      if (r.recovery?.image != null) notifyDraftCopy(r.key);
      r.cancel();
      return true;
    });
  }

  // A run failure is evidence of acceptance. Never offer an accepted turn
  // or an authorization failure as a new draft, even before a policy refresh.
  bool _mayRecoverFirst(BridgeStreamEvent? event) =>
      event == null ||
      (event.runId.isEmpty &&
          event.outcome.isEmpty &&
          (event.type == 'error' || event.type == 'transport_lost') &&
          !const {401, 403, 404, 410}.contains(event.httpStatus));

  void _finishFirst(_DraftReceipt first, BridgeStreamEvent? event) {
    final draft = first.pending;
    if (draft == null || !_receipts.contains(first)) return;
    first.cancel();
    if (!_mayRecoverFirst(event)) {
      _receipts.remove(first);
      return;
    }
    first.recovery = draft;
    notifyDraftCopy(first.key);
  }

  bool _canRecover(AgentSession session) {
    final st = _states[session.id];
    return !_released && st != null && st._lastSession != null && st.acceptsInput(session);
  }

  // The owner is an opaque per-page token, never a reference to the widget.
  // The key also pins the pairing and the complete canonical session scope.
  ComposerImage? composerImage(Object owner, String? key) => _composerImages[(owner, key)];

  // Register before opening the native picker. A policy refresh can pause
  // the editor, but denial or unpairing cancels this exact selection even
  // if the user regains access before the picker returns.
  Future<bool> pickComposerImage(Object owner, AgentSession session, String key, String text,
      {required AgentSession? Function() editor}) async {
    if (!_canRecover(session)) return false;
    final target = session.sendTarget;
    final selection = _DraftReceipt(key, target);
    _receipts.add(selection);
    try {
      final image = await NativeBridge.pickImage();
      if (image == null || !_receipts.contains(selection)) return false;
      final current = editor();
      if (current == null || current.sendTarget.scope != target.scope) {
        selection.recovery = DraftCopy(text, image);
        notifyDraftCopy(key);
        return false;
      }
      // Like a photo already in the editor, keep it hidden while paused.
      // The editor only becomes usable after the same chat is verified.
      _storeImage(owner, key, ComposerImage._(target, image, text,
          target.projectAccess != 'control' || current.sendTarget.projectAccess != 'control'));
      return true;
    } finally {
      if (selection.recovery == null) _receipts.remove(selection);
    }
  }

  void attachImage(Object owner, AgentSession session, String key, PickedImage image,
      {required String text, required bool chatOnly}) {
    if (!_canRecover(session)) return;
    final target = session.sendTarget;
    _storeImage(owner, key, ComposerImage._(target, image, text, chatOnly || target.projectAccess != 'control'));
  }

  void _storeImage(Object owner, String key, ComposerImage photo) {
    final previous = _composerImages[(owner, key)];
    if (previous != null) _returnImage(key, previous);
    _composerImages[(owner, key)] = photo;
  }

  void removeImage(Object owner, String key) => _composerImages.remove((owner, key));

  // Pausing access hides the editor and blocks consumption, but leaves its
  // already verified photos intact. Explicit denial and unpairing clear them
  // immediately, so a late dispose cannot recreate a revoked draft.
  void closeImageEditor(Object owner) {
    _composerImages.removeWhere((slot, image) {
      if (!identical(slot.$1, owner)) return false;
      _returnImage(slot.$2, image);
      return true;
    });
  }

  void _returnImage(String key, ComposerImage image) {
    _receipts.add(_DraftReceipt(key, image._target)..recovery = DraftCopy(image.text, image.image));
    notifyDraftCopy(key);
  }

  // Keep image bytes in memory across route changes. Only the exact copy
  // presented to a verified composer can be consumed, once, on a user tap.
  DraftCopy? imageDraft(AgentSession session, String key, {DraftCopy? consume}) {
    if (_receipts.isEmpty || !_canRecover(session)) return null;
    final receipt = _receipts.where((r) =>
        r.recovery?.image != null && r.key == key && r.target.scope == session.sendTarget.scope).firstOrNull;
    final copy = receipt?.recovery;
    if (consume != null) {
      if (receipt == null || !identical(copy, consume)) return null;
      _receipts.remove(receipt);
      receipt.cancel();
      notifyDraftCopy(key);
    }
    return copy;
  }

  List<String> takeRecoveryDrafts(AgentSession session, String key) {
    if (_receipts.isEmpty || !_canRecover(session)) return const [];
    final copies = <String>[];
    _receipts.removeWhere((r) {
      final copy = r.recovery;
      if (copy == null || copy.image != null || r.key != key ||
          r.target.scope != session.sendTarget.scope) {
        return false;
      }
      copies.add(copy.text);
      return true;
    });
    return copies;
  }

  void revokeSession(String id, {Object? error}) {
    final scope = _states[id]?._stopScope;
    if (scope != null) _discardReceipts(scope);
    _resetSession(id, error: error);
  }

  void _resetSession(String id, {Object? error}) {
    final st = _states[id];
    if (st == null) return;
    pauseSession(id, notify: false);
    st.accessFailure = error;
    st._clearStops();
    st.messages.clear();
    st.artifacts.clear();
    st.toolTraces.clear();
    st.thoughts.clear();
    st.queue.clear();
    st.serverQueue.clear();
    st.loadedOnce = false;
    st.totalMessages = 0;
    st.hasMore = false;
    st.startIndex = 0;
    _syncStreamingIds();
    _emitSession(id, immediate: true);
  }

  void syncDetails(AgentSession full) {
    final st = stateOf(full.id);
    if (!full.canSend) forgetDraftReceipts(full);
    if (st.replaced(full)) {
      // An external index may reuse a session id in a different project.
      // Invalidate pending uploads, old subscriptions and local queue entries.
      _resetSession(full.id);
    }
    st.accessFailure = null;
    st._bindSession(full);
    // An old, empty tail does not settle a local reply. Wait for the host
    // history to replace that bubble or for a confirmed live turn.
    if (st.needsResultCheck &&
        (full.running || !st.messages.any((m) => m.id == st._assistantId))) {
      st._unconfirmed = false;
      st.statusHint = null;
    }
    // A disconnected subscription can miss the terminal event. The idle
    // snapshot (or a successor) alone cannot confirm how the stop ended.
    final stopped = st._stopRequestedRun;
    if (!st.streaming && stopped.isNotEmpty && (!full.running || full.runId != stopped)) {
      st._stopRequestedRun = '';
      final settled = full.messages.any(
        (m) => m.role == 'assistant' && m.runId == stopped && m.outcome.isNotEmpty && m.content.trim().isNotEmpty,
      );
      if (!settled) {
        st._stopNotices[stopped] = ChatMessage(
          id: 'stop_$stopped',
          role: 'error',
          content: S.t(
            '停止结果未确认，请在电脑端核对，避免重复执行。',
            'Stop unconfirmed. Check Studio before sending again.',
          ),
          createdAt: DateTime.now(),
        );
        st._restoreStopNotices();
      }
    }
    if (!st.streaming || (st.liveRunId.isNotEmpty && st.liveRunId == full.runId)) {
      st.liveRunId = full.running ? full.runId : '';
      st.canCancel = full.running &&
          full.canSend &&
          full.supportsRunControl &&
          st.liveRunId.isNotEmpty &&
          full.canCancel == true;
    }
    syncServerQueue(full.id, full.serverQueue);
    _emitSession(full.id, immediate: true);
  }

  void syncServerQueue(String sessionId, List<ServerQueuedTurn> items) {
    final st = stateOf(sessionId);
    final same =
        st.serverQueue.length == items.length &&
        List.generate(
          items.length,
          (i) =>
              st.serverQueue[i].id == items[i].id &&
              st.serverQueue[i].canRemove == items[i].canRemove &&
              st.serverQueue[i].interrupted == items[i].interrupted &&
              st.serverQueue[i].wasRunning == items[i].wasRunning,
        ).every((ok) => ok);
    if (same) return;
    st.serverQueue
      ..clear()
      ..addAll(items);
    _emitSession(sessionId, immediate: true);
  }

  Future<void> removeQueued(String sessionId, String queueId, {DirectBridgeClient? client}) async {
    final st = _states[sessionId];
    if (st == null) return;
    final epoch = st.recoveryEpoch;
    if (queueId.startsWith('srv:')) {
      final rawId = queueId.substring(4);
      if (rawId.isEmpty || !st.serverQueue.any((q) => q.id == rawId && q.canRemove == true)) {
        return;
      }
      final c = client ?? st._lastClient;
      if (c != null) {
        try {
          final updated = await c.deleteServerQueue(sessionId, qid: rawId);
          if (_released || st.recoveryEpoch != epoch) return;
          syncServerQueue(sessionId, updated);
        } catch (_) {
          if (!_released && st.recoveryEpoch == epoch) {
            _queueUnconfirmed(sessionId);
          }
        }
      }
      return;
    }
    st.queue.removeWhere((q) => q.id == queueId);
    _emitSession(sessionId, immediate: true);
  }

  Future<void> clearQueue(
    String sessionId, {
    DirectBridgeClient? client,
    List<QueuedPrompt>? visible,
  }) async {
    final st = _states[sessionId];
    if (_released || st == null) return;
    // A confirmation only covers items visible when it was opened. A later
    // arrival or a task owned by another device must survive the operation.
    final items = visible ?? st.combinedQueue;
    final epoch = st.recoveryEpoch;
    final local = items
        .where((q) => q.canRemove && !q.id.startsWith('srv:'))
        .map((q) => q.id)
        .toSet();
    st.queue.removeWhere((q) => local.contains(q.id));
    _emitSession(sessionId);
    for (final item in items) {
      if (_released || st.recoveryEpoch != epoch || _states[sessionId] != st) {
        return;
      }
      if (!item.canRemove || !item.id.startsWith('srv:')) continue;
      await removeQueued(sessionId, item.id, client: client);
    }
  }

  void _queueUnconfirmed(String id) {
    stateOf(id).statusHint = S.t('队列变更未确认，请刷新核对', 'Queue change unconfirmed. Refresh to check.');
    _emitSession(id, immediate: true);
  }

  Future<void> flushNextQueued(
    String sessionId, {
    DirectBridgeClient? client,
    String? expectedId,
  }) async {
    if (_released) return;
    final st = _states[sessionId];
    if (st == null || st.queueDispatchBlocked || st._queuePending || !_networkAvailable) return;
    if (expectedId != null) {
      final head = st.combinedQueue
          .where((q) => !q.id.startsWith('srv:') || !q.interrupted)
          .firstOrNull;
      if (head?.id != expectedId) return;
    }
    final c = client ?? st._lastClient;
    final epoch = st.recoveryEpoch;
    if (st.hasPendingServerTurns && c != null) {
      final head = st.serverQueue.firstWhere((q) => !q.interrupted);
      if (st._lastSession?.canControl != true || head.id.isEmpty || head.canRemove != true) {
        return;
      }
      final dispatch = st._pendingDispatch = Object();
      try {
        if (!await c.flushServerQueue(sessionId, qid: head.id) &&
            !_released &&
            st.recoveryEpoch == epoch) {
          _queueUnconfirmed(sessionId);
        }
      } finally {
        if (st._pendingDispatch == dispatch) st._pendingDispatch = null;
      }
      return;
    }
    if (st.queue.isEmpty) return;
    final session = st._lastSession;
    if (c == null || session == null || !session.canSend) return;
    final target = st.queue.first.target;
    if (target != null && target.scope != session.sendTarget.scope) return;
    final attempt = _imageAttempts[st.queue.first];
    if (attempt != null &&
        (attempt.sessionId != sessionId ||
            attempt.key != ChatDraft.keyFor(c.device, session.sendTarget))) {
      return;
    }
    final next = st.queue.removeAt(0);
    _emitSession(sessionId, immediate: true);
    await sendPrompt(
      client: c,
      session: session,
      rawText: next.rawText,
      queuedTarget: target,
      image: next.image,
      retryOf: next,
      model: next.model,
      reasoningEffort: next.reasoningEffort,
    );
  }

  bool _sameSession(AgentSession original, AgentSession full) =>
      full.canView && original.id == full.id && original.sendTarget.scope == full.sendTarget.scope;

  static bool invalidatesAccess(Object error) =>
      error is SessionAccessDenied ||
      (error is SessionRequestException &&
          const {401, 403, 404, 409, 410}.contains(error.statusCode));

  // Background queue/reconnect reads must enforce the exact same scope as
  // opening a chat, even if the project_access_changed event was missed.
  Future<AgentSession> _refreshDetails(
    DirectBridgeClient client,
    AgentSession session, {
    int limit = 1,
  }) async {
    final full = await client.getSession(session.id, limit: limit);
    if (!_sameSession(session, full) || (session.canSend && !full.canSend)) {
      throw const SessionAccessDenied();
    }
    return full;
  }

  // A completed host turn may start the next queued turn before the UI
  // receives its queue_changed event. Re-read the host before advancing.
  void _advanceQueue(
    ActiveSessionState st,
    DirectBridgeClient client,
    AgentSession session, {
    VoidCallback? onSettled,
  }) {
    if (st.queue.isEmpty && !st.hasPendingServerTurns && !st._queuePending) {
      return;
    }
    final epoch = st.recoveryEpoch;
    bool stale() =>
        _released || _states[session.id] != st || st.recoveryEpoch != epoch || st.streaming;
    Future<void>.delayed(const Duration(milliseconds: 350), () async {
      if (stale()) return;
      try {
        final full = await _refreshDetails(client, session);
        if (stale()) return;
        syncDetails(full);
        if (full.running) {
          attachLiveStream(client: client, session: full, onSettled: onSettled);
          return;
        }
      } catch (e) {
        if (stale()) return;
        if (invalidatesAccess(e)) {
          revokeSession(session.id, error: e);
        } else {
          _queueUnconfirmed(session.id);
        }
        return;
      }
      if (!stale() &&
          !st.hasPendingServerTurns &&
          st.queue.isNotEmpty &&
          !st.queue.first.interrupted &&
          st._lastSession?.canSend == true) {
        await flushNextQueued(session.id, client: client);
      }
    });
  }

  // Intersect the draft's original permission with the verified session. Never
  // grant control just because the project was upgraded while a draft waited.
  SessionTarget _limitTarget(SessionTarget target, bool chatOnly) =>
      !chatOnly || target.projectAccess == 'chat'
          ? target
          : (
              providerId: target.providerId,
              workdir: target.workdir,
              originForm: target.originForm,
              canonicalSessionId: target.canonicalSessionId,
              projectAccess: 'chat',
            );

  /// Sends immediately when idle, or enqueues onto Bridge server queue (or local fallback) when streaming.
  /// Returns true if queued instead of sent immediately.
  Future<bool> enqueueOrSend({
    required DirectBridgeClient client,
    required AgentSession session,
    required String rawText,
    bool chatOnly = false,
    PickedImage? image,
    String? model,
    String? reasoningEffort,
  }) async {
    if (_released) throw StateError('Host disconnected');
    final st = stateOf(session.id);
    if (!_networkAvailable || st.recovering) {
      throw StateError(S.t('连接恢复后请再次发送', 'Send again after reconnecting'));
    }
    final current = st._lastSession;
    if (!st.acceptsInput(session)) {
      throw const SessionAccessDenied();
    }
    final verified = current ?? session;
    final target = _limitTarget(
      verified.sendTarget,
      chatOnly || session.sendTarget.projectAccess != 'control',
    );
    st._lastClient = client;
    st._bindSession(verified);
    final epoch = st.recoveryEpoch;
    bool stale() => _released || st.recoveryEpoch != epoch || _states[session.id] != st;
    // Once a turn is waiting on this phone, every later turn stays behind
    // it. Sending text to the host during an image upload would invert FIFO.
    if (st.streaming || st.queue.isNotEmpty || st._queuePending) {
      if (st.streaming &&
          !st._submitting &&
          !st._queuePending &&
          st.queue.isEmpty &&
          image == null &&
          rawText.trim().isNotEmpty &&
          client.device.hasE2ee) {
        final dispatch = _DraftReceipt(ChatDraft.keyFor(client.device, target), target);
        _receipts.add(dispatch);
        st._pendingDispatch = dispatch;
        try {
          // Never enqueue locally after dispatch. A lost reply does not mean the
          // host did not receive the prompt, even if the queue read also fails.
          BridgeStreamEvent? failure;
          await for (final evt in client.streamPrompt(
            session.id,
            rawText,
            expectedTarget: target,
            model: model,
            reasoningEffort: reasoningEffort,
          )) {
            if (evt.type == 'error' || evt.type == 'transport_lost') {
              failure = evt;
              break;
            }
            if (stale() || !_receipts.contains(dispatch)) return false;
            if (evt.type == 'queued') {
              try {
                final full = await _refreshDetails(client, session);
                if (stale()) return false;
                syncDetails(full);
              } catch (e) {
                if (stale()) return false;
                if (invalidatesAccess(e)) {
                  revokeSession(session.id, error: e);
                  rethrow;
                }
                _queueUnconfirmed(session.id);
              }
              return true;
            }
            // The previous run may have ended while the request was in flight.
            // The host already started this turn and will stream it via GET.
            return false;
          }
          // Leaving await-for can itself wait for cancellation. Check ownership
          // here too, including a revocation through a different public alias.
          if (!_receipts.contains(dispatch)) return false;
          final status = failure?.httpStatus;
          if (stale()) {
            // A run failure or unknown delivery is not a rejected submission.
            if (failure != null &&
                failure.type == 'error' &&
                failure.runId.isEmpty &&
                failure.outcome.isEmpty &&
                (status == null || const {400, 409, 413, 422, 429}.contains(status))) {
              dispatch.recovery = DraftCopy(rawText);
              notifyDraftCopy(dispatch.key);
              _emitSession(session.id);
            }
            return false;
          }
          if (failure == null) throw Exception('未收到电脑端确认，请先核对会话');
          if (const {401, 403, 404, 410}.contains(status)) {
            throw SessionRequestException(status, BridgeFailure.auth);
          }
          throw Exception(failure.deliveryUncertain
              ? S.t('发送结果未确认，请先核对会话', 'Delivery unconfirmed. Check the session first.')
              : failure.text);
        } finally {
          if (dispatch.recovery == null) _receipts.remove(dispatch);
          if (st._pendingDispatch == dispatch) st._pendingDispatch = null;
        }
      }
      final now = DateTime.now();
      st.queue.add(
        QueuedPrompt(
          id: 'q_${now.microsecondsSinceEpoch}_${st.queue.length}',
          target: target,
          rawText: rawText,
          image: image,
          model: model,
          reasoningEffort: reasoningEffort,
          createdAt: now,
        ),
      );
      _emitSession(session.id, immediate: true);
      return true;
    }
    await sendPrompt(
      client: client,
      session: verified,
      rawText: rawText,
      queuedTarget: target,
      image: image,
      model: model,
      reasoningEffort: reasoningEffort,
    );
    return false;
  }

  Future<void> sendPrompt({
    required DirectBridgeClient client,
    required AgentSession session,
    required String rawText,
    SessionTarget? queuedTarget,
    PickedImage? image,
    QueuedPrompt? retryOf,
    String? model,
    String? reasoningEffort,
  }) async {
    if (_released || !session.canSend) return;
    final target = _limitTarget(
      queuedTarget ?? session.sendTarget,
      session.sendTarget.projectAccess != 'control',
    );
    if (target.scope != session.sendTarget.scope) return;
    final st = stateOf(session.id);
    if (!st.acceptsInput(session) || st.streaming || st.recovering || !_networkAvailable) return;
    st._lastClient = client;
    st._bindSession(session);
    final now = DateTime.now();
    final userDisplay = image != null ? MobileImagePrompt.caption(image.name, rawText) : rawText;
    _ImageReceipt? uploaded;
    if (image != null && retryOf != null && retryOf.target == target &&
        identical(retryOf.image, image) && retryOf.rawText == rawText) {
      final previous = _imageAttempts[retryOf];
      _imageAttempts[retryOf] = null;
      if (previous != null && previous.sessionId == session.id &&
          previous.key == ChatDraft.keyFor(client.device, target)) {
        // A failed local attempt is not another turn in Studio history.
        st.messages.removeWhere((m) => m.runId.isEmpty &&
            ((m.id == previous.userId && m.role == 'user') ||
                (m.id == previous.replyId && m.role == 'error')));
        final receipt = previous.receipt;
        if (receipt != null && receipt.age.elapsed < const Duration(minutes: 10)) {
          uploaded = receipt;
        }
      }
    }

    final epoch = ++st.recoveryEpoch;
    bool stale() => _released || st.recoveryEpoch != epoch;
    st._sendsCompletion = true;
    st._unconfirmed = false;
    st.streaming = true;
    st.liveRunId = '';
    st.canCancel = false;
    st._submitting = true;
    st.loadedOnce = true;
    final sendingImage = S.t('图片已上传，正在发送…', 'Image uploaded. Sending…');
    st.statusHint = uploaded != null
        ? sendingImage
        : image != null
        ? S.t('正在 E2EE 加密上传图片...', 'Uploading image over E2EE...')
        : S.t('正在连接 ${session.providerId}...', 'Connecting to ${session.providerId}...');
    final userId = 'opt_u_${now.microsecondsSinceEpoch}';
    st.messages.add(ChatMessage(id: userId, role: 'user', content: userDisplay, createdAt: now));
    final assistantId = 'opt_a_${now.microsecondsSinceEpoch}';
    st._assistantId = assistantId;
    st.messages.add(ChatMessage(id: assistantId, role: 'assistant', content: '', createdAt: now));
    _syncStreamingIds();
    _emitSession(session.id, immediate: true);

    var promptToSend = rawText;
    QueuedPrompt retainedDraft() => QueuedPrompt(
      id: 'draft_${now.microsecondsSinceEpoch}',
      target: target,
      rawText: rawText,
      image: image,
      model: model,
      reasoningEffort: reasoningEffort,
      createdAt: now,
      interrupted: true,
    );
    void retainUnsentImage(_ImageReceipt? receipt) {
      final item = retainedDraft();
      _imageAttempts[item] = (
        key: ChatDraft.keyFor(client.device, target),
        sessionId: session.id,
        userId: userId,
        replyId: assistantId,
        receipt: receipt,
      );
      st.queue.insert(0, item);
    }

    if (uploaded != null) {
      promptToSend = MobileImagePrompt.build(uploaded.path, rawText);
    } else if (image != null) {
      st._uploading = retainedDraft();
      try {
        final remotePath = await client.uploadImage(
          sessionId: session.id,
          fileName: image.name,
          bytes: image.bytes,
          workdir: session.workdir,
          expectedTarget: target,
        );
        if (stale()) return;
        st._uploading = null;
        promptToSend = MobileImagePrompt.build(remotePath, rawText);
        uploaded = (path: remotePath, age: Stopwatch()..start());
        st.statusHint = sendingImage;
        _emitSession(session.id, immediate: true);
      } catch (_) {
        if (stale()) return;
        st._uploading = null;
        retainUnsentImage(null);
        st._submitting = false;
        st.streaming = false;
        st.statusHint = null;
        final message = image.bytes.length > 8 * 1024 * 1024
            ? S.t('图片超过 8 MB，请缩小后再发送。', 'Image exceeds 8 MB. Reduce its size and try again.')
            : S.t(
                '图片上传未确认，消息未发出。图文已保留，请检查网络和权限后手动重试。',
                'Image upload unconfirmed. Message not sent. Check your connection and access, then retry from the queue.',
              );
        _replaceLast(st, assistantId, 'error', message, now);
        _syncStreamingIds();
        _emitSession(session.id, immediate: true);
        return;
      }
    }

    final startedAt = DateTime.now();
    final buf = StringBuffer();
    var outcome = TaskOutcome.succeeded;
    var hadError = false;
    var wasQueued = false;
    var transportLost = false;
    String? lostDetail;
    final first = _DraftReceipt(
      ChatDraft.keyFor(client.device, target), target, pending: DraftCopy(rawText, image),
    );
    st._firstReceipt = first;
    _receipts.add(first);
    bool settleFirst(BridgeStreamEvent? event) {
      if (first.pending == null) return false;
      if (st._firstReceipt == first) {
        st._firstReceipt = null;
        // An explicit refusal on the active route uses the interrupted
        // queue. An unknown delivery must only be recoverable manually.
        if (event != null && !event.deliveryUncertain) {
          first.cancel();
          return _receipts.remove(first) && _mayRecoverFirst(event);
        }
      }
      _finishFirst(first, event);
      return false;
    }
    st._sub = client
        .streamPrompt(session.id, promptToSend,
            expectedTarget: target, model: model, reasoningEffort: reasoningEffort)
        .listen(
          (evt) {
            final refused = settleFirst(evt);
            if (stale()) return;
            var immediate = true;
            if (st._submitting && refused) {
              if (image != null) {
                retainUnsentImage(evt.beforeBody ? uploaded : null);
              } else {
                st.queue.insert(0, retainedDraft());
              }
            }
            st._submitting = false;
            if (transportLost) return;
            if (evt.runId.isNotEmpty && st.liveRunId.isNotEmpty && evt.runId != st.liveRunId) {
              // A POST belongs to one turn. Reconcile via GET before allowing
              // a different run to replace the answer or the stop target.
              transportLost = true;
              st.canCancel = false;
              st.statusHint = S.t('任务已变化，正在核对回复…', 'Task changed. Checking the reply…');
              _emitSession(session.id, immediate: true);
              return;
            }
            if (evt.runId.isNotEmpty && st.liveRunId.isEmpty) {
              st.liveRunId = evt.runId;
              final idx = st.messages.lastIndexWhere((m) => m.id == userId);
              if (idx >= 0) {
                st.messages[idx] = st.messages[idx].withReceipt(ChatMessage.readRunId(evt.runId));
              }
            }
            st.canCancel =
                evt.type != 'queued' &&
                evt.type != 'error' &&
                evt.type != 'done' &&
                evt.type != 'transport_lost' &&
                st.liveRunId.isNotEmpty &&
                session.supportsRunControl;
            switch (evt.deliveryUncertain ? 'transport_lost' : evt.type) {
              case 'user_prompt':
                st.statusHint = S.t('电脑已收到，等待回复…', 'Received by Studio. Waiting for reply…');
              case 'transport_lost':
                transportLost = true;
                lostDetail = evt.text;
                st.statusHint = S.t('连接中断，正在恢复回复…', 'Connection lost. Reconnecting…');
              case 'queued':
                wasQueued = true;
                st.messages.removeWhere((m) => m.id == userId || m.id == assistantId);
                st.statusHint = evt.text ?? S.t('已加入电脑端发送队列', 'Queued on host');
              case 'status':
                st.statusHint = evt.text;
              case 'thought':
                final piece = evt.text ?? '';
                if (piece.isNotEmpty) {
                  st.thoughts.putIfAbsent(assistantId, StringBuffer.new).write(piece);
                }
                final raw = piece.replaceAll('\r', ' ').replaceAll('\n', ' ').trim();
                if (raw.isNotEmpty) {
                  final snippet = raw.length > 56 ? '${raw.substring(0, 56)}…' : raw;
                  st.statusHint = '💭 $snippet';
                }
              case 'tool':
                final name = (evt.toolName ?? 'tool').trim();
                final detail = (evt.text ?? '').trim();
                st.statusHint = detail.isNotEmpty
                    ? S.t('执行 $name: $detail', 'Running $name: $detail')
                    : S.t('执行 $name', 'Running $name');
                _appendToolTraceDedup(st, assistantId, name.isEmpty ? 'tool' : name, detail);
              case 'delta':
                immediate = false;
                if (buf.isEmpty) st.statusHint = null;
                buf.write(evt.text ?? '');
                _replaceLast(st, assistantId, 'assistant', buf.toString(), now);
              case 'error':
                hadError = true;
                outcome = evt.outcome.isEmpty ? TaskOutcome.failed : TaskOutcome.parse(evt.outcome);
                st.statusHint = null;
                _showTurnError(st, assistantId, evt, buf, now);
              case 'done':
                if (st._stopRequestedRun == st.liveRunId) st._stopRequestedRun = '';
                st.statusHint = null;
            }
            _recordReply(st, assistantId, evt);
            _emitSession(session.id, immediate: immediate);
          },
          onDone: () {
            settleFirst(null);
            if (stale()) return;
            st._sub = null;
            if (transportLost && !hadError) {
              st._sendsCompletion = false;
              st.streaming = false;
              _syncStreamingIds();
              _emitSession(session.id, immediate: true);
              _scheduleStreamRecovery(
                client: client,
                session: session,
                existingAssistantId: assistantId,
                attempt: 1,
                lastError: lostDetail,
              );
              return;
            }
            st.streaming = false;
            st.statusHint = null;
            if (wasQueued) {
              st._sendsCompletion = false;
              _syncStreamingIds();
              _emitSession(session.id, immediate: true);
              unawaited(() async {
                try {
                  final full = await _refreshDetails(client, session);
                  if (stale()) return;
                  syncDetails(full);
                  if (full.running) {
                    attachLiveStream(client: client, session: full);
                  }
                } catch (e) {
                  if (stale()) return;
                  if (invalidatesAccess(e)) {
                    revokeSession(session.id, error: e);
                  } else {
                    _queueUnconfirmed(session.id);
                  }
                }
              }());
              return;
            }
            final elapsed = DateTime.now().difference(startedAt).inSeconds;
            final isImportant = WorkspacePrefs.instance
                .forDevice(client.device.id)
                .isSessionWatched(session.id);
            final notViewing = appInBackground || activeVisibleSessionId != session.id;
            final shouldNotify = isImportant ? notViewing : (notViewing || elapsed >= 6);
            if (activeVisibleSessionId != session.id) {
              DockAlertCenter.instance.markSessionCompletedUnread(
                session.id,
                deviceId: client.device.id,
                outcome: outcome,
              );
            }
            if (outcome.notify &&
                shouldNotify &&
                (isImportant || AppPreferences.instance.taskNotificationsEnabled)) {
              final summary = hadError
                  ? outcome.message(session.title)
                  : (buf.toString().trim().isEmpty
                        ? S.t('任务已执行完成', 'Task completed')
                        : buf.toString().trim().replaceAll('\n', ' '));
              if (isImportant) AppPreferences.instance.hapticMedium();
              NativeBridge.notifyTask(
                isImportant
                    ? '⭐ ${client.device.name} · ${outcome.badge} · ${session.projectName}'
                    : '${client.device.name} · ${session.projectName} · ${session.title}',
                summary.length > 80 ? '${summary.substring(0, 80)}...' : summary,
                important: isImportant,
                deviceId: client.device.id,
                clientDeviceId: client.device.clientDeviceId,
                sessionId: session.id,
              );
            }
            unawaited(
              VoiceService.instance.speakReplyIfEligible(
                buf.toString(),
                destination: SessionLink(
                  session.id,
                  client.device.id,
                  client.device.clientDeviceId,
                ).encode(),
                hadError: hadError,
              ),
            );
            _syncStreamingIds();
            _emitSession(session.id, immediate: true);
            if (!hadError) _advanceQueue(st, client, session);
          },
          onError: (e) {
            settleFirst(null);
            if (stale()) return;
            st._sub = null;
            st.streaming = false;
            st.statusHint = null;
            _replaceLast(
              st,
              assistantId,
              'error',
              S.t('连接中断：$e', 'Connection interrupted: $e'),
              now,
            );
            _syncStreamingIds();
            _emitSession(session.id, immediate: true);
          },
        );
  }

  void _scheduleStreamRecovery({
    required DirectBridgeClient client,
    required AgentSession session,
    required String existingAssistantId,
    required int attempt,
    String? lastError,
    VoidCallback? onSettled,
  }) {
    final st = stateOf(session.id);
    st.statusHint = S.t('正在恢复回复 ($attempt/3)…', 'Reconnecting to reply ($attempt/3)…');
    final epoch = ++st.recoveryEpoch;
    final interruptedRunId = st.liveRunId;
    final delaySec = attempt == 1 ? 1 : (attempt == 2 ? 2 : 4);
    st._retryTimer?.cancel();
    void retry() {
      if (st.streaming ||
          st._sub != null ||
          st.recoveryEpoch != epoch ||
          _states[session.id] != st) {
        return;
      }
      st._retryStream = null;
      st._retryTimer = null;
      attachLiveStream(
        client: client,
        session: session,
        reuseAssistantId: existingAssistantId,
        expectedRunId: interruptedRunId,
        recoverAttempt: attempt,
        lastError: lastError,
        onSettled: onSettled,
      );
    }
    st._retryStream = retry;
    if (_networkAvailable) st._retryTimer = Timer(Duration(seconds: delaySec), retry);
    _emitSession(session.id, immediate: true);
  }

  /// Attaches to an in-flight Bridge detached run (e.g., started on desktop or before phone lock).
  void attachLiveStream({
    required DirectBridgeClient client,
    required AgentSession session,
    String? reuseAssistantId,
    String? expectedRunId,
    int recoverAttempt = 0,
    String? lastError,
    VoidCallback? onSettled,
  }) {
    if (_released || !session.canView) return;
    final st = stateOf(session.id);
    if (st.replaced(session) || st.streaming || st.recovering || !_networkAvailable) return;
    st._lastClient = client;
    st._bindSession(session);

    final epoch = ++st.recoveryEpoch;
    bool stale() => _released || st.recoveryEpoch != epoch || _states[session.id] != st;
    final now = DateTime.now();
    final assistantId = reuseAssistantId ?? 'opt_a_live_${now.microsecondsSinceEpoch}';
    st._assistantId = assistantId;
    final previous = reuseAssistantId == null
        ? null
        : st.messages.where((m) => m.id == assistantId && m.role == 'assistant').firstOrNull?.content;
    final buf = StringBuffer();
    var attachedLive = false;
    var madeProgress = false;
    final expected = expectedRunId ?? (st.liveRunId.isNotEmpty ? st.liveRunId : session.runId);
    var awaitingFreshTurn = false;
    var hadError = false;
    var transportLost = false;
    String? nextErr = lastError;

    Future<void> reconcileTurn() async {
      // GET /stream identifies a session, not a particular turn. The queue
      // may have advanced while offline. Drop this replay before it can write
      // to the old bubble or give the previous Stop button a new target.
      awaitingFreshTurn = true;
      st._reconciling = true;
      final sub = st._sub;
      st._sub = null;
      st.streaming = st.canCancel = false;
      st.liveRunId = '';
      st.statusHint = S.t('正在同步最新任务…', 'Syncing latest turn…');
      _syncStreamingIds();
      _emitSession(session.id);
      unawaited(sub?.cancel());
      try {
        final full = await _refreshDetails(
          client,
          session,
          limit: AppPreferences.instance.initialMessageLimit,
        );
        if (stale()) return;
        st._reconciling = false;
        // An idle stream can precede persistence of the last turn. Do not
        // erase the user's prompt and partial response with that older tail.
        final unchangedTail = !full.running && full.serverQueue.isEmpty &&
            st.messages.any((m) => m.id == assistantId) &&
            full.messages.every((m) => st.messages.any((old) => old.id == m.id && old.content == m.content));
        if (unchangedTail) {
          st._markUnconfirmed();
        } else {
          seedHistory(
            session.id,
            full.messages,
            full.artifacts,
            startIndex: full.startIndex,
            totalMessages: full.totalMessages,
            hasMore: full.hasMore,
          );
          st.statusHint = null;
        }
        syncDetails(full);
        if (full.running && full.runId.isNotEmpty && recoverAttempt < 3) {
          attachLiveStream(
            client: client,
            session: full,
            expectedRunId: full.runId,
            recoverAttempt: recoverAttempt + 1,
            onSettled: onSettled,
          );
          return;
        }
      } catch (e) {
        if (stale()) return;
        st._reconciling = false;
        if (invalidatesAccess(e)) {
          revokeSession(session.id, error: e);
          return;
        }
        st._markUnconfirmed();
        _emitSession(session.id);
      }
      if (!stale()) onSettled?.call();
    }

    void ensureLiveStarted() {
      if (attachedLive) return;
      attachedLive = true;
      st._unconfirmed = false;
      st._sendsCompletion = false;
      st.streaming = true;
      st.loadedOnce = true;
      st.statusHint = S.t('已接管实时执行流...', 'Attached to live stream...');
      if (reuseAssistantId != null) {
        st.thoughts[assistantId]?.clear();
        st.toolTraces[assistantId]?.clear();
      }
      _syncStreamingIds();
    }

    st._sub = client
        .attachSessionStream(session.id)
        .listen(
          (evt) {
            if (stale() || awaitingFreshTurn) return;
            if (evt.type == 'idle') return;
            if (evt.type == 'transport_lost') {
              if (const {401, 403}.contains(evt.httpStatus)) {
                revokeSession(session.id, error: SessionRequestException(evt.httpStatus, BridgeFailure.auth));
                return;
              }
              transportLost = true;
              nextErr = evt.text;
              return;
            }
            final incomingRunChanged =
                attachedLive &&
                evt.runId.isNotEmpty &&
                st.liveRunId.isNotEmpty &&
                st.liveRunId != evt.runId;
            if (incomingRunChanged ||
                (!attachedLive &&
                    ((expected.isNotEmpty && evt.runId != expected) ||
                        (reuseAssistantId != null && expected.isEmpty)))) {
              unawaited(reconcileTurn());
              return;
            }
            ensureLiveStarted();
            if (evt.runId.isNotEmpty && st.liveRunId != evt.runId) {
              st.liveRunId = evt.runId;
              st.canCancel =
                  session.canSend &&
                  session.runId == evt.runId &&
                  session.supportsRunControl &&
                  session.canCancel == true;
            }
            var immediate = true;
            switch (evt.type) {
              case 'user_prompt':
                final prompt = MobileImagePrompt.display((evt.text ?? '').trim(),
                    nameFor: (path) => client.uploadedName(session.id, session.workdir, path));
                final hasExistingAssistant = st.messages.any((m) => m.id == assistantId);
                final run = ChatMessage.readRunId(evt.runId);
                final last = st.messages.lastOrNull;
                final alreadyInTail =
                    (run.isNotEmpty && st.messages.any((m) => m.role == 'user' && m.runId == run)) ||
                    (last != null && last.role == 'user' && last.runId.isEmpty &&
                        last.content.trim() == prompt);
                if (prompt.isNotEmpty && !alreadyInTail && !hasExistingAssistant) {
                  st.messages.add(
                    ChatMessage(
                      id: 'opt_u_live_${now.microsecondsSinceEpoch}',
                      role: 'user',
                      content: prompt,
                      runId: run,
                      createdAt: now,
                    ),
                  );
                }
              case 'status':
                st.statusHint = evt.text;
              case 'thought':
                final piece = evt.text ?? '';
                if (piece.isNotEmpty) {
                  st.thoughts.putIfAbsent(assistantId, StringBuffer.new).write(piece);
                }
                if (!st.messages.any((m) => m.id == assistantId)) {
                  st.messages.add(
                    ChatMessage(id: assistantId, role: 'assistant', content: '', createdAt: now),
                  );
                }
                final raw = piece.replaceAll('\r', ' ').replaceAll('\n', ' ').trim();
                if (raw.isNotEmpty) {
                  final snippet = raw.length > 56 ? '${raw.substring(0, 56)}…' : raw;
                  st.statusHint = '💭 $snippet';
                }
              case 'tool':
                final name = (evt.toolName ?? 'tool').trim();
                final detail = (evt.text ?? '').trim();
                st.statusHint = detail.isNotEmpty
                    ? S.t('执行 $name: $detail', 'Running $name: $detail')
                    : S.t('执行 $name', 'Running $name');
                if (!st.messages.any((m) => m.id == assistantId)) {
                  st.messages.add(
                    ChatMessage(id: assistantId, role: 'assistant', content: '', createdAt: now),
                  );
                }
                _appendToolTraceDedup(st, assistantId, name.isEmpty ? 'tool' : name, detail);
              case 'delta':
                immediate = false;
                buf.write(evt.text ?? '');
                final replay = buf.toString();
                // A new outage after real progress gets its own retry budget.
                // Replayed headers, identical prefixes and stale runs must not
                // let a broken connection retry forever.
                if (!madeProgress && expected.isNotEmpty && st.liveRunId == expected &&
                    replay.length > (previous?.length ?? 0) &&
                    (previous == null || replay.startsWith(previous))) {
                  madeProgress = true;
                }
                // The stream replays from the beginning. Keep already shown
                // text until the replay catches up or diverges.
                if (previous == null || !previous.startsWith(replay)) {
                  _replaceLast(st, assistantId, 'assistant', replay, now);
                }
              case 'error':
                hadError = true;
                st.statusHint = null;
                st.canCancel = false;
                _showTurnError(st, assistantId, evt, buf, now);
              case 'done':
                st.canCancel = false;
                if (st._stopRequestedRun == st.liveRunId) st._stopRequestedRun = '';
                st.statusHint = null;
            }
            _recordReply(st, assistantId, evt);
            _emitSession(session.id, immediate: immediate);
          },
          onDone: () {
            if (stale() || awaitingFreshTurn) return;
            st._sub = null;
            if (transportLost && !hadError) {
              st.streaming = false;
              _syncStreamingIds();
              final spent = madeProgress ? 0 : recoverAttempt;
              if (spent < 3) {
                _scheduleStreamRecovery(
                  client: client,
                  session: session,
                  existingAssistantId: assistantId,
                  attempt: spent + 1,
                  lastError: nextErr,
                  onSettled: onSettled,
                );
                return;
              }
              if (spent >= 3) {
                st._markUnconfirmed();
                final hasPartial = st.messages.any((m) =>
                    m.id == assistantId && m.role == 'assistant' && m.content.isNotEmpty);
                if (!hasPartial) {
                  _replaceLast(
                    st,
                    assistantId,
                    'error',
                    S.t(
                      '连接中断，执行结果未确认。请刷新会话核对，请勿重复发送。',
                      'Connection lost. Refresh to check the outcome before sending again.',
                    ),
                    now,
                  );
                }
                _emitSession(session.id, immediate: true);
                if (!stale()) onSettled?.call();
                return;
              }
            }
            if (!attachedLive && recoverAttempt > 0) {
              // The host may already be running the next turn by the time
              // the idle frame arrives. Re-read the scoped session first.
              unawaited(reconcileTurn());
              return;
            }
            if (attachedLive) {
              st.streaming = false;
              st.statusHint = null;
              unawaited(
                VoiceService.instance.speakReplyIfEligible(
                  buf.toString(),
                  destination: SessionLink(
                    session.id,
                    client.device.id,
                    client.device.clientDeviceId,
                  ).encode(),
                  hadError: hadError,
                ),
              );
              _syncStreamingIds();
              _emitSession(session.id, immediate: true);
              if (!hadError) {
                _advanceQueue(st, client, session, onSettled: onSettled);
              }
            } else {
              _emitSession(session.id);
            }
            onSettled?.call();
          },
          onError: (_) {
            if (stale()) return;
            st._sub = null;
            if (attachedLive) {
              st.streaming = false;
              st.statusHint = null;
              _syncStreamingIds();
              _emitSession(session.id, immediate: true);
            }
            onSettled?.call();
          },
        );
  }

  // Only an explicit terminal event for this stream can attest to execution.
  // Never turn an EOF, an old session summary or agent text into a success.
  static void _recordReply(ActiveSessionState st, String id, BridgeStreamEvent event) {
    if ((event.type != 'done' && event.type != 'error') || event.deliveryUncertain) return;
    final run = ChatMessage.readRunId(event.runId);
    if (run.isEmpty || run != st.liveRunId) return;
    final index = st.messages.lastIndexWhere((m) => m.id == id);
    if (index < 0) return;
    final msg = st.messages[index];
    if (msg.role != 'assistant' || msg.content.isEmpty) return;
    final verified = event.type == 'done'
        ? event.outcome == 'succeeded'
        : const {'failed', 'rejected', 'cancelled'}.contains(event.outcome);
    st.messages[index] = msg.withReceipt(run, result: verified ? event.outcome : '');
  }

  static String _normToolDetail(String raw) {
    final s = raw.trim();
    if (s.startsWith('File /') && s.length > 8 && s[7] == ':') {
      return 'File ${s.substring(6)}';
    }
    return s;
  }

  void _appendToolTraceDedup(
    ActiveSessionState st,
    String assistantId,
    String toolName,
    String detail,
  ) {
    final list = st.toolTraces.putIfAbsent(assistantId, () => []);
    final norm = _normToolDetail(detail);
    if (list.isNotEmpty) {
      final prev = list.last;
      if (prev.toolName == toolName && _normToolDetail(prev.detail) == norm) {
        return;
      }
    }
    list.add(ToolTraceStep(toolName: toolName, detail: norm, timestamp: DateTime.now()));
  }

  void _showTurnError(
    ActiveSessionState st,
    String id,
    BridgeStreamEvent event,
    StringBuffer partial,
    DateTime time,
  ) {
    final run = event.runId.isEmpty ? st.liveRunId : event.runId;
    final stop = run.isNotEmpty &&
        (run == st._stopRequestedRun || event.outcome == 'cancelled');
    if (run == st._stopRequestedRun) st._stopRequestedRun = '';
    if (event.outcome == 'cancelled' && partial.isNotEmpty) {
      final label = S.t('【任务已中断，仅保留部分回复】', '[Interrupted · partial reply]');
      _replaceLast(st, id, 'assistant', '$label\n\n$partial', time);
      return;
    }
    final error = _replaceLast(st, id, 'error', event.text ?? S.t('执行失败', 'Execution failed'), time);
    if (stop) st._stopNotices[run] = error;
  }

  ChatMessage _replaceLast(ActiveSessionState st, String id, String role, String content, DateTime ts) {
    final idx = st.messages.lastIndexWhere((m) => m.id == id);
    final updated = ChatMessage(id: id, role: role, content: content, createdAt: ts);
    if (idx >= 0) {
      st.messages[idx] = updated;
    } else {
      st.messages.add(updated);
    }
    return updated;
  }
}
