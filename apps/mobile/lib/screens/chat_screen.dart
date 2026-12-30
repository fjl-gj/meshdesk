import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../models/bridge_models.dart';
import '../services/app_preferences.dart';
import '../services/approval_center.dart';
import '../services/bridge_event_bus.dart';
import '../services/chat_draft.dart';
import '../services/direct_bridge_client.dart';
import '../services/dock_alert_center.dart';
import '../services/local_preview_proxy.dart';
import '../services/native_bridge.dart';
import '../services/prompt_template_store.dart';
import '../services/session_watch_service.dart';
import '../services/session_stream_manager.dart';
import '../services/turn_review.dart';
import '../services/voice_service.dart';
import '../services/workspace_identity.dart';
import '../services/workspace_prefs.dart';
import '../widgets/approval_banner.dart';
import '../widgets/chat_bubble.dart';
import '../widgets/chat_empty_starter.dart';
import '../widgets/chat_search_bar.dart';
import '../widgets/create_session_sheet.dart';
import '../widgets/model_effort_picker.dart';
import '../widgets/prompt_queue_banner.dart';
import '../widgets/prompt_template_sheet.dart';
import '../widgets/prompt_shortcuts.dart';
import '../widgets/session_switcher_drawer.dart';
import '../widgets/tool_trace_card.dart';
import '../widgets/turn_result_sheet.dart';
import '../widgets/voice_record_button.dart';
import 'artifact_viewer_screen.dart';
import 'git_diff_screen.dart';
import 'terminal_session_screen.dart';

class ChatScreen extends StatefulWidget {
  const ChatScreen({
    super.key,
    required this.client,
    required this.session,
    this.availableModels = const [],
    this.allSessions = const [],
    this.providers = const [],
    this.defaultWorkdir = '',
    this.initialReasoningEffort = '',
    this.onSessionCreated,
    this.onSessionUpdated,
  });

  final DirectBridgeClient client;
  final AgentSession session;
  final List<ModelOption> availableModels;
  final List<AgentSession> allSessions;
  final List<AgentProviderInfo> providers;
  final String defaultWorkdir;
  final String initialReasoningEffort;
  final ValueChanged<AgentSession>? onSessionCreated;
  final ValueChanged<AgentSession>? onSessionUpdated;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> with WidgetsBindingObserver {
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  final _inputCtrl = PromptController();
  final _searchCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();
  bool _searching = false;
  List<int> _searchHits = const [];
  int _searchHitCursor = 0;

  late AgentSession _session = widget.session;
  late final _drawer = DrawerSessionCatalog(
    widget.allSessions.isEmpty ? [widget.session] : widget.allSessions,
  );
  final _watch = SessionWatchService.instance;
  List<AgentSession>? _lastCatalog;
  BridgeHealthResult? _lastAuthFailure;
  bool _catalogInvalidated = false;
  int _policyRevision = 0;
  late String _selectedModel = '';
  String _selectedEffort = '';
  bool _userPickedModel = false;
  bool _userPickedEffort = false;
  final _imageOwner = Object();
  ComposerImage? get _composerImage => _mgr.composerImage(_imageOwner, _draft?.key);
  PickedImage? get _pendingImage {
    final photo = _composerImage;
    return photo == null || photo.parked ? null : photo.image;
  }

  bool _voiceInputMode = false;
  bool _voiceDraftReview = false;
  bool _showArtifacts = false;
  bool _loading = true;
  int _viewVersion = 0;
  int _historyVersion = 0;
  bool _accessPending = false;
  bool _accessDenied = false;
  String? _accessError;
  int? _checkingView;
  ChatDraft? _draft;
  bool _routeCurrent = false;
  bool _detached = false;
  int _composerRevision = 0;
  // Typing can legitimately precede a tap in the same frame. Replacing the
  // entire draft from another source, however, invalidates the visible button.
  int _displayRevision = 0;
  bool get _blocked => _mgr.released || _accessPending || _accessDenied || _accessError != null;
  bool get _guarded => _blocked || _detached;
  bool get _canEditDraft => !_blocked && _session.canSend;
  bool get _writable => !_guarded && _session.canSend;
  bool _current(int version) => mounted && !_mgr.released && version == _viewVersion;
  bool _matches(AgentSession next) =>
      next.id == _session.id &&
      next.providerId == _session.providerId &&
      (_session.workdir.isEmpty || next.workdir == _session.workdir) &&
      (_session.originForm.isEmpty || _session.originForm == next.originForm) &&
      (_session.canonicalSessionId.isEmpty ||
          _session.canonicalSessionId == next.sendTarget.canonicalSessionId) &&
      (_draft == null || _session.sendTarget.scope == next.sendTarget.scope);

  bool _loadingOlder = false;
  bool _stickToBottom = true;
  bool _restoringDraft = false;
  ({String key, String? alias, bool paired})? _olderDraft;
  int _lastMsgCount = 0;
  Listenable? _sessionListenable;
  Timer? _draftDebounce;
  Timer? _liveFollowTimer;
  StreamSubscription<BridgeHubEvent>? _hubSub;
  StreamSubscription<String>? _draftSub;
  bool _liveFollowInFlight = false;
  bool _liveFollowPending = false;
  bool _retryHistoryOnConnect = false;
  bool _hostWasUnavailable = false;
  bool get _phoneOffline => NativeBridge.networkTransportNotifier.value == 'none';
  bool get _sendPaused => _phoneOffline || _st.recovering;
  // A reply can finish over the stream while session_finished is lost on
  // the separate event connection. Null means idle, '' is an older host
  // reporting work without an ID. Only a receipt for this run supersedes it.
  late String? _remoteRunId = _runningId(widget.session);
  static String? _runningId(AgentSession session) =>
      session.running ? ChatMessage.readRunId(session.runId) : null;

  bool _hasTerminalReceipt(String id) =>
      id.isNotEmpty && _st.messages.reversed.any((m) =>
          m.role == 'assistant' && m.runId == id && m.outcome.isNotEmpty);

  bool get _remoteRunning {
    final id = _remoteRunId;
    if (id == null) return false;
    return _st.streaming || _st.recovering || _st.needsResultCheck || !_hasTerminalReceipt(id);
  }

  late final _bus = BridgeEventBus.forDevice(widget.client.device.id);
  late final _mgr = SessionStreamManager.forDevice(widget.client.device.id);
  ActiveSessionState get _st => _mgr.stateOf(_session.id);
  String _storageId(String sessionId) =>
      '${SessionLink(sessionId, widget.client.device.id).encode()}:pair:${Uri.encodeComponent(widget.client.device.clientDeviceId ?? 'legacy')}';
  String get _draftKey => ChatDraft.keyFor(widget.client.device, _session.sendTarget);
  String _unpairedDraftKey(String id) =>
      'meshdesk_draft_${SessionLink(id, widget.client.device.id).encode()}';

  List<ModelOption> get _currentModels {
    for (final p in widget.providers) {
      if (p.id == _session.providerId) return p.models;
    }
    return _session.id == widget.session.id ? widget.availableModels : const [];
  }

  ModelOption? get _activeModelOption {
    final models = _currentModels;
    if (models.isEmpty) return null;
    for (final m in models) {
      if (m.id == _selectedModel) return m;
    }
    return models.first;
  }

  void _applyModelString(String raw) {
    final s = raw.trim();
    if (s.isEmpty || s.startsWith('MODEL_')) {
      final first = _currentModels.isNotEmpty ? _currentModels.first : null;
      _selectedModel = first?.id ?? '';
      _selectedEffort = first?.defaultReasoning ?? '';
      return;
    }
    var base = s;
    var effort = '';
    for (final suf in const ['-xhigh', '-medium', '-high', '-low', '-max']) {
      if (base.toLowerCase().endsWith(suf)) {
        effort = suf.substring(1);
        base = base.substring(0, base.length - suf.length);
        break;
      }
    }
    final models = _currentModels;
    ModelOption? matched;
    for (final m in models) {
      if (m.id == base || m.id == s) {
        matched = m;
        break;
      }
    }
    _selectedModel = matched?.id ?? base;
    final levels = matched?.reasoningLevels ?? const <String>[];
    if (effort.isNotEmpty && (levels.isEmpty || levels.contains(effort))) {
      _selectedEffort = effort;
    } else if (levels.isNotEmpty) {
      _selectedEffort = matched!.defaultReasoning.isNotEmpty
          ? matched.defaultReasoning
          : levels.first;
    } else {
      _selectedEffort = '';
    }
  }

  @override
  void initState() {
    super.initState();
    _accessDenied = !_session.canView;
    _accessPending = !_accessDenied;
    _applyModelString(widget.session.model);
    if (widget.initialReasoningEffort.trim().isNotEmpty) {
      _selectedEffort = widget.initialReasoningEffort.trim();
      _userPickedEffort = true;
    }
    WidgetsBinding.instance.addObserver(this);
    _bindSessionListener(_session.id);
    unawaited(PromptTemplateStore.instance.ensureLoaded());
    if (!_phoneOffline) _bus.connect(widget.client.device);
    _bus.connectedNotifier.addListener(_onConnectionChanged);
    NativeBridge.networkTransportNotifier.addListener(_onTransportChanged);
    _watch.addListener(_catalogChanged);
    _catalogChanged();
    _hubSub = _bus.events.listen(_onHubEvent);
    _draftSub = _mgr.draftChanges.listen(_onDraftCopy);
    _scrollCtrl.addListener(_onScroll);
    _inputCtrl.addListener(_scheduleSaveDraft);
    _loadHistory();
  }

  bool _voiceForeground = true;
  String get _voiceTarget => SessionLink(
    _session.id,
    widget.client.device.id,
    widget.client.device.clientDeviceId,
  ).encode();

  void _syncVoiceFocus() {
    final voice = VoiceService.instance;
    if (_mgr.activeVisibleSessionId == _session.id && !_mgr.isVisible(this)) return;
    if (!_guarded && _voiceForeground && ModalRoute.of(context)?.isCurrent == true) {
      voice.focus(_voiceTarget);
    } else if (voice.target == _voiceTarget) {
      voice.focus(null);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // A push may open this same canonical conversation through another ID.
    // Save before it reads the draft and resync when this page becomes active.
    final current = ModalRoute.isCurrentOf(context) ?? true;
    if (_routeCurrent != current) {
      _routeCurrent = current;
      _composerRevision++;
      _flushDraftNow();
      if (current && !_detached) {
        _mgr.showSession(this, _session.id);
        _collectRecoveryDrafts();
        if (!_guarded) _markReadWhenVisible();
      } else {
        _mgr.hideSession(this);
        if (current && !_accessDenied && _accessError == null) unawaited(_loadHistory());
      }
    }
    _syncVoiceFocus();
  }

  void _invalidateCatalog() {
    _drawer.invalidate();
    _catalogInvalidated = true;
    _policyRevision++;
  }

  void _markReadWhenVisible() {
    // Do not rebuild the inbox during a route push or consume an alert
    // before this exact conversation has passed its access/history read.
    final version = _viewVersion;
    final id = _session.id;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_current(version) && _routeCurrent && !_guarded && _session.id == id) {
        DockAlertCenter.instance.markSessionRead(id, deviceId: widget.client.device.id);
      }
    });
  }

  void _catalogChanged() {
    if (!mounted || _mgr.released) return;
    final device = widget.client.device;
    if (!_watch.matchesBinding(device)) return;
    final fresh = _watch.sessionsOf(device.id);
    final health = _watch.healthOf(device.id);
    final restored = _hostWasUnavailable && health?.reachable == true && !_watch.catalogStale(device.id);
    _hostWasUnavailable = health?.reachable == false || _watch.catalogStale(device.id);
    if (restored) _recoverVisibleChat();
    if (health?.failure == BridgeFailure.auth) {
      if (identical(health, _lastAuthFailure)) return;
      _lastAuthFailure = health;
      if (_accessPending && _checkingView == null) {
        // The initial request can still prove that credentials have recovered.
        setState(_invalidateCatalog);
      } else {
        _failAccess(const SessionRequestException(401, BridgeFailure.auth));
      }
      return;
    }
    _lastAuthFailure = null;
    if (fresh == null || identical(fresh, _lastCatalog)) return;
    // Keep same-pair offline summaries, except after an explicit revocation:
    // only a new, successful host catalog can restore the drawer then.
    if (_catalogInvalidated && (_watch.catalogStale(device.id) || health?.reachable != true)) {
      return;
    }
    setState(() {
      _lastCatalog = fresh;
      _catalogInvalidated = false;
      _drawer.replace(fresh);
    });
  }

  void _recheckAccess() {
    if (_mgr.released) return;
    _viewVersion++;
    _olderDraft = null;
    _restoringDraft = false;
    _liveFollowTimer?.cancel();
    _liveFollowInFlight = false;
    _clearSearch();
    setState(() {
      _accessPending = true;
      _accessError = null;
      _accessDenied = false;
      _loadingOlder = false;
      _showArtifacts = false;
      _voiceInputMode = false;
    });
    _syncVoiceFocus();
    if (!_st.replaced(_session)) _mgr.pauseSession(_session.id);
    unawaited(_loadHistory());
    unawaited(ApprovalCenter.forDevice(widget.client.device.id).refresh());
  }

  void _onHubEvent(BridgeHubEvent evt) {
    if (!mounted) return;
    if (evt.type == 'project_access_changed') {
      _invalidateCatalog();
      _recheckAccess();
      return;
    }
    final rid = _session.projectAccess.isEmpty ? _session.remoteSessionId ?? '' : '';
    final match =
        evt.sessionId.isNotEmpty &&
        (evt.sessionId == _session.id ||
            evt.sessionId == _session.canonicalSessionId ||
            (rid.isNotEmpty && evt.sessionId == rid));
    if (!match) return;
    if (evt.type == 'session_started') {
      final id = ChatMessage.readRunId(evt.runId);
      if (_hasTerminalReceipt(id)) return;
      if (_remoteRunId != id) setState(() => _remoteRunId = id);
      if (!_st.streaming) unawaited(_pollLiveFollow(afterEvent: true));
    } else if (evt.type == 'session_finished') {
      final id = _remoteRunId;
      if (id != null && (id.isEmpty || evt.runId.isEmpty || id == evt.runId)) {
        setState(() => _remoteRunId = null);
      }
      if (!_st.streaming) unawaited(_pollLiveFollow(afterEvent: true));
    } else if (evt.type == 'queue_changed') {
      unawaited(_pollLiveFollow(whileStreaming: true, afterEvent: true));
    }
  }

  void _bindSessionListener(String sessionId) {
    _sessionListenable?.removeListener(_onManagerUpdate);
    _sessionListenable = _mgr.notifierFor(sessionId);
    _sessionListenable?.addListener(_onManagerUpdate);
  }

  void _onTransportChanged() {
    if (!mounted || _mgr.released) return;
    setState(() {});
    _syncLiveFollow();
    if (!_phoneOffline) _recoverVisibleChat();
  }

  void _onConnectionChanged() {
    if (!mounted || _mgr.released) return;
    _syncLiveFollow();
    if (_bus.connected) _recoverVisibleChat();
  }

  void _recoverVisibleChat() {
    if (!_routeCurrent || _mgr.appInBackground || _phoneOffline || _detached ||
        _accessDenied || _checkingView != null || _mgr.released) {
      return;
    }
    if (_retryHistoryOnConnect && _accessError != null) {
      unawaited(_loadHistory());
    } else if (!_guarded && !_st.streaming && !_liveFollowInFlight) {
      unawaited(_pollLiveFollow());
    }
  }

  void _syncLiveFollow() {
    _liveFollowTimer?.cancel();
    _liveFollowTimer = null;
    if (_guarded || _phoneOffline || _st.recovering) return;
    if (!_st.streaming && !_mgr.appInBackground) {
      final interval = _bus.connected
          ? const Duration(seconds: 30)
          : (_remoteRunning ? const Duration(seconds: 3) : const Duration(seconds: 6));
      _liveFollowTimer = Timer.periodic(interval, (_) {
        unawaited(_pollLiveFollow());
      });
    }
  }

  Future<void> _pollLiveFollow({bool whileStreaming = false, bool afterEvent = false}) async {
    if (!mounted ||
        _guarded ||
        _phoneOffline ||
        _st.recovering ||
        _checkingView != null ||
        (_st.streaming && !whileStreaming)) {
      return;
    }
    if (_liveFollowInFlight) {
      _liveFollowPending |= afterEvent;
      return;
    }
    _liveFollowPending = false;
    _liveFollowInFlight = true;
    final view = _viewVersion;
    final targetId = _session.id;
    final epoch = _st.recoveryEpoch;
    try {
      final full = await widget.client.getSession(
        targetId,
        limit: AppPreferences.instance.initialMessageLimit,
      );
      if (!_current(view) || _session.id != targetId) return;
      if (!_matches(full) || !full.canView) throw const SessionAccessDenied();
      if (full.projectAccess != _session.projectAccess) {
        _recheckAccess();
        return;
      }
      // A newer send, a replay or an event overtook this GET. Its reply
      // cannot replace a newer bubble or start following a completed run.
      if (_liveFollowPending || _st.recoveryEpoch != epoch || _phoneOffline) return;
      _mgr.mergeTailHistory(
        targetId,
        full.messages,
        full.artifacts,
        totalMessages: full.totalMessages,
      );
      _session = full;
      _mgr.syncDetails(full);
      final runningId = _runningId(full);
      if (_remoteRunId != runningId) {
        setState(() => _remoteRunId = runningId);
        _syncLiveFollow();
      }
      if (full.running && !_st.streaming) {
        _mgr.attachLiveStream(
          client: widget.client,
          session: _session,
          onSettled: () {
            if (_current(view) && _session.id == targetId) {
              unawaited(_pollLiveFollow());
            }
          },
        );
      }
    } catch (e) {
      if (_current(view) && _isAccessFailure(e)) _failAccess(e);
    } finally {
      if (_current(view)) {
        _liveFollowInFlight = false;
        if (_liveFollowPending) {
          _liveFollowPending = false;
          unawaited(_pollLiveFollow(whileStreaming: true));
        }
      }
    }
  }

  @override
  void dispose() {
    if (_mgr.isVisible(this) && VoiceService.instance.target == _voiceTarget) {
      VoiceService.instance.focus(null);
    }
    _draftDebounce?.cancel();
    _liveFollowTimer?.cancel();
    _watch.removeListener(_catalogChanged);
    _hubSub?.cancel();
    _draftSub?.cancel();
    _bus.connectedNotifier.removeListener(_onConnectionChanged);
    NativeBridge.networkTransportNotifier.removeListener(_onTransportChanged);
    _mgr.closeImageEditor(_imageOwner);
    _flushDraftNow(leaving: true);
    WidgetsBinding.instance.removeObserver(this);
    _mgr.hideSession(this);
    _sessionListenable?.removeListener(_onManagerUpdate);
    _scrollCtrl.removeListener(_onScroll);
    _inputCtrl.removeListener(_scheduleSaveDraft);
    _inputCtrl.dispose();
    _searchCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _voiceForeground = state == AppLifecycleState.resumed;
    _syncVoiceFocus();
    _mgr.appInBackground = state != AppLifecycleState.resumed;
    _syncLiveFollow();
    if (_mgr.appInBackground) _flushDraftNow();
    if (!_mgr.appInBackground && !_mgr.released && !_phoneOffline) {
      _bus.connect(widget.client.device);
      unawaited(ApprovalCenter.forDevice(widget.client.device.id).refresh());
      _recoverVisibleChat();
    }
  }

  void _onManagerUpdate() {
    if (!mounted) return;
    if (_mgr.released) {
      _viewVersion++;
      _historyVersion++;
      _draftDebounce?.cancel();
      _liveFollowTimer?.cancel();
      _syncVoiceFocus();
      setState(() {});
      return;
    }
    final failure = _st.accessFailure;
    if (!_guarded && failure != null) {
      _failAccess(failure);
      return;
    }
    if (!_guarded && _st.requiresRecheck(_session)) {
      // Another page verified the same public ID under a new scope. Invalidate
      // outstanding callbacks immediately, even while this page is covered.
      _viewVersion++;
      _historyVersion++;
      _checkingView = null;
      _liveFollowTimer?.cancel();
      _liveFollowInFlight = false;
      _clearSearch();
      _parkImage();
      _mgr.hideSession(this);
      setState(() {
        _detached = true;
        // A changed permission on the same project must hide the local
        // composer too until the new permission is confirmed.
        _accessPending = !_st.replaced(_session);
        _showArtifacts = false;
        _voiceInputMode = false;
        _loadingOlder = false;
      });
      _flushDraftNow();
      if (_routeCurrent) {
        _syncVoiceFocus();
        unawaited(_loadHistory());
      }
      return;
    }
    if (_detached) return;
    final shouldFollow = !_guarded && !_phoneOffline && !_mgr.appInBackground &&
        !_st.streaming && !_st.recovering;
    if (shouldFollow != (_liveFollowTimer?.isActive == true)) _syncLiveFollow();
    _collectRecoveryDrafts();
    final cnt = _st.messages.length;
    setState(() {});
    if (!_loadingOlder && (_st.streaming || cnt > _lastMsgCount)) {
      _lastMsgCount = cnt;
      _scrollToBottom();
    }
  }

  void _onScroll() {
    if (!_scrollCtrl.hasClients) return;
    final pos = _scrollCtrl.position;
    final dist = pos.maxScrollExtent - pos.pixels;
    final near = dist < 110;
    if (near != _stickToBottom) setState(() => _stickToBottom = near);
    if (pos.pixels <= 140 && _st.hasMore && !_loadingOlder && !_loading) {
      unawaited(_loadOlderMessages());
    }
  }

  Future<void> _loadOlderMessages() async {
    if (_guarded || _loadingOlder || !_st.hasMore) return;
    final view = _viewVersion;
    final targetId = _session.id;
    final beforeIdx = _st.startIndex;
    if (beforeIdx <= 0) return;
    setState(() => _loadingOlder = true);
    final prevExtent = _scrollCtrl.hasClients ? _scrollCtrl.position.maxScrollExtent : 0.0;
    final prevPixels = _scrollCtrl.hasClients ? _scrollCtrl.position.pixels : 0.0;
    try {
      final page = await widget.client.getSession(targetId, limit: 15, before: beforeIdx);
      if (!_current(view) || _guarded) return;
      if (!_matches(page) || !page.canView) throw const SessionAccessDenied();
      if (page.projectAccess != _session.projectAccess) {
        _recheckAccess();
        return;
      }
      _mgr.prependOlderHistory(
        targetId,
        page.messages,
        startIndex: page.startIndex,
        totalMessages: page.totalMessages,
        hasMore: page.hasMore,
      );
      _lastMsgCount = _st.messages.length;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_current(view) || _guarded || !_scrollCtrl.hasClients) return;
        final delta = _scrollCtrl.position.maxScrollExtent - prevExtent;
        if (delta > 0) {
          _scrollCtrl.jumpTo((prevPixels + delta).clamp(0.0, _scrollCtrl.position.maxScrollExtent));
        }
      });
    } catch (e) {
      if (_current(view) && _isAccessFailure(e)) _failAccess(e);
    } finally {
      if (_current(view) && _session.id == targetId) {
        setState(() => _loadingOlder = false);
      }
    }
  }

  void _clearSearch() {
    _searching = false;
    _searchCtrl.clear();
    _searchHits = const [];
    _searchHitCursor = 0;
  }

  Future<void> _switchSession(AgentSession next) async {
    if (_mgr.released || next.id == _session.id) return;
    _parkImage();
    _clearSearch();
    _liveFollowInFlight = false;
    _checkingView = null;
    final version = ++_viewVersion;
    _historyVersion++;
    _draftDebounce?.cancel();
    _liveFollowTimer?.cancel();
    _liveFollowTimer = null;
    _flushDraftNow(leaving: true);
    _draft = null;
    AppPreferences.instance.hapticSelection();
    _bindSessionListener(next.id);
    _restoringDraft = true;
    _inputCtrl.clear();
    _restoringDraft = false;
    setState(() {
      _session = next;
      _detached = false;
      _olderDraft = null;
      _accessDenied = !next.canView;
      _accessPending = !_accessDenied;
      _accessError = null;
      _voiceDraftReview = false;
      _voiceInputMode = false;
      _userPickedModel = false;
      _userPickedEffort = false;
      _applyModelString(next.model);
      _remoteRunId = _runningId(next);
      _showArtifacts = false;
      _loadingOlder = false;
      _stickToBottom = true;
      _loading = !_mgr.stateOf(next.id).loadedOnce;
      _lastMsgCount = _mgr.stateOf(next.id).messages.length;
    });
    _syncVoiceFocus();
    if (_routeCurrent) _mgr.showSession(this, next.id);
    await _loadHistory();
    if (!mounted || version != _viewVersion) return;
    _scrollToBottom(force: true);
  }

  Future<void> _createInCurrentProject() async {
    if (widget.providers.isEmpty || !canCreateFromSession(_session) || _guarded) {
      return;
    }
    final view = _viewVersion;
    final original = _session.sendTarget;
    final input = await showModalBottomSheet<CreateSessionInput>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => CreateSessionSheet(
        providers: widget.providers,
        defaultWorkdir: _session.workdir,
        lockedProjectName: _session.projectName,
        lockedOriginForm: _session.origin.isEmpty ? null : _session.origin,
        initialProviderId: _session.providerId,
      ),
    );
    if (input == null || !_current(view) || _guarded || _session.sendTarget != original ||
        input.workdir != original.workdir || input.providerId != original.providerId ||
        (_session.origin.isNotEmpty && input.originForm != _session.origin)) {
      return;
    }
    final device = widget.client.device;
    if (_watch.matchesBinding(device)) {
      final latest = _watch.sessionsOf(device.id)?.where((s) => s.id == _session.id).firstOrNull;
      final health = _watch.healthOf(device.id);
      if (health?.reachable != true || _watch.catalogStale(device.id) ||
          _watch.projectsOf(device.id)?.any((p) => p.dir == input.workdir && !p.canCreate) == true ||
          latest?.sendTarget != original || !health!.providers.any(
            (p) => p.id == input.providerId && p.supports(input.originForm))) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(S.t(
            '来源或项目权限已变化，请刷新后重试。', 'Source or access changed. Refresh to retry.',
          ))));
        }
        return;
      }
    }
    try {
      final created = await widget.client.createSession(
        providerId: input.providerId,
        originForm: input.originForm,
        title: input.title,
        workdir: input.workdir,
        model: input.model,
      );
      if (!_current(view) || _guarded || _session.sendTarget != original ||
          created.workdir != input.workdir || created.providerId != input.providerId ||
          (input.originForm != null && created.originForm.isNotEmpty && created.origin != input.originForm)) {
        return;
      }
      _drawer.created(created);
      widget.onSessionCreated?.call(created);
      await _switchSession(created);
    } catch (e) {
      if (!mounted || !_current(view)) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  void _setDraftText(String text) {
    _composerRevision++;
    _displayRevision++;
    _restoringDraft = true;
    _inputCtrl.restore(text);
    _restoringDraft = false;
  }

  void _parkImage() {
    _composerImage?.parked = true;
  }

  void _restoreImage() {
    final cached = _composerImage;
    if (!_writable || cached == null || !cached.parked || !_st.acceptsInput(_session)) return;
    setState(() {
      cached.parked = false;
      cached.text = _inputCtrl.draftText;
      if (_session.sendTarget.projectAccess != 'control') cached.chatOnly = true;
    });
  }

  void _syncDraftText() {
    final draft = _draft!;
    if (_inputCtrl.draftText != draft.text) {
      // A picture chosen for one prompt does not belong to an alias's edits.
      _parkImage();
      _voiceDraftReview = false;
      _setDraftText(draft.text);
    }
    if (_session.sendTarget.projectAccess != 'control') {
      _composerImage?.chatOnly = true;
      draft.edit(draft.text, restrictToChat: true);
    }
  }

  void _onDraftCopy(String key) {
    final draft = _draft;
    if (!mounted || !_routeCurrent || !_writable || draft == null ||
        key != draft.key || key != _draftKey || !_st.acceptsInput(_session)) {
      return;
    }
    if (draft.onlyCopiesChanged) _flushDraftNow();
    _collectRecoveryDrafts();
    // An attachment can become available or be consumed by an alias without
    // changing the text in preferences.
    setState(() {});
  }

  // A delayed refusal or unconfirmed POST belongs only to its verified
  // composer. Keep a manual, chat-only copy even in an empty editor.
  void _collectRecoveryDrafts() {
    final draft = _draft;
    if (!_writable || draft == null) return;
    final copies = _mgr.takeRecoveryDrafts(_session, draft.key);
    if (copies.isEmpty) return;
    for (final text in copies) {
      draft.keepCopy(text);
    }
    _flushDraftNow();
  }

  // Only authoritative detail may bind a draft. A drawer summary can lack a
  // canonical session ID, or its public ID may since have moved projects.
  void _bindDraft(SharedPreferences prefs) {
    final target = _session.sendTarget;
    if (_draft?.key != _draftKey) {
      _flushDraftNow(leaving: true);
      _draft = ChatDraft(prefs, widget.client.device, target);
      _setDraftText(_draft!.text);
      if (_composerImage?.text == _draft!.text) _restoreImage();
    }
    _draft!.reconcile();
    _syncDraftText();
    _flushDraftNow();
    _collectRecoveryDrafts();
  }

  // A single visible match does not rule out a hidden CLI or desktop twin.
  // Ask Studio to resolve the old link, both before offering and on acceptance.
  Future<bool> _matchesDraftAlias(String id) async {
    try {
      final detail = await widget.client.resolveSessionAlias(id);
      return detail.id == id &&
          detail.providerId == 'antigravity' &&
          detail.projectAccess.isNotEmpty &&
          detail.canSend &&
          detail.remoteSessionId == _session.remoteSessionId &&
          detail.canonicalSessionId == _session.canonicalSessionId &&
          detail.origin == _session.origin &&
          detail.workdir == _session.workdir;
    } catch (_) {
      // An unavailable, ambiguous or inaccessible link leaves both keys intact.
      return false;
    }
  }

  Future<void> _findOlderDraft() async {
    final device = widget.client.device;
    if (!device.hasE2ee || !_writable || _session.id.contains(':pair:')) return;
    final view = _viewVersion;
    final key = _draftKey;
    bool current() => _current(view) && _writable && key == _draftKey;
    final prefs = await SharedPreferences.getInstance();
    bool saved(String k) => prefs.get(k) is String && prefs.getString(k)!.isNotEmpty;
    if (!current() || saved(key)) return;
    // +91 paired drafts lack project, source and permission information too.
    final direct = 'meshdesk_draft_${_storageId(_session.id)}';
    if (saved(direct)) {
      setState(() => _olderDraft = (key: direct, alias: null, paired: true));
      return;
    }
    final previous = _unpairedDraftKey(_session.id);
    if (device.legacyDrafts && saved(previous)) {
      setState(() => _olderDraft = (key: previous, alias: null, paired: false));
      return;
    }

    final raw = _session.remoteSessionId ?? '';
    final alias = 'agy_$raw';
    if (_session.providerId != 'antigravity' ||
        _session.origin.isEmpty ||
        _session.workdir.isEmpty ||
        _session.canonicalSessionId.isEmpty ||
        _session.projectAccess.isEmpty ||
        _session.id == alias ||
        !RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(raw)) {
      return;
    }
    // Either Studio or Go may have been upgraded first. Never enumerate
    // drafts from other pairings or infer a target by stripping its prefix.
    final pairedKey = 'meshdesk_draft_${_storageId(alias)}';
    final paired = saved(pairedKey);
    final source = paired ? pairedKey : _unpairedDraftKey(alias);
    if (!paired && (!device.legacyDrafts || !saved(source))) return;
    if (await _matchesDraftAlias(alias) && current() && !saved(key) && saved(source)) {
      setState(() => _olderDraft = (key: source, alias: alias, paired: paired));
    }
  }

  Future<void> _recoverLegacyDraft() async {
    final view = _viewVersion;
    final key = _draftKey;
    final source = _olderDraft;
    if (source == null) return;
    final legacyKey = source.key;
    bool eligible() =>
        _current(view) &&
        _writable &&
        _olderDraft == source &&
        widget.client.device.hasE2ee &&
        (source.paired || widget.client.device.legacyDrafts) &&
        key == _draftKey &&
        _pendingImage == null &&
        _inputCtrl.draftText.isEmpty;
    if (!eligible()) return;
    final target = [widget.client.device.name, _session.origin, _session.workdir, _session.title]
        .where((s) => s.isNotEmpty)
        .join(' · ');
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(S.t('找回旧版草稿？', 'Recover an older draft?')),
        content: Text(
          source.paired
              ? S.t(
                  '旧版草稿未记录项目和权限。请核对目标和内容，恢复后仅以对话权限发送。\n\n$target',
                  'This draft lacks project and access details. Check the target and text. It will be sent with chat access only.\n\n$target',
                )
              : S.t(
                  '旧版草稿未记录配对身份。请确认是你的草稿，恢复后请核对内容再发送。\n\n$target',
                  'The older draft has no pairing ID. Only restore your own draft and review it before sending.\n\n$target',
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(S.t('取消', 'Cancel')),
          ),
          TextButton(
            key: const Key('confirm_legacy_draft'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(S.t('恢复到输入框', 'Restore to composer')),
          ),
        ],
      ),
    );
    if (confirmed != true || !eligible()) return;
    final alias = source.alias;
    if (alias != null && !await _matchesDraftAlias(alias)) {
      if (mounted && eligible()) {
        setState(() => _olderDraft = null);
        final message = S.t(
          '无法核对原会话，草稿已保留。请刷新后重试。',
          'Could not verify the original chat. Draft kept. Refresh and retry.',
        );
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
      }
      return;
    }
    final prefs = await SharedPreferences.getInstance();
    if (!eligible() || (prefs.getString(key) ?? '').isNotEmpty) return;
    final draft = prefs.get(legacyKey);
    if (draft is! String || draft.isEmpty) return;
    final slot = _draft;
    if (slot == null || slot.key != key) return;
    _draftDebounce?.cancel();
    slot.edit(draft, restrictToChat: true);
    _setDraftText(draft);
    if (await slot.save() &&
        _current(view) &&
        _writable &&
        slot == _draft &&
        _inputCtrl.draftText == draft &&
        prefs.get(legacyKey) == draft) {
      setState(() => _olderDraft = null);
      await prefs.remove(legacyKey);
    }
  }

  void _scheduleSaveDraft() {
    final draft = _draft;
    if (_restoringDraft || !_canEditDraft || draft == null || draft.key != _draftKey) return;
    final photo = _composerImage;
    if (photo != null && !photo.parked) photo.text = _inputCtrl.draftText;
    if (!draft.edit(
      _inputCtrl.draftText,
      restrictToChat: _session.sendTarget.projectAccess != 'control',
    )) {
      return;
    }
    _composerRevision++;
    _draftDebounce?.cancel();
    _draftDebounce = Timer(const Duration(milliseconds: 400), _flushDraftNow);
  }

  void _flushDraftNow({bool leaving = false}) {
    _draftDebounce?.cancel();
    final draft = _draft;
    if (_mgr.released || draft == null) return;
    if (draft.changedElsewhere) {
      draft.reconcile();
      if (!leaving && _canEditDraft && draft.key == _draftKey) setState(_syncDraftText);
    }
    if (draft.needsSave) unawaited(_persistDraft(draft));
  }

  Future<void> _persistDraft(ChatDraft draft) async {
    final view = _viewVersion;
    if (await draft.save()) {
      if (draft.hasAlternate) _mgr.notifyDraftCopy(draft.key);
      return;
    }
    if (!mounted || !_current(view) || !_canEditDraft || draft != _draft) return;
    if (draft.changedElsewhere) {
      _flushDraftNow();
    } else if (draft.needsSave && _routeCurrent) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(S.t('草稿未保存，请先复制内容。', 'Draft not saved. Copy the text first.'))),
      );
    }
  }

  void _switchDraft(DraftCopy? imageCopy) {
    final draft = _draft;
    if (!_routeCurrent || !_writable || draft == null || draft.key != _draftKey ||
        _pendingImage != null || !_st.acceptsInput(_session)) {
      return;
    }
    if (!draft.changedElsewhere) {
      if (imageCopy == null) {
        draft.switchAlternate();
        setState(_syncDraftText);
      } else {
        if (_mgr.imageDraft(_session, draft.key, consume: imageCopy) == null) return;
        final previous = draft.text;
        draft.edit(imageCopy.text, restrictToChat: true);
        draft.keepCopy(previous);
        setState(() {
          _syncDraftText();
          _mgr.attachImage(_imageOwner, _session, draft.key, imageCopy.image!,
              text: imageCopy.text, chatOnly: true);
        });
      }
    }
    _flushDraftNow();
  }

  Future<void> _pickImage() async {
    final draft = _draft;
    final key = _draftKey;
    if (!_writable || draft == null || draft.key != key) return;
    final caption = _inputCtrl.draftText;
    final previous = _composerImage;
    AgentSession? editor() {
      // A fast picker can finish before the options sheet has animated
      // out. The draft and owner identify the editor even while covered.
      if (!mounted ||
          _mgr.released ||
          _accessDenied ||
          _st.replaced(_session) ||
          !_session.canSend ||
          _draft != draft ||
          _draftKey != key ||
          _inputCtrl.draftText != caption ||
          _composerImage != previous) {
        return null;
      }
      return _session;
    }

    try {
      final attached = await _mgr.pickComposerImage(_imageOwner, _session, key, caption, editor: editor);
      if (attached && mounted && _writable) {
        AppPreferences.instance.hapticSelection();
        setState(() {});
      }
    } catch (e) {
      if (!mounted || !_writable || editor() == null) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))));
    }
  }

  Future<void> _stopStreaming(String expectedRunId) async {
    if (!_writable || _st.cancelling || !_st.canCancel || _st.liveRunId != expectedRunId) {
      return;
    }
    final view = _viewVersion;
    AppPreferences.instance.hapticSelection();
    final id = _session.id;
    final ok = await _mgr.stop(id, client: widget.client, expectedRunId: expectedRunId);
    if (!mounted || !_current(view)) return;
    if (ok) {
      _syncLiveFollow();
      unawaited(_pollLiveFollow());
    }
    if (!ok && _session.id == id) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(S.t('停止结果未确认，请核对任务状态', 'Stop unconfirmed. Check the task status.'))),
      );
      unawaited(_pollLiveFollow(whileStreaming: true));
    }
  }

  bool _isAccessFailure(Object e) => SessionStreamManager.invalidatesAccess(e);

  void _failAccess(Object error) {
    if (!mounted || _mgr.released) return;
    ++_viewVersion;
    _olderDraft = null;
    ++_historyVersion;
    _checkingView = null;
    _liveFollowTimer?.cancel();
    _liveFollowInFlight = false;
    final denied = _isAccessFailure(error);
    _retryHistoryOnConnect = !denied &&
        (error is TimeoutException ||
            error is SessionRequestException &&
                (error.statusCode == null || (error.statusCode ?? 0) >= 500));
    if (denied) _mgr.forgetDraftReceipts(_session);
    _clearSearch();
    setState(() {
      _loading = false;
      _loadingOlder = false;
      _accessPending = false;
      _accessDenied = denied;
      _voiceInputMode = false;
      _showArtifacts = false;
      _accessError = error is SessionAccessDenied || error is SessionRequestException
          ? error.toString()
          : S.t('电脑暂时没有响应，请检查连接后重试。', 'Computer not responding. Check the connection and retry.');
      if (denied) {
        if (error is SessionRequestException && error.statusCode == 401) {
          _invalidateCatalog();
        } else {
          _drawer.hideProject(_session);
        }
      }
    });
    _syncVoiceFocus();
    if (_st.replaced(_session)) return;
    if (denied) {
      if (_st.accessFailure == null) _mgr.revokeSession(_session.id);
    } else {
      _mgr.pauseSession(_session.id);
    }
  }

  Future<void> _loadHistory() async {
    if (_mgr.released || _checkingView == _viewVersion) return;
    _retryHistoryOnConnect = false;
    final view = _checkingView = _viewVersion;
    final version = ++_historyVersion;
    final targetId = _session.id;
    if (_accessError != null) {
      setState(() {
        _accessPending = true;
        _accessError = null;
        _accessDenied = false;
      });
    }
    try {
      final full = await widget.client.getSession(
        targetId,
        limit: AppPreferences.instance.initialMessageLimit,
      );
      final prefs = full.canSend ? await SharedPreferences.getInstance() : null;
      if (!_current(view) || version != _historyVersion || _session.id != targetId) {
        return;
      }
      if (!full.canView || !_matches(full)) throw const SessionAccessDenied();
      if (!_routeCurrent && _st.requiresRecheck(full)) {
        // A covered page's older lookup cannot supersede the new owner.
        // Resolve it again when this route returns to the foreground.
        _detached = true;
        return;
      }
      if (!full.canSend && _session.canSend) {
        if (!_st.replaced(_session)) _mgr.revokeSession(targetId);
      }
      _session = full;
      _mgr.syncDetails(full);
      _detached = false;
      if (_routeCurrent) _mgr.showSession(this, targetId);
      _accessPending = false;
      _accessDenied = false;
      _accessError = null;
      _olderDraft = null;
      _markReadWhenVisible();
      if (prefs != null) {
        _bindDraft(prefs);
        unawaited(_findOlderDraft());
      } else {
        _flushDraftNow();
        _draft = null;
        _setDraftText('');
      }
      _syncVoiceFocus();
      _mgr.seedHistory(
        targetId,
        full.messages,
        full.artifacts,
        startIndex: full.startIndex,
        totalMessages: full.totalMessages,
        hasMore: full.hasMore,
      );
      if (!mounted || _session.id != targetId) return;
      setState(() {
        if ((_selectedModel.isEmpty || _selectedModel.startsWith('MODEL_')) &&
            full.model.isNotEmpty) {
          _applyModelString(full.model);
        }
        _remoteRunId = _runningId(full);
        _loading = false;
        _lastMsgCount = _st.messages.length;
      });
      _syncLiveFollow();
      if (full.running && !_st.streaming) {
        _mgr.attachLiveStream(
          client: widget.client,
          session: _session,
          onSettled: () {
            if (_current(view) && _session.id == targetId) {
              unawaited(_pollLiveFollow());
            }
          },
        );
      }
      _scrollToBottom(force: true, jump: true);
    } catch (e) {
      if (!_current(view) || version != _historyVersion || _session.id != targetId) {
        return;
      }
      _failAccess(e);
    } finally {
      if (_checkingView == view) _checkingView = null;
    }
  }

  bool _isPlaceholderTitle(String t) {
    final s = t.trim().toLowerCase();
    return s.isEmpty ||
        s == '未命名会话' ||
        s == 'untitled session' ||
        s == '新会话' ||
        s == 'new session' ||
        s == _session.providerId.toLowerCase() ||
        s.startsWith('${_session.providerId.toLowerCase()} ');
  }

  Future<void> _send([String? overrideText]) async {
    if (!_writable) return;
    if (_sendPaused) {
      _flushDraftNow();
      return;
    }
    if (!_st.acceptsInput(_session)) {
      _flushDraftNow();
      _recheckAccess();
      return;
    }
    if (overrideText == null && _draft?.changedElsewhere == true) {
      final copiesOnly = _draft!.onlyCopiesChanged;
      // A permission-only change also invalidates a second tap on the
      // already rendered button, even when the text stays identical.
      if (!copiesOnly) _displayRevision++;
      _flushDraftNow();
      if (!copiesOnly) return;
    }
    final version = _viewVersion;
    final rawText = (overrideText ?? _inputCtrl.draftText).trim();
    // Voice, templates and Git actions must never consume another draft's attachment.
    final img = overrideText == null ? _pendingImage : null;
    if (rawText.isEmpty && img == null) return;
    final chatOnly = overrideText == null &&
        (_draft?.chatOnly == true || (img != null && _composerImage?.chatOnly == true));
    final submitted = _draft;
    if (overrideText == null) {
      _inputCtrl.clear();
      _flushDraftNow();
    }
    final revision = _composerRevision;
    if (_voiceDraftReview) setState(() => _voiceDraftReview = false);

    if (rawText.isNotEmpty && _isPlaceholderTitle(_session.title)) {
      final firstLine = rawText.split('\n').first.trim();
      final runes = firstLine.runes;
      final nextTitle = runes.length > 26
          ? '${String.fromCharCodes(runes.take(26))}...'
          : firstLine;
      final updated = AgentSession(
        id: _session.id,
        providerId: _session.providerId,
        projectName: _session.projectName,
        projectAccess: _session.projectAccess,
        canonicalSessionId: _session.canonicalSessionId,
        projectKey: _session.projectKey,
        originForm: _session.originForm,
        projectOrder: _session.projectOrder,
        threadOrder: _session.threadOrder,
        title: nextTitle,
        workdir: _session.workdir,
        model: _selectedModel.isNotEmpty ? _selectedModel : _session.model,
        running: true,
        updatedAt: DateTime.now(),
        source: _session.source,
        artifactCount: _session.artifactCount,
        remoteSessionId: _session.remoteSessionId,
      );
      _drawer.renamed(_session.title, updated);
      _session = updated;
      widget.onSessionUpdated?.call(updated);
    }

    setState(() {
      if (img != null) _mgr.removeImage(_imageOwner, _draftKey);
      _stickToBottom = true;
    });
    final hasRemote = (_session.remoteSessionId ?? '').trim().isNotEmpty;
    final sendModel = (!hasRemote || _userPickedModel) ? _selectedModel : '';
    final sendEffort = (!hasRemote || _userPickedEffort) ? _selectedEffort : '';
    final id = _session.id;
    try {
      final queued = await _mgr.enqueueOrSend(
        client: widget.client,
        session: _session,
        rawText: rawText,
        chatOnly: chatOnly,
        image: img,
        model: sendModel,
        reasoningEffort: sendEffort,
      );
      if (queued) AppPreferences.instance.hapticLight();
    } catch (e) {
      final active = _current(version) && _session.id == id && submitted == _draft;
      if (!active) {
        if (!_mgr.released && submitted != null && !_isAccessFailure(e)) {
          submitted.reconcile();
          submitted.keepCopy(rawText);
          if (await submitted.save()) _mgr.notifyDraftCopy(submitted.key);
        }
        return;
      }
      if (_isAccessFailure(e)) {
        _failAccess(e);
        return;
      }
      if (_routeCurrent && VoiceService.instance.target == _voiceTarget) {
        VoiceService.instance.interrupt();
      }
      // An empty editor may belong to a newer turn that was cleared or
      // queued. Never replace it or an alias's draft with a late rejection.
      if (_routeCurrent &&
          revision == _composerRevision &&
          submitted?.changedElsewhere != true &&
          _inputCtrl.draftText.isEmpty &&
          _pendingImage == null) {
        _displayRevision++;
        _inputCtrl.text = rawText;
        if (chatOnly) _draft?.edit(rawText, restrictToChat: true);
        if (img != null) {
          setState(() => _mgr.attachImage(_imageOwner, _session, _draftKey, img,
              text: rawText, chatOnly: chatOnly));
        }
      } else if (submitted != null) {
        _flushDraftNow();
        setState(() => submitted.keepCopy(rawText));
        _flushDraftNow();
      }
      if (mounted && _routeCurrent) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))));
      }
    }
  }

  void _updateSearch(String query) {
    final hits = matchMessageIndices(_st.messages, query);
    setState(() {
      _searchHits = hits;
      _searchHitCursor = hits.isEmpty ? 0 : hits.length - 1;
    });
    if (hits.isNotEmpty) _jumpToMessageIndex(hits[_searchHitCursor]);
  }

  void _stepSearch(int delta) {
    if (_searchHits.isEmpty) return;
    setState(() {
      _searchHitCursor = (_searchHitCursor + delta + _searchHits.length) % _searchHits.length;
    });
    _jumpToMessageIndex(_searchHits[_searchHitCursor]);
  }

  void _jumpToMessageIndex(int msgIndex) {
    if (!_scrollCtrl.hasClients || _st.messages.length <= 1) return;
    final ratio = (msgIndex / (_st.messages.length - 1)).clamp(0.0, 1.0);
    final target = (_scrollCtrl.position.maxScrollExtent * ratio).clamp(
      0.0,
      _scrollCtrl.position.maxScrollExtent,
    );
    _scrollCtrl.animateTo(
      target,
      duration: const Duration(milliseconds: 240),
      curve: Curves.easeOutCubic,
    );
  }

  Future<void> _copyTranscriptMarkdown() async {
    final md = formatTranscriptMarkdown(_session, _st.messages);
    await Clipboard.setData(ClipboardData(text: md));
    if (!mounted) return;
    AppPreferences.instance.hapticSelection();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          S.t(
            '已复制本会话 Markdown（${_st.messages.length} 条消息）',
            'Copied Markdown transcript (${_st.messages.length} messages)',
          ),
        ),
      ),
    );
  }

  Future<void> _reviewReply(int view, ChatMessage selected) async {
    if (!_current(view) || _guarded || !_routeCurrent) return;
    final session = _session;
    final host = widget.client.device;
    final state = _st;
    final target = session.sendTarget;
    final canControl = session.projectAccess == 'control';
    TurnReview? read() {
      if (!_current(view) || _guarded || !identical(state, _st) ||
          _session.id != session.id || _session.sendTarget != target ||
          pairingKey(host) != pairingKey(widget.client.device) ||
          state.accessFailure != null || state.requiresRecheck(_session)) {
        return null;
      }
      return TurnReview.find(state.messages, selected);
    }
    final original = read();
    if (original == null) return;
    final key = original.acceptanceKey(host, session);
    bool current() {
      final latest = read();
      return latest != null && latest.execution == original.execution;
    }

    FocusScope.of(context).unfocus();
    final destination = await showModalBottomSheet<ReviewDestination>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => ListenableBuilder(
        listenable: state.tick,
        builder: (_, _) {
          final latest = read();
          final valid = latest != null && latest.execution == original.execution;
          final live = state.toolTraces[selected.id];
          return TurnResultSheet(
            review: valid ? latest : null,
            files: valid ? List.of(state.artifacts) : const [],
            steps: !valid ? const [] : live == null || live.isEmpty
                ? selected.toolSteps
                : [for (final s in live) SavedToolStep(toolName: s.toolName, summary: s.detail)],
            canControl: valid && canControl,
            acceptanceKey: valid ? key : null,
            current: current,
          );
        },
      ),
    );
    if (!mounted || destination == null || !current() || ModalRoute.isCurrentOf(context) != true) return;
    switch (destination) {
      case ReviewDiff():
        if (canControl) await _openGitDiff();
      case ReviewWeb(:final url):
        if (canControl && LocalhostPreviewTarget.extractFromText(selected.content).any((u) => u.rawUrl == url)) {
          await openRemoteLocalhostPreview(context, host, url);
        }
      case ReviewFile(:final file):
        await _openArtifact(view, file);
    }
  }

  Future<void> _openArtifact(int view, ArtifactItem file) async {
    if (!_current(view) || _guarded) return;
    final state = _st;
    final session = _session;
    final client = widget.client;
    var invalidated = false;
    bool canRead() {
      // An old preview cannot come back to life after a later re-grant.
      invalidated |= !_current(view) || _guarded || !identical(state, _st) ||
          _session.id != session.id || _session.sendTarget != session.sendTarget ||
          pairingKey(client.device) != pairingKey(widget.client.device) ||
          state.accessFailure != null || state.requiresRecheck(_session) ||
          !_session.canView || !state.artifacts.any(file.sameFile);
      return !invalidated;
    }
    if (!canRead()) return;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => ListenableBuilder(
        listenable: state.tick,
        builder: (_, _) => canRead()
            ? ArtifactViewerScreen(
                client: client, sessionId: session.id, item: file, canRead: canRead,
              )
            : Scaffold(
                appBar: AppBar(),
                body: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(S.t('文件或权限已变化，请返回会话重新打开。', 'File or access changed. Reopen from the chat.')),
                  ),
                ),
              ),
      ),
    ));
  }

  Future<void> _openGitDiff() async {
    AppPreferences.instance.hapticLight();
    final view = _viewVersion;
    final prompt = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) => GitDiffScreen(client: widget.client, session: _session),
      ),
    );
    if (!_current(view) || !_writable || prompt == null || prompt.trim().isEmpty) {
      return;
    }
    if (prompt.startsWith('DRAFT:')) {
      final draft = prompt.substring('DRAFT:'.length);
      _insertTemplateText(draft);
      setState(() => _voiceInputMode = false);
      return;
    }
    await _send(prompt);
  }

  void _insertTemplateText(String text) {
    final cur = _inputCtrl.text;
    final next = cur.isEmpty ? text : '$cur\n$text';
    _inputCtrl.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    );
  }

  void _scrollToBottom({bool force = false, bool jump = false}) {
    if (!force && !_stickToBottom) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollCtrl.hasClients) return;
      final max = _scrollCtrl.position.maxScrollExtent;
      if (jump) {
        _scrollCtrl.jumpTo(max);
        // Settle once more after lazy markdown widgets finish measuring height.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !_scrollCtrl.hasClients) return;
          final nextMax = _scrollCtrl.position.maxScrollExtent;
          if ((nextMax - _scrollCtrl.position.pixels).abs() > 2) {
            _scrollCtrl.jumpTo(nextMax);
          }
        });
      } else {
        if ((max - _scrollCtrl.position.pixels).abs() <= 2) return;
        _scrollCtrl.animateTo(
          max,
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOut,
        );
      }
    });
  }

  void _closeSearch() => setState(() {
    _searching = false;
    _searchCtrl.clear();
    _searchHits = const [];
    _searchHitCursor = 0;
  });

  @override
  Widget build(BuildContext context) => PopScope<void>(
    canPop: !_searching && !_showArtifacts,
    onPopInvokedWithResult: (popped, _) {
      if (popped) {
        // dispose runs after the exit animation, too late for the page below.
        _flushDraftNow(leaving: true);
        return;
      }
      if (_scaffoldKey.currentState?.isDrawerOpen == true) {
        _scaffoldKey.currentState?.closeDrawer();
      } else if (_searching) {
        _closeSearch();
      } else if (_showArtifacts) {
        setState(() => _showArtifacts = false);
      }
    },
    child: _buildPage(context),
  );

  Widget _buildPage(BuildContext context) {
    final p = context.palette;
    final view = _viewVersion;
    if (_mgr.released) {
      return Scaffold(
        appBar: AppBar(),
        body: Center(
          child: Text(S.t('设备绑定已变化，请返回设备列表。', 'The pairing changed. Return to the device list.')),
        ),
      );
    }
    final messages = _st.messages;
    final artifacts = _st.artifacts;
    final imageCopy = _writable && _pendingImage == null && _draft != null
        ? _mgr.imageDraft(_session, _draft!.key)
        : null;
    final streaming = _st.streaming;
    final statusHint = _phoneOffline
        ? S.t('手机离线，恢复连接后可发送', 'Phone offline. Send when reconnected.')
        : _st.statusHint ??
        (_remoteRunning && !streaming
            ? S.t('电脑端运行中 · 正在实时同步输出', 'Running on desktop · syncing live')
            : null);
    final otherRunning = _mgr.streamingSessionIds.where((id) => id != _session.id).length;

    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: p.canvas,
      drawer: SessionSwitcherDrawer(
        key: ValueKey((_session.id, _accessDenied, _policyRevision)),
        currentUnavailable: _accessDenied || (_accessPending && _catalogInvalidated),
        deviceId: widget.client.device.id,
        device: widget.client.device,
        currentSession: _session,
        allSessions: _drawer.rows,
        onSelect: (next) {
          if (!_current(view)) return;
          final target = _drawer.rows
              .where(
                (s) =>
                    s.id == next.id &&
                    s.canView &&
                    s.sendTarget == next.sendTarget,
              )
              .firstOrNull;
          if (target != null) unawaited(_switchSession(target));
        },
        onCreateInProject: widget.providers.isEmpty || !canCreateFromSession(_session) || _guarded
            ? null
            : _createInCurrentProject,
      ),
      appBar: AppBar(
        backgroundColor: p.canvas,
        shape: Border(bottom: BorderSide(color: p.border, width: .7)),
        leading: IconButton(
          tooltip: S.t('返回', 'Back'),
          icon: const Icon(Icons.arrow_back_rounded, size: 22),
          onPressed: () => Navigator.of(context).pop(),
        ),
        toolbarHeight: (MediaQuery.textScalerOf(context).scale(16) * 3.2 + 12).clamp(70, 128).toDouble(),
        titleSpacing: 0,
        title: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () => _scaffoldKey.currentState?.openDrawer(),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        _accessDenied ? S.t('会话不可用', 'Session unavailable') : _session.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 16,
                          height: 1.35,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(width: 2),
                    Stack(
                      clipBehavior: Clip.none,
                      children: [
                        Icon(Icons.keyboard_arrow_down_rounded, size: 18, color: p.textSecondary),
                        if (otherRunning > 0)
                          Positioned(
                            right: -2,
                            top: -1,
                            child: Container(
                              width: 7,
                              height: 7,
                              decoration: BoxDecoration(
                                color: p.brandStart,
                                shape: BoxShape.circle,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
                Text(
                  [
                    widget.client.device.name,
                    if (!_accessDenied) _session.displayProjectName,
                    if (!_accessDenied && _session.displayOriginLabel.isNotEmpty)
                      _session.displayOriginLabel,
                  ].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: p.textSecondary, fontSize: 13, height: 1.4),
                ),
              ],
            ),
          ),
        ),
        actions: [
          if (!_guarded)
            PopupMenuButton<String>(
              padding: EdgeInsets.zero,
              tooltip: S.t('更多操作', 'More'),
              icon: Icon(Icons.more_horiz, size: 22, color: p.textPrimary),
              onSelected: (action) async {
                if (!_current(view) || _guarded) return;
                if (action == 'artifacts') {
                  setState(() => _showArtifacts = !_showArtifacts);
                } else if (action == 'git' && _session.canControl) {
                  await _openGitDiff();
                } else if (action == 'terminal' && _session.canControl) {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => TerminalSessionScreen.bridge(
                        client: widget.client,
                        title: '${_session.displayProjectName} · Shell',
                        initialCwd: _session.workdir,
                      ),
                    ),
                  );
                } else if (action == 'refresh') {
                  _recheckAccess();
                } else if (action == 'watch') {
                  await WorkspacePrefs.instance
                      .forDevice(widget.client.device.id)
                      .toggleWatchSession(_session.id);
                  unawaited(
                    widget.client.putWorkspaceSync({
                      'watchedSessions': WorkspacePrefs.instance
                          .forDevice(widget.client.device.id)
                          .watchedSessions
                          .toList(),
                    }),
                  );
                  AppPreferences.instance.hapticLight();
                  if (!context.mounted) return;
                  final nowOn = WorkspacePrefs.instance
                      .forDevice(widget.client.device.id)
                      .isSessionWatched(_session.id);
                  ScaffoldMessenger.of(context)
                    ..hideCurrentSnackBar()
                    ..showSnackBar(
                      SnackBar(
                        duration: const Duration(seconds: 2),
                        content: Text(
                          nowOn
                              ? S.t(
                                  '已设为重要会话：结束后将弹窗强提醒',
                                  'Marked important: high-priority alert when done',
                                )
                              : S.t('已取消重要会话提醒', 'Important alert disabled'),
                        ),
                      ),
                    );
                } else if (action == 'switch') {
                  _scaffoldKey.currentState?.openDrawer();
                } else if (action == 'search') {
                  setState(() {
                    _showArtifacts = false;
                    _searching = !_searching;
                    if (!_searching) {
                      _searchCtrl.clear();
                      _searchHits = const [];
                      _searchHitCursor = 0;
                    }
                  });
                } else if (action == 'export') {
                  unawaited(_copyTranscriptMarkdown());
                }
              },
              itemBuilder: (_) {
                final watched = WorkspacePrefs.instance
                    .forDevice(widget.client.device.id)
                    .isSessionWatched(_session.id);
                PopupMenuItem<String> action(String id, IconData icon, String title) =>
                    PopupMenuItem(
                      value: id,
                      child: Row(
                        children: [
                          Icon(icon, size: 18),
                          const SizedBox(width: 12),
                          Flexible(child: Text(title)),
                        ],
                      ),
                    );
                return [
                  if (artifacts.isNotEmpty || _showArtifacts)
                    action(
                      'artifacts',
                      LucideIcons.folderOpen,
                      _showArtifacts
                          ? S.t('返回对话', 'Back to chat')
                          : S.t('工件（${artifacts.length}）', 'Artifacts (${artifacts.length})'),
                    ),
                  if (_session.canControl)
                    action('git', LucideIcons.gitBranch, S.t('代码变更', 'Git diff')),
                  if (_session.canControl)
                    action('terminal', LucideIcons.terminal, S.t('项目终端', 'Project terminal')),
                  action('refresh', LucideIcons.refreshCw, S.t('刷新会话', 'Refresh session')),
                  action(
                    'watch',
                    watched ? LucideIcons.bellRing : LucideIcons.bell,
                    watched
                        ? S.t('关闭结束强提醒', 'Disable finish alert')
                        : S.t('开启结束强提醒', 'Alert when finished'),
                  ),
                  action('switch', Icons.swap_horiz_rounded, S.t('切换会话', 'Switch Session')),
                  action('search', LucideIcons.search, S.t('搜索消息', 'Search Messages')),
                  action(
                    'export',
                    LucideIcons.fileText,
                    S.t('复制对话 Markdown', 'Copy Transcript (MD)'),
                  ),
                ];
              },
            ),
        ],
      ),
      body: _guarded
          ? _accessPanel(p)
          : _showArtifacts
          ? _buildArtifactList(p, artifacts)
          : LayoutBuilder(
              builder: (context, constraints) {
                final height = constraints.maxHeight;
                return Column(
                  children: [
                    ConstrainedBox(
                      constraints: BoxConstraints(maxHeight: height * .32),
                      child: SingleChildScrollView(
                        child: Column(
                          children: [
                            if (_searching)
                              ChatSearchBar(
                                controller: _searchCtrl,
                                matchCount: _searchHits.length,
                                activeMatchPos: _searchHitCursor,
                                onChanged: _updateSearch,
                                onPrev: () => _stepSearch(-1),
                                onNext: () => _stepSearch(1),
                                onClose: _closeSearch,
                              ),
                            if (_session.canControl)
                              ApprovalBanner(
                                deviceId: widget.client.device.id,
                                sessionId: _session.id,
                                remoteSessionId: _session.projectAccess.isEmpty
                                    ? _session.remoteSessionId
                                    : null,
                              ),
                            if (_writable && _composerImage?.parked == true)
                              TextButton(
                                key: const Key('restore_draft_image'),
                                onPressed: () {
                                  if (_current(view)) _restoreImage();
                                },
                                child: Text(
                                  S.t('草稿已变化，重新附加原图片', 'Draft changed. Reattach image'),
                                ),
                              ),
                            if (_writable && _pendingImage == null &&
                                (imageCopy != null || _draft?.hasAlternate == true))
                              TextButton(
                                key: const Key('switch_draft_copy'),
                                onPressed: () {
                                  if (_current(view)) _switchDraft(imageCopy);
                                },
                                child: Text(
                                  imageCopy == null
                                      ? S.t('切换草稿，发送前请核对会话记录', 'Switch drafts. Check history before sending.')
                                      : S.t('找回图片和草稿，发送前请核对会话记录', 'Recover image and draft. Check history before sending.'),
                                ),
                              )
                            else if (_writable && _olderDraft != null && _pendingImage == null)
                              ValueListenableBuilder<TextEditingValue>(
                                valueListenable: _inputCtrl,
                                builder: (context, value, child) => _inputCtrl.draftText.isEmpty
                                    ? TextButton(
                                        key: const Key('recover_legacy_draft'),
                                        onPressed: _recoverLegacyDraft,
                                        child: Text(S.t('找回旧版草稿', 'Recover an older draft')),
                                      )
                                    : const SizedBox.shrink(),
                              ),
                            if (_writable && _st.needsControlUpgrade)
                              Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                                child: Text(
                                  S.t(
                                    '当前版本无法安全控制这些任务。请在电脑上操作，任务结束后更新 Studio 和 Go。',
                                    'Manage these tasks on your computer. Update Studio and Go when tasks finish to enable safe controls.',
                                  ),
                                  key: const Key('task_control_upgrade'),
                                  style: TextStyle(color: p.textSecondary, fontSize: 13),
                                ),
                              ),
                            _taskStrip(p, statusHint, streaming),
                          ],
                        ),
                      ),
                    ),
                    Expanded(
                      child: _loading && messages.isEmpty
                          ? const Center(child: CircularProgressIndicator())
                          : messages.isEmpty
                          ? !_writable
                                ? Center(child: Text(S.t('暂无消息', 'No messages yet')))
                                : ChatEmptyStarter(
                                    providerId: _session.providerId,
                                    projectName: _session.displayProjectName,
                                    modelName: _displayModelName(),
                                    onPickPrompt: (prompt) => unawaited(_send(prompt)),
                                  )
                          : Stack(
                              children: [
                                ListView.builder(
                                  controller: _scrollCtrl,
                                  physics: const AlwaysScrollableScrollPhysics(),
                                  padding: const EdgeInsets.all(16),
                                  itemCount: messages.length + (_st.hasMore ? 1 : 0),
                                  itemBuilder: (_, rawIdx) {
                                    if (_st.hasMore && rawIdx == 0) {
                                      return Padding(
                                        padding: const EdgeInsets.only(bottom: 12),
                                        child: Center(
                                          child: _loadingOlder
                                              ? Row(
                                                  mainAxisSize: MainAxisSize.min,
                                                  children: [
                                                    SizedBox(
                                                      width: 13,
                                                      height: 13,
                                                      child: CircularProgressIndicator(
                                                        strokeWidth: 1.8,
                                                        color: p.textSecondary,
                                                      ),
                                                    ),
                                                    const SizedBox(width: 8),
                                                    Text(
                                                      S.t(
                                                        '加载更早消息...',
                                                        'Loading earlier messages...',
                                                      ),
                                                      style: TextStyle(
                                                        color: p.textSecondary,
                                                        fontSize: 12,
                                                      ),
                                                    ),
                                                  ],
                                                )
                                              : InkWell(
                                                  borderRadius: BorderRadius.circular(12),
                                                  onTap: _loadOlderMessages,
                                                  child: Padding(
                                                    padding: const EdgeInsets.symmetric(
                                                      horizontal: 10,
                                                      vertical: 5,
                                                    ),
                                                    child: Text(
                                                      S.t(
                                                        '向上滑动或点击加载更早消息（还有 ${_st.startIndex} 条）',
                                                        'Scroll up or tap to load earlier (${_st.startIndex} more)',
                                                      ),
                                                      style: TextStyle(
                                                        color: p.textSecondary,
                                                        fontSize: 11.5,
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                        ),
                                      );
                                    }
                                    final i = _st.hasMore ? rawIdx - 1 : rawIdx;
                                    final msg = messages[i];
                                    final liveTraces = _st.toolTraces[msg.id];
                                    final traces = (liveTraces != null && liveTraces.isNotEmpty)
                                        ? liveTraces
                                        : [
                                            for (final st in msg.toolSteps)
                                              ToolTraceStep(
                                                toolName: st.toolName,
                                                detail: st.summary,
                                                timestamp: msg.createdAt,
                                              ),
                                          ];
                                    final liveThought =
                                        _st.thoughts[msg.id]?.toString().trim() ?? '';
                                    final thought = liveThought.isNotEmpty
                                        ? liveThought
                                        : msg.thought.trim();
                                    final isLastStreaming =
                                        streaming &&
                                        msg.role == 'assistant' &&
                                        i == messages.length - 1;
                                    final hideEmptyAssistantBubble =
                                        msg.role == 'assistant' &&
                                        msg.content.trim().isEmpty &&
                                        !isLastStreaming &&
                                        (traces.isNotEmpty || thought.isNotEmpty);
                                    final stopNotice = _st.isStopNotice(msg);
                                    final bubble = ChatBubble(
                                      message: msg,
                                      provider: _session.providerId,
                                      origin: _session.displayOriginLabel,
                                      isStreaming: isLastStreaming,
                                      onReview: msg.role != 'assistant' || isLastStreaming
                                          ? null
                                          : () => _reviewReply(view, msg),
                                      onOpenLocalPreview: !_session.canControl
                                          ? null
                                          : (url) {
                                              if (_current(view) &&
                                                  !_guarded &&
                                                  _session.canControl) {
                                                unawaited(
                                                  openRemoteLocalhostPreview(
                                                    context,
                                                    widget.client.device,
                                                    url,
                                                  ),
                                                );
                                              }
                                            },
                                      onQuote: !_writable
                                          ? null
                                          : (q) {
                                              if (!_current(view) || !_writable) {
                                                return;
                                              }
                                              _inputCtrl.quoteReply(q);
                                            },
                                      // Never resend by guessing which user bubble preceded an
                                      // error. Only a retained queue snapshot is retryable.
                                      onRetry: msg.role == 'error' && _writable && !stopNotice
                                          ? () {
                                              if (_current(view)) {
                                                _recheckAccess();
                                              }
                                            }
                                          : null,
                                    );
                                    final isSearchFocus =
                                        _searching &&
                                        _searchHits.isNotEmpty &&
                                        _searchHits[_searchHitCursor] == i;
                                    final contentCol = (traces.isEmpty && thought.isEmpty && !stopNotice)
                                        ? bubble
                                        : Column(
                                            crossAxisAlignment: CrossAxisAlignment.stretch,
                                            children: [
                                              if (traces.isNotEmpty || thought.isNotEmpty)
                                                ToolTraceCard(
                                                  steps: traces,
                                                  thought: thought,
                                                  running: isLastStreaming,
                                                ),
                                              if (!hideEmptyAssistantBubble) bubble,
                                              if (stopNotice)
                                                Align(
                                                  alignment: AlignmentDirectional.centerEnd,
                                                  child: TextButton(
                                                    onPressed: () {
                                                      if (_current(view) && !_guarded) {
                                                        _mgr.dismissStopNotice(_session.id, msg);
                                                      }
                                                    },
                                                    child: Text(S.t('知道了', 'Dismiss')),
                                                  ),
                                                ),
                                            ],
                                          );
                                    final wrapped = !isSearchFocus
                                        ? contentCol
                                        : Container(
                                            decoration: BoxDecoration(
                                              borderRadius: BorderRadius.circular(14),
                                              border: Border.all(
                                                color: const Color(0xFFF59E0B),
                                                width: 1.5,
                                              ),
                                            ),
                                            padding: const EdgeInsets.all(2),
                                            child: contentCol,
                                          );
                                    return KeyedSubtree(
                                      key: ValueKey('msg_${msg.id}'),
                                      child: wrapped,
                                    );
                                  },
                                ),
                                Positioned(
                                  right: 16,
                                  bottom: 14,
                                  child: IgnorePointer(
                                    ignoring: _stickToBottom,
                                    child: AnimatedOpacity(
                                      opacity: _stickToBottom ? 0.0 : 1.0,
                                      duration: const Duration(milliseconds: 180),
                                      curve: Curves.easeOutCubic,
                                      child: AnimatedScale(
                                        scale: _stickToBottom ? 0.8 : 1.0,
                                        duration: const Duration(milliseconds: 180),
                                        curve: Curves.easeOutCubic,
                                        child: FloatingActionButton.small(
                                          heroTag: 'scroll_bottom',
                                          backgroundColor: streaming ? p.solid : p.surfaceElevated,
                                          foregroundColor: streaming ? Colors.white : p.textPrimary,
                                          onPressed: () {
                                            AppPreferences.instance.hapticLight();
                                            setState(() => _stickToBottom = true);
                                            _scrollToBottom(force: true);
                                          },
                                          child: Icon(
                                            streaming
                                                ? LucideIcons.chevronsDown
                                                : Icons.arrow_downward_rounded,
                                            size: 18,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                    ),
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxHeight: height * (_st.combinedQueue.isEmpty ? .60 : .68),
                      ),
                      child: SingleChildScrollView(
                        reverse: true,
                        child: _session.canSend
                            ? _buildComposer(p, streaming)
                            : SafeArea(
                                top: false,
                                child: Padding(
                                  padding: const EdgeInsets.all(14),
                                  child: Text(
                                    S.t('此项目仅可查看历史和进度', 'View-only project · history and progress'),
                                  ),
                                ),
                              ),
                      ),
                    ),
                  ],
                );
              },
            ),
    );
  }

  Widget _accessPanel(AppPalette p) {
    final checking = _accessPending && _accessError == null;
    final localDraft = _detached && _canEditDraft && _draft != null;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (localDraft)
              Icon(Icons.edit_note_rounded, color: p.textSecondary)
            else if (checking)
              const SizedBox.square(dimension: 24, child: CircularProgressIndicator(strokeWidth: 2))
            else
              Icon(
                _accessDenied ? Icons.lock_outline : LucideIcons.wifiOff,
                size: 28,
                color: p.textSecondary,
              ),
            const SizedBox(height: 12),
            Text(
              localDraft
                  ? S.t(
                      '此会话已变更。可以继续编辑本地草稿，重新确认原项目后才能发送。',
                      'Session changed. Edit the local draft here. Verify the original project to send.',
                    )
                  : checking
                  ? S.t('正在核对项目权限…', 'Checking project access…')
                  : _accessError ?? AgentSession.accessHint,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 15, color: p.textPrimary, height: 1.5),
            ),
            if (localDraft) ReplyPreview(_inputCtrl),
            if (localDraft)
              TextField(
                controller: _inputCtrl,
                minLines: 2,
                maxLines: 6,
                decoration: InputDecoration(
                  labelText: S.t('本地草稿', 'Local draft'),
                  suffixIcon: IconButton(
                    key: const Key('chat-send'),
                    tooltip: S.t('请先确认原项目', 'Verify the original project first'),
                    onPressed: null,
                    icon: const Icon(Icons.arrow_upward_rounded),
                  ),
                ),
              ),
            if (!checking)
              TextButton(
                key: const Key('chat-retry'),
                onPressed: _loadHistory,
                child: Text(S.t('重新检查', 'Check again')),
              ),
            TextButton(
              onPressed: () => _scaffoldKey.currentState?.openDrawer(),
              child: Text(S.t('切换会话', 'Switch session')),
            ),
          ],
        ),
      ),
    );
  }

  Widget _taskStrip(AppPalette p, String? hint, bool streaming) {
    final expected = _st.liveRunId;
    final view = _viewVersion;
    final voice = VoiceService.instance;
    return ListenableBuilder(
      listenable: Listenable.merge([voice, _bus.disconnectedBannerNotifier]),
      builder: (context, _) {
        // Status events and the reply have separate connections. Losing events
        // must not hide a delivery warning, a live reply or its recovery state.
        final disconnected = !_loading && !_phoneOffline && _bus.disconnectedBannerNotifier.value;
        final checkResult = !_phoneOffline && _st.needsResultCheck;
        final speaking = voice.speakingMessageId != null && voice.target == _voiceTarget;
        final canStop = streaming && _writable && _st.canCancel && expected.isNotEmpty;
        if (!disconnected && !speaking && !streaming && (hint == null || hint.isEmpty)) {
          return const SizedBox.shrink();
        }
        final showHint = hint?.isNotEmpty == true &&
            (_phoneOffline || checkResult || _st.recovering || (disconnected && _st.statusHint != null));
        final text = showHint
            ? hint!
            : disconnected
            ? S.t('正在恢复状态同步', 'Reconnecting to status updates')
            : speaking
            ? S.t('正在播报回复', 'Speaking reply')
            : hint?.isNotEmpty == true
            ? hint!
            : S.t('任务运行中', 'Running');
        return ColoredBox(
          color: p.surfaceElevated,
          child: Padding(
            padding: const EdgeInsets.only(left: 16, right: 4),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Row(
                children: [
                  Icon(
                    _phoneOffline
                        ? LucideIcons.wifiOff
                        : speaking
                        ? LucideIcons.volume2
                        : LucideIcons.activity,
                    size: 16,
                    color: _phoneOffline ? p.danger : p.brandStart,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      text,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 13, height: 1.4, color: p.textPrimary),
                    ),
                  ),
                  if (disconnected || checkResult)
                    IconButton(
                      key: checkResult ? const Key('chat-check-result') : null,
                      tooltip: checkResult
                          ? S.t('核对会话结果', 'Check session result')
                          : S.t('重新连接状态同步', 'Reconnect to status updates'),
                      icon: const Icon(LucideIcons.refreshCw, size: 18),
                      onPressed: () {
                        if (!_current(view)) return;
                        if (disconnected) _bus.reconnectNow();
                        unawaited(_pollLiveFollow(whileStreaming: true));
                      },
                    ),
                  if (speaking)
                    IconButton(
                      tooltip: S.t('停止播报', 'Stop playback'),
                      icon: const Icon(LucideIcons.volumeX, size: 18),
                      onPressed: voice.stopSpeaking,
                    ),
                  if (canStop)
                    TextButton.icon(
                      onPressed: _st.cancelling
                          ? null
                          : () {
                              if (_current(view)) _stopStreaming(expected);
                            },
                      icon: const Icon(Icons.stop_rounded, size: 18),
                      label: Text(S.t('停止', 'Stop')),
                      style: TextButton.styleFrom(foregroundColor: p.danger),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _composerOptions(bool model) async {
    final view = _viewVersion;
    bool current() => _current(view) && _writable;
    final choice = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (sheet) {
        Widget option(String key, IconData icon, String title, [String? subtitle]) => ListTile(
          leading: Icon(icon),
          title: Text(title),
          subtitle: subtitle == null ? null : Text(subtitle),
          onTap: () => Navigator.pop(sheet, key),
        );
        return SafeArea(
          top: false,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (model) ...[
                  option('model', LucideIcons.box, S.t('选择模型', 'Model'), _displayModelName()),
                  if (_activeModelOption?.reasoningLevels.isNotEmpty == true)
                    option(
                      'effort',
                      LucideIcons.brain,
                      S.t('推理强度', 'Reasoning effort'),
                      effortShortLabel(_selectedEffort),
                    ),
                ] else ...[
                  option('image', LucideIcons.image, S.t('添加图片', 'Attach image')),
                  option('templates', LucideIcons.sparkles, S.t('提示词模板', 'Prompt templates')),
                ],
              ],
            ),
          ),
        );
      },
    );
    if (choice == null || !current()) return;
    switch (choice) {
      case 'model':
        await _pickModel();
      case 'effort':
        await _pickEffort();
      case 'image':
        await _pickImage();
      case 'templates':
        if (!mounted) return;
        await showPromptTemplateSheet(
          context,
          onSend: (text) {
            if (current()) _send(text);
          },
          onInsert: (text) {
            if (!current()) return;
            _insertTemplateText(text);
            setState(() => _voiceInputMode = false);
          },
        );
    }
  }

  Widget _buildComposer(AppPalette p, bool streaming) {
    final view = _viewVersion;
    final attached = _pendingImage;
    final id = _session.id;
    final queue = _st.combinedQueue;
    final next = queue.where((q) => !q.id.startsWith('srv:') || !q.interrupted).firstOrNull;
    final voice = VoiceService.instance;
    bool canAct() => _current(view) && _writable && id == _session.id;
    final hasModels = _currentModels.isNotEmpty || _selectedModel.isNotEmpty;
    final width = MediaQuery.sizeOf(context).width;
    // On narrow toolbars the + menu still provides both attachments and templates.
    final modelScale = MediaQuery.textScalerOf(context).scale(13) / 13;
    final showTemplates = !_voiceInputMode && width >= (hasModels ? 264 + 132 * modelScale : 272);
    final available = MediaQuery.sizeOf(context).height - MediaQuery.viewInsetsOf(context).bottom;
    final effort = _activeModelOption?.reasoningLevels.isNotEmpty == true
        ? ' · ${effortShortLabel(_selectedEffort)}'
        : '';
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            PromptQueueBanner(
              key: ValueKey((id, view)),
              queue: queue,
              compactWhileTyping: MediaQuery.viewInsetsOf(context).bottom > 0,
              dispatchBlocked: _st.queueDispatchBlocked || _phoneOffline,
              canControl: _session.canControl,
              onRemove: (qid) {
                if (canAct()) _mgr.removeQueued(id, qid, client: widget.client);
              },
              onClear: () {
                if (canAct()) {
                  _mgr.clearQueue(id, client: widget.client, visible: queue);
                }
              },
              onResumeSend: () {
                if (canAct() && next != null) {
                  _mgr.flushNextQueued(id, client: widget.client, expectedId: next.id);
                }
              },
            ),
            if (_voiceDraftReview && !_voiceInputMode) ...[
              const SizedBox(height: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: p.brandStart.withValues(alpha: 0.09),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: p.brandStart.withValues(alpha: 0.30)),
                ),
                child: Row(
                  children: [
                    Icon(LucideIcons.mic, size: 13.5, color: p.brandStart),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        S.t('语音已转写，可直接编辑后发送', 'Voice transcribed — edit or send'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: p.textPrimary,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                    TextButton(
                      style: TextButton.styleFrom(
                        minimumSize: const Size(0, 26),
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: () {
                        _inputCtrl.clear();
                        setState(() {
                          _voiceDraftReview = false;
                          _voiceInputMode = true;
                        });
                      },
                      child: Text(S.t('重录', 'Redo'), style: const TextStyle(fontSize: 11.5)),
                    ),
                    InkWell(
                      borderRadius: BorderRadius.circular(999),
                      onTap: () => setState(() => _voiceDraftReview = false),
                      child: Padding(
                        padding: const EdgeInsets.all(2),
                        child: Icon(Icons.close_rounded, size: 15, color: p.textSecondary),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            if (attached != null) ...[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: p.surfaceElevated,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: p.border),
                ),
                child: Row(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: Image.memory(
                        attached.bytes,
                        width: 36,
                        height: 36,
                        fit: BoxFit.cover,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        attached.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: p.textPrimary, fontSize: 12),
                      ),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      icon: Icon(Icons.close_rounded, size: 18, color: p.textSecondary),
                      onPressed: () {
                        if (canAct() && identical(attached, _pendingImage)) {
                          setState(() => _mgr.removeImage(_imageOwner, _draftKey));
                        }
                      },
                    ),
                  ],
                ),
              ),
            ],
            if (!_voiceInputMode &&
                available >= 540 &&
                attached == null &&
                queue.isEmpty &&
                !_voiceDraftReview)
              PromptShortcuts(
                onInsert: (text) {
                  if (canAct()) _insertTemplateText(text);
                },
              ),
            const SizedBox(height: 5),
            PromptSurface(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ReplyPreview(_inputCtrl),
                  if (_voiceInputMode)
                    ListenableBuilder(
                      listenable: voice,
                      builder: (_, _) => VoiceHoldToTalkBar(
                        key: ValueKey(('voice_bar', _voiceTarget, view)),
                        height: 48,
                        destination: _voiceTarget,
                        disabled: false,
                        autoListen: voice.loopEnabled,
                        onTranscribed: (text) {
                          if (canAct()) _onVoiceTranscribed(text);
                        },
                        onTranscribedForEdit: (text) {
                          if (canAct()) {
                            _onVoiceTranscribed(text, forceEdit: true);
                          }
                        },
                        onError: (msg) {
                          if (canAct()) {
                            ScaffoldMessenger.of(context)
                                .showSnackBar(SnackBar(content: Text(msg)));
                          }
                        },
                      ),
                    )
                  else
                    TextField(
                      key: ValueKey(('composer', id)),
                      controller: _inputCtrl,
                      minLines: available >= 540 ? 2 : 1,
                      maxLines: 5,
                      keyboardType: TextInputType.multiline,
                      textInputAction: TextInputAction.newline,
                      style: TextStyle(color: p.textPrimary, fontSize: 16, height: 1.5),
                      decoration: InputDecoration(
                        isDense: true,
                        filled: false,
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        contentPadding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
                        hintText: streaming
                            ? S.t('输入下一条指令…', 'Queue next prompt…')
                            : S.t('输入任务指令…', 'Enter prompt…'),
                        hintStyle: TextStyle(fontSize: 16, color: p.textSecondary),
                      ),
                    ),
                  Row(
                    children: [
                      IconButton(
                        tooltip: S.t('图片与模板', 'Attachments and templates'),
                        icon: const Icon(LucideIcons.plus, size: 22),
                        onPressed: () => _composerOptions(false),
                      ),
                      if (showTemplates)
                        TemplateMenuButton(
                          compact: hasModels,
                          onPressed: () {
                            if (!canAct()) return;
                            showPromptTemplateSheet(
                              context,
                              onInsert: (text) {
                                if (canAct()) _insertTemplateText(text);
                              },
                              onSend: (text) {
                                if (canAct()) _send(text);
                              },
                            );
                          },
                        ),
                      if (hasModels)
                        Expanded(
                          child: TextButton(
                            onPressed: _currentModels.isEmpty ? null : () => _composerOptions(true),
                            key: const ValueKey('composer-model'),
                            style: TextButton.styleFrom(
                              alignment: Alignment.centerLeft,
                              padding: const EdgeInsets.symmetric(horizontal: 3),
                              minimumSize: const Size(0, 48),
                              foregroundColor: p.textSecondary,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Flexible(
                                  child: Tooltip(
                                    message: '${_displayModelName()}$effort',
                                    child: Text(
                                      '${_displayModelName()}$effort',
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontSize: 13, height: 1.25),
                                    ),
                                  ),
                                ),
                                const Icon(Icons.expand_more, size: 16),
                              ],
                            ),
                          ),
                        )
                      else if (!showTemplates)
                        const Spacer(),
                      if (_voiceInputMode)
                        ListenableBuilder(
                          listenable: voice,
                          builder: (_, _) => IconButton(
                            tooltip: voice.loopEnabled
                                ? S.t('连说已开', 'Loop on')
                                : S.t('连说模式', 'Voice loop'),
                            icon: Icon(
                              LucideIcons.repeat,
                              size: 20,
                              color: voice.loopEnabled ? p.brandStart : p.textSecondary,
                            ),
                            onPressed: () {
                              if (!voice.loopEnabled && (!voice.autoSend || !voice.ttsEnabled)) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      S.t(
                                        '请先开启松手自动发送和回复播报',
                                        'Enable auto-send and spoken replies first',
                                      ),
                                    ),
                                  ),
                                );
                                return;
                              }
                              voice.saveConfig(continuousLoop: !voice.loopEnabled);
                            },
                          ),
                        ),
                      IconButton(
                        tooltip: _voiceInputMode
                            ? S.t('切换键盘输入', 'Switch to keyboard')
                            : S.t('切换语音输入', 'Switch to voice'),
                        icon: Icon(
                          _voiceInputMode ? LucideIcons.keyboard : LucideIcons.mic,
                          size: 21,
                        ),
                        onPressed: () async {
                          if (!_voiceInputMode) {
                            final target = _voiceTarget;
                            final ok = await prepareVoice(context);
                            if (!ok ||
                                !context.mounted ||
                                _voiceTarget != target ||
                                VoiceService.instance.target != target) {
                              return;
                            }
                          }
                          if (!mounted || !canAct()) return;
                          if (!_voiceInputMode) {
                            FocusScope.of(context).unfocus();
                          }
                          setState(() => _voiceInputMode = !_voiceInputMode);
                        },
                      ),
                      ValueListenableBuilder<TextEditingValue>(
                        valueListenable: _inputCtrl,
                        builder: (_, val, _) {
                          final ready = !_sendPaused &&
                              (_inputCtrl.draftText.trim().isNotEmpty || _pendingImage != null);
                          final revision = _displayRevision;
                          final image = _pendingImage;
                          final label = _sendPaused
                              ? S.t('等待连接恢复', 'Waiting for connection')
                              : streaming
                              ? S.t('加入发送队列', 'Add to queue')
                              : S.t('发送', 'Send');
                          return IconButton.filled(
                            key: const Key('chat-send'),
                            tooltip: label,
                            style: IconButton.styleFrom(
                              backgroundColor: p.solid,
                              foregroundColor: Colors.white,
                              disabledBackgroundColor: p.lavender,
                              disabledForegroundColor: p.brandStart,
                              minimumSize: const Size.square(48),
                            ),
                            icon: Icon(
                              streaming ? Icons.schedule_send_rounded : Icons.arrow_upward_rounded,
                              size: 22,
                            ),
                            onPressed: ready
                                ? () {
                                    if (canAct() &&
                                        revision == _displayRevision &&
                                        image == _pendingImage) {
                                      _send();
                                    }
                                  }
                                : null,
                          );
                        },
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _onVoiceTranscribed(String text, {bool forceEdit = false}) {
    final clean = text.trim();
    if (clean.isEmpty) return;
    final voice = VoiceService.instance;
    if (!_writable ||
        !_voiceForeground ||
        voice.target != _voiceTarget ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    // An existing draft or attachment was not part of this utterance.
    if (voice.shouldSend(
      edit: forceEdit || _sendPaused,
      hasDraft: _inputCtrl.draftText.isNotEmpty,
      hasAttachment: _pendingImage != null,
    )) {
      if (!_st.streaming && !_remoteRunning) voice.armLoop(_voiceTarget);
      unawaited(_send(clean));
      return;
    }
    final existing = _inputCtrl.text;
    final combined = existing.isEmpty || existing.endsWith('\n')
        ? '$existing$clean'
        : '$existing $clean';
    _inputCtrl.text = combined;
    _inputCtrl.selection = TextSelection.collapsed(offset: combined.length);
    setState(() {
      _voiceInputMode = false;
      _voiceDraftReview = true;
    });
  }

  String _displayModelName() {
    if (_selectedModel.isEmpty) return S.t('默认模型', 'Default model');
    for (final m in _currentModels) {
      if (m.id == _selectedModel) return m.name;
    }
    return _selectedModel;
  }

  Future<void> _pickModel() async {
    final models = _currentModels;
    if (models.isEmpty) return;
    final view = _viewVersion;
    final picked = await showModelPickerSheet(
      context,
      providerId: _session.providerId,
      models: models,
      selectedModel: _selectedModel,
    );
    if (picked != null && _current(view) && _writable) {
      setState(() {
        _selectedModel = picked;
        _userPickedModel = true;
        final opt = _activeModelOption;
        final levels = opt?.reasoningLevels ?? const <String>[];
        if (levels.isEmpty) {
          _selectedEffort = '';
        } else if (!levels.contains(_selectedEffort)) {
          _selectedEffort = (opt?.defaultReasoning.isNotEmpty ?? false)
              ? opt!.defaultReasoning
              : levels.first;
        }
      });
    }
  }

  Future<void> _pickEffort() async {
    final levels = _activeModelOption?.reasoningLevels ?? const <String>[];
    if (levels.isEmpty) return;
    final view = _viewVersion;
    final picked = await showEffortPickerSheet(
      context,
      levels: levels,
      selectedEffort: _selectedEffort.isNotEmpty
          ? _selectedEffort
          : (_activeModelOption?.defaultReasoning ?? levels.first),
    );
    if (picked != null && _current(view) && _writable) {
      AppPreferences.instance.hapticSelection();
      setState(() {
        _selectedEffort = picked;
        _userPickedEffort = true;
      });
    }
  }

  Widget _buildArtifactList(AppPalette p, List<ArtifactItem> artifacts) {
    final view = _viewVersion;
    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: artifacts.length,
      itemBuilder: (_, i) {
        final item = artifacts[i];
        final icon = switch (item.kind) {
          'image' => Icons.image_outlined,
          'video' => Icons.play_circle_outline_rounded,
          _ => Icons.description_outlined,
        };
        return Container(
          margin: const EdgeInsets.only(bottom: 10),
          decoration: BoxDecoration(
            color: p.surface,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: p.border),
          ),
          child: ListTile(
            leading: Icon(icon, color: p.brandStart),
            title: Text(item.name, style: TextStyle(color: p.textPrimary, fontSize: 14)),
            subtitle: Text(
              '${item.path} · ${item.sizeLabel}',
              style: TextStyle(color: p.textSecondary, fontSize: 12),
            ),
            trailing: Icon(Icons.chevron_right_rounded, color: p.textSecondary),
            onTap: () => _openArtifact(view, item),
          ),
        );
      },
    );
  }
}
