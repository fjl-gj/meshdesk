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
import '../services/direct_bridge_client.dart';
import '../services/dock_alert_center.dart';
import '../services/local_preview_proxy.dart';
import '../services/native_bridge.dart';
import '../services/prompt_template_store.dart';
import '../services/session_snapshot_cache.dart';
import '../services/session_stream_manager.dart';
import '../services/session_watch_service.dart';
import '../services/voice_service.dart';
import '../services/workspace_prefs.dart';
import '../widgets/approval_banner.dart';
import '../widgets/chat_bubble.dart';
import '../widgets/chat_empty_starter.dart';
import '../widgets/chat_search_bar.dart';
import '../widgets/create_session_sheet.dart';
import '../widgets/model_effort_picker.dart';
import '../widgets/prompt_queue_banner.dart';
import '../widgets/prompt_template_sheet.dart';
import '../widgets/session_switcher_drawer.dart';
import '../widgets/tool_trace_card.dart';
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
  final _inputCtrl = TextEditingController();
  final _searchCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();
  bool _searching = false;
  List<int> _searchHits = const [];
  int _searchHitCursor = 0;

  late AgentSession _session = widget.session;
  late List<AgentSession> _allSessions = widget.allSessions.isEmpty
      ? [widget.session]
      : List<AgentSession>.from(widget.allSessions);
  late String _selectedModel = '';
  String _selectedEffort = '';
  bool _userPickedModel = false;
  bool _userPickedEffort = false;
  PickedImage? _pendingImage;
  bool _voiceInputMode = false;
  bool _voiceDraftReview = false;
  bool _showArtifacts = false;
  bool _loading = true;
  int _viewVersion = 0;
  int _historyVersion = 0;
  bool _accessPending = false;
  bool _accessDenied = false;
  bool _loadingOlder = false;
  bool _stickToBottom = true;
  bool _restoringDraft = false;
  int _lastMsgCount = 0;
  Listenable? _sessionListenable;
  Timer? _draftDebounce;
  Timer? _liveFollowTimer;
  StreamSubscription<BridgeHubEvent>? _hubSub;
  bool _liveFollowInFlight = false;
  late bool _remoteRunning = widget.session.running;

  late final _bus = BridgeEventBus.forDevice(widget.client.device.id);
  late final _mgr = SessionStreamManager.forDevice(widget.client.device.id);
  ActiveSessionState get _st => _mgr.stateOf(_session.id);
  String _storageId(String sessionId) =>
      SessionLink(sessionId, widget.client.device.id).encode();
  String get _draftKey => 'meshdesk_draft_${_storageId(_session.id)}';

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
    _accessPending = _session.projectAccess.isNotEmpty && !_accessDenied;
    _applyModelString(widget.session.model);
    if (widget.initialReasoningEffort.trim().isNotEmpty) {
      _selectedEffort = widget.initialReasoningEffort.trim();
      _userPickedEffort = true;
    }
    WidgetsBinding.instance.addObserver(this);
    _mgr.activeVisibleSessionId = _session.id;
    DockAlertCenter.instance.markSessionRead(_session.id, deviceId: widget.client.device.id);
    _bindSessionListener(_session.id);
    unawaited(PromptTemplateStore.instance.ensureLoaded());
    _bus.connect(widget.client.device);
    _bus.connectedNotifier.addListener(_syncLiveFollow);
    _hubSub = _bus.events.listen(_onHubEvent);
    _scrollCtrl.addListener(_onScroll);
    _inputCtrl.addListener(_scheduleSaveDraft);
    _restoreDraft();
    _loadHistory();
  }

  bool _voiceForeground = true;
  String get _voiceTarget => _storageId(_session.id);

  void _syncVoiceFocus() {
    final voice = VoiceService.instance;
    if (_voiceForeground && ModalRoute.of(context)?.isCurrent == true) {
      voice.focus(_voiceTarget);
    } else if (voice.target == _voiceTarget) {
      voice.focus(null);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncVoiceFocus();
  }

  void _recheckAccess() {
    _viewVersion++;
    _restoringDraft = false;
    setState(() => _accessPending = true);
    unawaited(_loadHistory());
    unawaited(ApprovalCenter.forDevice(widget.client.device.id).refresh());
  }

  void _onHubEvent(BridgeHubEvent evt) {
    if (!mounted) return;
    if (evt.type == 'project_access_changed') {
      _recheckAccess();
      return;
    }
    final rid = _session.projectAccess.isEmpty ? _session.remoteSessionId ?? '' : '';
    final match = evt.sessionId.isNotEmpty &&
        (evt.sessionId == _session.id || evt.sessionId == _session.canonicalSessionId ||
            (rid.isNotEmpty && evt.sessionId == rid));
    if (!match) return;
    if (evt.type == 'session_started') {
      if (!_remoteRunning) setState(() => _remoteRunning = true);
      if (!_st.streaming) unawaited(_pollLiveFollow());
    } else if (evt.type == 'session_finished') {
      if (_remoteRunning) setState(() => _remoteRunning = false);
      if (!_st.streaming) unawaited(_pollLiveFollow());
    } else if (evt.type == 'queue_changed') {
      unawaited(_pollLiveFollow(whileStreaming: true));
    }
  }

  void _bindSessionListener(String sessionId) {
    _sessionListenable?.removeListener(_onManagerUpdate);
    _sessionListenable = _mgr.notifierFor(sessionId);
    _sessionListenable?.addListener(_onManagerUpdate);
  }

  void _syncLiveFollow() {
    _liveFollowTimer?.cancel();
    _liveFollowTimer = null;
    if (!_st.streaming && !_mgr.appInBackground) {
      final interval = _bus.connected
          ? const Duration(seconds: 30)
          : (_remoteRunning
              ? const Duration(seconds: 3)
              : const Duration(seconds: 6));
      _liveFollowTimer = Timer.periodic(interval, (_) {
        unawaited(_pollLiveFollow());
      });
    }
  }

  Future<void> _pollLiveFollow({bool whileStreaming = false}) async {
    if (!mounted || _liveFollowInFlight || (_st.streaming && !whileStreaming)) return;
    _liveFollowInFlight = true;
    final view = _viewVersion;
    final targetId = _session.id;
    try {
      final full = await widget.client.getSession(
        targetId,
        limit: AppPreferences.instance.initialMessageLimit,
      );
      if (!mounted || view != _viewVersion || _session.id != targetId) return;
      if (full.projectAccess != _session.projectAccess || full.id != targetId ||
          full.providerId != _session.providerId || full.workdir != _session.workdir ||
          _accessPending || _accessDenied) {
        _recheckAccess();
        return;
      }
      _mgr.mergeTailHistory(
        targetId,
        full.messages,
        full.artifacts,
        totalMessages: full.totalMessages,
      );
      _session = full;
      _mgr.syncDetails(full);
      if (_remoteRunning != full.running) {
        setState(() => _remoteRunning = full.running);
        _syncLiveFollow();
      }
      if (full.running && !_st.streaming) {
        _mgr.attachLiveStream(
          client: widget.client,
          session: _session,
          onSettled: () {
            if (mounted) unawaited(_pollLiveFollow());
          },
        );
      }
    } on SessionAccessDenied {
      if (mounted && view == _viewVersion && !_accessDenied) _recheckAccess();
    } catch (_) {
    } finally {
      _liveFollowInFlight = false;
    }
  }

  @override
  void dispose() {
    if (VoiceService.instance.target == _voiceTarget) VoiceService.instance.focus(null);
    _draftDebounce?.cancel();
    _liveFollowTimer?.cancel();
    _hubSub?.cancel();
    _bus.connectedNotifier.removeListener(_syncLiveFollow);
    _flushDraftNow(_draftKey, _inputCtrl.text);
    WidgetsBinding.instance.removeObserver(this);
    if (_mgr.activeVisibleSessionId == _session.id) {
      _mgr.activeVisibleSessionId = null;
    }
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
    if (_mgr.appInBackground) _flushDraftNow(_draftKey, _inputCtrl.text);
    if (_mgr.appInBackground && _st.messages.isNotEmpty) {
      unawaited(SessionSnapshotCache.instance.save(
        _storageId(_session.id),
        _st.messages,
        startIndex: _st.startIndex,
        totalMessages: _st.totalMessages,
        hasMore: _st.hasMore,
      ));
    } else if (!_mgr.appInBackground) {
      _bus.connect(widget.client.device);
      unawaited(ApprovalCenter.forDevice(widget.client.device.id).refresh());
      if (!_st.streaming) {
        unawaited(_pollLiveFollow());
      }
    }
  }
  void _onManagerUpdate() {
    if (!mounted) return;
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
    if (_loadingOlder || !_st.hasMore) return;
    final targetId = _session.id;
    final beforeIdx = _st.startIndex;
    if (beforeIdx <= 0) return;
    setState(() => _loadingOlder = true);
    final prevExtent = _scrollCtrl.hasClients ? _scrollCtrl.position.maxScrollExtent : 0.0;
    final prevPixels = _scrollCtrl.hasClients ? _scrollCtrl.position.pixels : 0.0;
    try {
      final page = await widget.client.getSession(
        targetId,
        limit: 15,
        before: beforeIdx,
      );
      if (!mounted || _session.id != targetId) return;
      _mgr.prependOlderHistory(
        targetId,
        page.messages,
        startIndex: page.startIndex,
        totalMessages: page.totalMessages,
        hasMore: page.hasMore,
      );
      _lastMsgCount = _st.messages.length;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scrollCtrl.hasClients) return;
        final delta = _scrollCtrl.position.maxScrollExtent - prevExtent;
        if (delta > 0) {
          _scrollCtrl.jumpTo((prevPixels + delta).clamp(
            0.0,
            _scrollCtrl.position.maxScrollExtent,
          ));
        }
      });
    } catch (_) {
    } finally {
      if (mounted && _session.id == targetId) {
        setState(() => _loadingOlder = false);
      }
    }
  }

  Future<void> _switchSession(AgentSession next) async {
    if (next.id == _session.id) return;
    final version = ++_viewVersion;
    _historyVersion++;
    _draftDebounce?.cancel();
    _liveFollowTimer?.cancel();
    _liveFollowTimer = null;
    _flushDraftNow(_draftKey, _inputCtrl.text);
    AppPreferences.instance.hapticSelection();
    DockAlertCenter.instance.markSessionRead(next.id, deviceId: widget.client.device.id);
    _bindSessionListener(next.id);
    _restoringDraft = true;
    _inputCtrl.clear();
    _restoringDraft = false;
    setState(() {
      _session = next;
      _accessDenied = !next.canView;
      _accessPending = next.projectAccess.isNotEmpty && !_accessDenied;
      _voiceDraftReview = false;
      _voiceInputMode = false;
      _userPickedModel = false;
      _userPickedEffort = false;
      _applyModelString(next.model);
      _remoteRunning = next.running;
      _pendingImage = null;
      _showArtifacts = false;
      _loadingOlder = false;
      _stickToBottom = true;
      _loading = !_mgr.stateOf(next.id).loadedOnce;
      _lastMsgCount = _mgr.stateOf(next.id).messages.length;
    });
    _syncVoiceFocus();
    _mgr.activeVisibleSessionId = next.id;
    await _restoreDraft();
    if (!mounted || version != _viewVersion) return;
    await _loadHistory();
    if (!mounted || version != _viewVersion) return;
    _scrollToBottom(force: true);
  }

  Future<void> _createInCurrentProject() async {
    if (widget.providers.isEmpty || !_session.canCreateHere || _accessPending || _accessDenied) return;
    final view = _viewVersion;
    final input = await showModalBottomSheet<CreateSessionInput>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => CreateSessionSheet(
        providers: widget.providers,
        defaultWorkdir: _session.workdir,
        lockedProjectName: _session.projectName,
        initialProviderId: _session.providerId,
      ),
    );
    if (input == null || !mounted || view != _viewVersion) return;
    try {
      final created = await widget.client.createSession(
        providerId: input.providerId,
        title: input.title,
        workdir: input.workdir,
        model: input.model,
      );
      if (!mounted || view != _viewVersion) return;
      _allSessions = [created, ..._allSessions];
      widget.onSessionCreated?.call(created);
      await _switchSession(created);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  Future<void> _restoreDraft() async {
    _restoringDraft = true;
    final key = _draftKey;
    final version = _viewVersion;
    final before = _inputCtrl.text;
    final legacy = 'meshdesk_draft_${_session.id}';
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!prefs.containsKey(key) && prefs.containsKey(legacy) &&
          SessionWatchService.instance.singleHost == widget.client.device.id) {
        final text = prefs.getString(legacy);
        if (text != null && await prefs.setString(key, text)) await prefs.remove(legacy);
      }
      final d = prefs.getString(key) ?? '';
      if (mounted && version == _viewVersion && key == _draftKey && _inputCtrl.text == before) {
        _inputCtrl.text = d;
        _inputCtrl.selection = TextSelection.collapsed(offset: d.length);
      }
    } finally {
      if (version == _viewVersion) _restoringDraft = false;
    }
  }

  void _scheduleSaveDraft() {
    if (_restoringDraft) return;
    final key = _draftKey;
    final text = _inputCtrl.text;
    _draftDebounce?.cancel();
    _draftDebounce = Timer(const Duration(milliseconds: 400), () {
      _flushDraftNow(key, text);
    });
  }

  Future<void> _flushDraftNow(String key, String text) async {
    final prefs = await SharedPreferences.getInstance();
    if (text.isEmpty) {
      await prefs.remove(key);
    } else {
      await prefs.setString(key, text);
    }
  }

  Future<void> _pickImage() async {
    try {
      final view = _viewVersion;
      final img = await NativeBridge.pickImage();
      if (img != null && mounted && view == _viewVersion) {
        AppPreferences.instance.hapticSelection();
        setState(() => _pendingImage = img);
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
      );
    }
  }

  Future<void> _stopStreaming() async {
    if (_st.cancelling || !_st.canCancel || !_session.canSend) return;
    AppPreferences.instance.hapticSelection();
    final id = _session.id;
    final ok = await _mgr.stop(id, client: widget.client);
    if (!ok && mounted && _session.id == id) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(S.t('停止结果未确认，请核对任务状态', 'Stop unconfirmed. Check the task status.')),
      ));
      unawaited(_pollLiveFollow(whileStreaming: true));
    }
  }

  String _tailSig(List<ChatMessage> msgs) {
    if (msgs.isEmpty) return '0';
    final last = msgs.last;
    return '${msgs.length}:${last.id}:${last.content.length}:${last.thought.length}';
  }

  Future<void> _loadHistory() async {
    final version = ++_historyVersion;
    final targetId = _session.id;
    var snapSig = '';
    if (!_st.loadedOnce && _session.projectAccess.isEmpty && !_accessPending && !_accessDenied) {
      final snap = await SessionSnapshotCache.instance.load(_storageId(targetId));
      if (snap != null && mounted && version == _historyVersion && _session.id == targetId && !_st.loadedOnce) {
        snapSig = _tailSig(snap.messages);
        _mgr.seedHistory(
          targetId,
          snap.messages,
          const [],
          startIndex: snap.startIndex,
          totalMessages: snap.totalMessages,
          hasMore: snap.hasMore,
        );
        setState(() {
          _loading = false;
          _lastMsgCount = _st.messages.length;
        });
        _scrollToBottom(force: true, jump: true);
      }
    }
    try {
      final full = await widget.client.getSession(
        targetId,
        limit: AppPreferences.instance.initialMessageLimit,
      );
      if (!mounted || version != _historyVersion || _session.id != targetId) return;
      if (!full.canView || full.id != targetId || full.providerId != _session.providerId ||
          (_session.workdir.isNotEmpty && full.workdir != _session.workdir)) {
        throw SessionAccessDenied();
      }
      if (!full.canSend && _session.canSend) {
        _mgr.revokeSession(targetId);
        _pendingImage = null;
      }
      _session = full;
      _accessPending = false;
      _accessDenied = false;
      final nextSig = _tailSig(full.messages);
      final sameMessages = snapSig.isNotEmpty && snapSig == nextSig;
      _mgr.seedHistory(
        targetId,
        full.messages,
        full.artifacts,
        startIndex: full.startIndex,
        totalMessages: full.totalMessages,
        hasMore: full.hasMore,
      );
      _mgr.syncDetails(full);
      unawaited(SessionSnapshotCache.instance.save(
        _storageId(targetId),
        full.messages,
        startIndex: full.startIndex,
        totalMessages: full.totalMessages,
        hasMore: full.hasMore,
      ));
      if (!mounted || _session.id != targetId) return;
      setState(() {
        if ((_selectedModel.isEmpty || _selectedModel.startsWith('MODEL_')) &&
            full.model.isNotEmpty) {
          _applyModelString(full.model);
        }
        _remoteRunning = full.running;
        _loading = false;
        _lastMsgCount = _st.messages.length;
      });
      _syncLiveFollow();
      if (full.running && !_st.streaming) {
        _mgr.attachLiveStream(
          client: widget.client,
          session: _session,
          onSettled: () {
            if (mounted) unawaited(_pollLiveFollow());
          },
        );
      }
      if (!sameMessages) {
        _scrollToBottom(force: true, jump: true);
      }
    } catch (e) {
      if (!mounted || version != _historyVersion || _session.id != targetId) return;
      if (e is SessionAccessDenied) {
        _accessDenied = true;
        _accessPending = false;
        _mgr.revokeSession(targetId);
        _pendingImage = null;
        if (VoiceService.instance.target == _voiceTarget) VoiceService.instance.interrupt();
      }
      setState(() => _loading = false);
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
    if (_accessPending || _accessDenied || !_session.canSend) return;
    final version = _viewVersion;
    final rawText = (overrideText ?? _inputCtrl.text).trim();
    final img = _pendingImage;
    if (rawText.isEmpty && img == null) return;
    if (overrideText == null) _inputCtrl.clear();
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
        title: nextTitle,
        workdir: _session.workdir,
        model: _selectedModel.isNotEmpty ? _selectedModel : _session.model,
        running: true,
        updatedAt: DateTime.now(),
        source: _session.source,
        artifactCount: _session.artifactCount,
        remoteSessionId: _session.remoteSessionId,
      );
      _session = updated;
      _allSessions = _allSessions
          .map((s) => s.id == updated.id ? updated : s)
          .toList();
      widget.onSessionUpdated?.call(updated);
    }

    setState(() {
      _pendingImage = null;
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
        image: img,
        model: sendModel,
        reasoningEffort: sendEffort,
      );
      if (queued) AppPreferences.instance.hapticLight();
    } catch (e) {
      if (!mounted || _session.id != id || version != _viewVersion) return;
      if (VoiceService.instance.target == _voiceTarget) VoiceService.instance.interrupt();
      if (_inputCtrl.text.isEmpty && _pendingImage == null) {
        _inputCtrl.text = rawText;
        setState(() => _pendingImage = img);
      }
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(e.toString().replaceFirst('Exception: ', '')),
      ));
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
      _searchHitCursor =
          (_searchHitCursor + delta + _searchHits.length) % _searchHits.length;
    });
    _jumpToMessageIndex(_searchHits[_searchHitCursor]);
  }

  void _jumpToMessageIndex(int msgIndex) {
    if (!_scrollCtrl.hasClients || _st.messages.length <= 1) return;
    final ratio = (msgIndex / (_st.messages.length - 1)).clamp(0.0, 1.0);
    final target = (_scrollCtrl.position.maxScrollExtent * ratio)
        .clamp(0.0, _scrollCtrl.position.maxScrollExtent);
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

  Future<void> _openGitDiff() async {
    AppPreferences.instance.hapticLight();
    final prompt = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) => GitDiffScreen(
          client: widget.client,
          session: _session,
        ),
      ),
    );
    if (!mounted || prompt == null || prompt.trim().isEmpty) return;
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
  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    if (_accessPending || _accessDenied) {
      return Scaffold(
        appBar: AppBar(title: Text(S.t('会话权限', 'Session access'))),
        body: Center(child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(_accessDenied ? Icons.lock_outline : Icons.sync, size: 30),
            const SizedBox(height: 12),
            Text(_accessDenied ? AgentSession.accessHint : S.t('正在核对项目权限，请确认电脑在线。', 'Checking access. Make sure Studio is online.')),
            TextButton(onPressed: _loadHistory, child: Text(S.t('重新检查', 'Check again'))),
          ]),
        )),
      );
    }
    final messages = _st.messages;
    final artifacts = _st.artifacts;
    final streaming = _st.streaming;
    final statusHint = _st.statusHint ??
        (_remoteRunning && !streaming
            ? S.t('电脑端运行中 · 正在实时同步输出', 'Running on desktop · syncing live')
            : null);
    final otherRunning = _mgr.streamingSessionIds.where((id) => id != _session.id).length;

    return Scaffold(
      key: _scaffoldKey,
      drawer: SessionSwitcherDrawer(
        deviceId: widget.client.device.id,
        currentSession: _session,
        allSessions: _allSessions,
        onSelect: _switchSession,
        onCreateInProject: widget.providers.isEmpty || !_session.canCreateHere || _accessPending || _accessDenied
            ? null : _createInCurrentProject,
      ),
      appBar: AppBar(
        leading: IconButton(
          tooltip: S.t('返回', 'Back'),
          icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 19),
          onPressed: () => Navigator.of(context).pop(),
        ),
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
                        _session.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600),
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
                              decoration: BoxDecoration(color: p.brandStart, shape: BoxShape.circle),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
                Text(
                  [
                    _session.displayProjectName,
                    if (_session.displayOriginLabel.isNotEmpty) _session.displayOriginLabel,
                    if (_selectedModel.isNotEmpty) _selectedModel,
                  ].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: p.textSecondary, fontSize: 11),
                ),
              ],
            ),
          ),
        ),
        actions: [
          if (artifacts.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(right: 2),
              child: InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: () => setState(() => _showArtifacts = !_showArtifacts),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
                  decoration: BoxDecoration(
                    color: _showArtifacts
                        ? p.brandStart.withValues(alpha: 0.14)
                        : p.surfaceElevated,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: _showArtifacts
                          ? p.brandStart.withValues(alpha: 0.4)
                          : p.border,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        _showArtifacts
                            ? Icons.chat_bubble_outline_rounded
                            : Icons.folder_open_rounded,
                        size: 14,
                        color: p.brandStart,
                      ),
                      const SizedBox(width: 3),
                      Text(
                        '${artifacts.length}',
                        style: TextStyle(
                          color: p.brandStart,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          if (_session.canControl) IconButton(
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
            padding: EdgeInsets.zero,
            tooltip: S.t('代码变更', 'Git Diff'),
            onPressed: _openGitDiff,
            icon: Icon(LucideIcons.gitBranch, size: 18, color: p.textPrimary),
          ),
          if (_session.canControl) IconButton(
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
            padding: EdgeInsets.zero,
            tooltip: S.t('项目终端', 'Project Terminal'),
            onPressed: () {
              AppPreferences.instance.hapticLight();
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => TerminalSessionScreen.bridge(
                    client: widget.client,
                    title: '${_session.displayProjectName} · Shell',
                    initialCwd: _session.workdir,
                  ),
                ),
              );
            },
            icon: Icon(LucideIcons.terminal, size: 18, color: p.textPrimary),
          ),
          PopupMenuButton<String>(
            padding: EdgeInsets.zero,
            tooltip: S.t('更多操作', 'More'),
            icon: Icon(LucideIcons.ellipsisVertical, size: 18, color: p.textPrimary),
            onSelected: (action) async {
              if (action == 'watch') {
                await WorkspacePrefs.instance.forDevice(widget.client.device.id).toggleWatchSession(_session.id);
                unawaited(widget.client.putWorkspaceSync({
                  'watchedSessions': WorkspacePrefs.instance.forDevice(widget.client.device.id).watchedSessions.toList(),
                }));
                AppPreferences.instance.hapticLight();
                if (!context.mounted) return;
                final nowOn = WorkspacePrefs.instance.forDevice(widget.client.device.id).isSessionWatched(_session.id);
                ScaffoldMessenger.of(context)
                  ..hideCurrentSnackBar()
                  ..showSnackBar(
                    SnackBar(
                      duration: const Duration(seconds: 2),
                      content: Text(
                        nowOn
                            ? S.t('已设为重要会话：结束后将弹窗强提醒', 'Marked important: high-priority alert when done')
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
              final watched = WorkspacePrefs.instance.forDevice(widget.client.device.id).isSessionWatched(_session.id);
              return [
                PopupMenuItem(
                  value: 'watch',
                  child: Row(
                    children: [
                      Icon(
                        watched ? LucideIcons.bellRing : LucideIcons.bell,
                        size: 16,
                        color: watched ? const Color(0xFFF59E0B) : null,
                      ),
                      const SizedBox(width: 10),
                      Text(
                        watched
                            ? S.t('关闭结束强提醒', 'Disable finish alert')
                            : S.t('开启结束强提醒', 'Alert when finished'),
                      ),
                    ],
                  ),
                ),
                PopupMenuItem(
                  value: 'switch',
                  child: Row(
                    children: [
                      const Icon(Icons.forum_outlined, size: 16),
                      const SizedBox(width: 10),
                      Text(S.t('切换会话', 'Switch Session')),
                    ],
                  ),
                ),
                PopupMenuItem(
                  value: 'search',
                  child: Row(
                    children: [
                      const Icon(LucideIcons.search, size: 16),
                      const SizedBox(width: 10),
                      Text(S.t('搜索消息', 'Search Messages')),
                    ],
                  ),
                ),
                PopupMenuItem(
                  value: 'export',
                  child: Row(
                    children: [
                      const Icon(LucideIcons.fileText, size: 16),
                      const SizedBox(width: 10),
                      Text(S.t('复制对话 Markdown', 'Copy Transcript (MD)')),
                    ],
                  ),
                ),
              ];
            },
          ),
        ],
      ),
      body: _showArtifacts
          ? _buildArtifactList(p, artifacts)
          : Column(
              children: [
                if (_searching)
                  ChatSearchBar(
                    controller: _searchCtrl,
                    matchCount: _searchHits.length,
                    activeMatchPos: _searchHitCursor,
                    onChanged: _updateSearch,
                    onPrev: () => _stepSearch(-1),
                    onNext: () => _stepSearch(1),
                    onClose: () => setState(() {
                      _searching = false;
                      _searchCtrl.clear();
                      _searchHits = const [];
                      _searchHitCursor = 0;
                    }),
                  ),
                if (_session.canControl) ApprovalBanner(
                  deviceId: widget.client.device.id,
                  sessionId: _session.id,
                  remoteSessionId: _session.projectAccess.isEmpty ? _session.remoteSessionId : null,
                ),
                ValueListenableBuilder<bool>(
                  valueListenable: _bus.disconnectedBannerNotifier,
                  builder: (_, showDisconnected, _) {
                    if (!showDisconnected || _loading) return const SizedBox.shrink();
                    return Material(
                      color: const Color(0xFFF59E0B).withValues(alpha: 0.14),
                      child: InkWell(
                        onTap: () {
                          AppPreferences.instance.hapticLight();
                          _bus.reconnectNow();
                          unawaited(_pollLiveFollow());
                          _mgr.attachLiveStream(client: widget.client, session: _session);
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                          child: Row(
                            children: [
                              const Icon(LucideIcons.wifiOff, size: 14, color: Color(0xFFD97706)),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  S.t('实时通道已断开，点击立即重连同步', 'Live channel disconnected — tap to reconnect'),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Color(0xFFD97706),
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              const Icon(LucideIcons.refreshCw, size: 13.5, color: Color(0xFFD97706)),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
                ListenableBuilder(
                  listenable: VoiceService.instance,
                  builder: (_, _) {
                    if (VoiceService.instance.speakingMessageId == null) {
                      return const SizedBox.shrink();
                    }
                    return Material(
                      color: p.brandStart.withValues(alpha: 0.12),
                      child: InkWell(
                        onTap: () {
                          AppPreferences.instance.hapticLight();
                          unawaited(VoiceService.instance.stopSpeaking());
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                          child: Row(
                            children: [
                              Icon(LucideIcons.volume2, size: 14, color: p.brandStart),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  S.t('正在语音播报回复摘要 · 点击停止', 'Speaking reply summary — tap to stop'),
                                  style: TextStyle(
                                    color: p.brandStart,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              Icon(LucideIcons.square, size: 13, color: p.brandStart),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
                AnimatedSize(
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOutCubic,
                  alignment: Alignment.topCenter,
                  child: statusHint == null
                      ? const SizedBox.shrink()
                      : Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
                          color: p.brandStart.withValues(alpha: 0.12),
                          child: AnimatedSwitcher(
                            duration: const Duration(milliseconds: 160),
                            transitionBuilder: (child, anim) => FadeTransition(
                              opacity: anim,
                              child: SlideTransition(
                                position: Tween<Offset>(
                                  begin: const Offset(0, 0.25),
                                  end: Offset.zero,
                                ).animate(CurvedAnimation(
                                  parent: anim,
                                  curve: Curves.easeOutCubic,
                                )),
                                child: child,
                              ),
                            ),
                            child: Align(
                              key: ValueKey(statusHint),
                              alignment: Alignment.centerLeft,
                              child: Text(
                                statusHint,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: p.brandStart,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ),
                        ),
                ),
                Expanded(
                  child: _loading && messages.isEmpty
                      ? const Center(child: CircularProgressIndicator())
                      : messages.isEmpty
                          ? ChatEmptyStarter(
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
                                                      S.t('加载更早消息...', 'Loading earlier messages...'),
                                                      style: TextStyle(color: p.textSecondary, fontSize: 12),
                                                    ),
                                                  ],
                                                )
                                              : InkWell(
                                                  borderRadius: BorderRadius.circular(12),
                                                  onTap: _loadOlderMessages,
                                                  child: Padding(
                                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                                    child: Text(
                                                      S.t(
                                                        '向上滑动或点击加载更早消息（还有 ${_st.startIndex} 条）',
                                                        'Scroll up or tap to load earlier (${_st.startIndex} more)',
                                                      ),
                                                      style: TextStyle(color: p.textSecondary, fontSize: 11.5),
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
                                    final liveThought = _st.thoughts[msg.id]?.toString().trim() ?? '';
                                    final thought = liveThought.isNotEmpty
                                        ? liveThought
                                        : msg.thought.trim();
                                    final isLastStreaming = streaming &&
                                        msg.role == 'assistant' &&
                                        i == messages.length - 1;
                                    final hideEmptyAssistantBubble =
                                        msg.role == 'assistant' &&
                                        msg.content.trim().isEmpty &&
                                        !isLastStreaming &&
                                        (traces.isNotEmpty || thought.isNotEmpty);
                                    final bubble = ChatBubble(
                                      message: msg,
                                      isStreaming: isLastStreaming,
                                      onOpenLocalPreview: (url) => unawaited(
                                        openRemoteLocalhostPreview(context, widget.client.device, url),
                                      ),
                                      onQuote: (q) {
                                        _inputCtrl.text = '$q${_inputCtrl.text}';
                                        _inputCtrl.selection = TextSelection.collapsed(
                                          offset: _inputCtrl.text.length,
                                        );
                                      },
                                      onRetry: msg.role == 'error'
                                          ? () {
                                              for (var k = i - 1; k >= 0; k--) {
                                                if (messages[k].role == 'user' &&
                                                    messages[k].content.trim().isNotEmpty) {
                                                  unawaited(_send(messages[k].content));
                                                  break;
                                                }
                                              }
                                            }
                                          : null,
                                    );
                                    final isSearchFocus = _searching &&
                                        _searchHits.isNotEmpty &&
                                        _searchHits[_searchHitCursor] == i;
                                    final contentCol = (traces.isEmpty && thought.isEmpty)
                                        ? bubble
                                        : Column(
                                            crossAxisAlignment: CrossAxisAlignment.stretch,
                                            children: [
                                              ToolTraceCard(
                                                steps: traces,
                                                thought: thought,
                                                running: isLastStreaming,
                                              ),
                                              if (!hideEmptyAssistantBubble) bubble,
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
                                          backgroundColor: streaming ? p.brandStart : p.surfaceElevated,
                                          foregroundColor: streaming ? Colors.white : p.textPrimary,
                                          onPressed: () {
                                            AppPreferences.instance.hapticLight();
                                            setState(() => _stickToBottom = true);
                                            _scrollToBottom(force: true);
                                          },
                                          child: Icon(
                                            streaming ? LucideIcons.chevronsDown : Icons.arrow_downward_rounded,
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
                if (_session.canSend)
                  _buildComposer(p, streaming)
                else
                  SafeArea(child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Text(S.t('此项目仅可查看历史和进度', 'View-only project · history and progress')),
                  )),
              ],
            ),
    );
  }
  Widget _buildComposer(AppPalette p, bool streaming) {
    final models = _currentModels;
    final activeOpt = _activeModelOption;
    final effortLevels = activeOpt?.reasoningLevels ?? const <String>[];
    final curEffort = _selectedEffort.isNotEmpty
        ? _selectedEffort
        : (activeOpt?.defaultReasoning ?? '');
    return SafeArea(
      top: false,
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
        decoration: BoxDecoration(
          color: p.surface,
          border: Border(top: BorderSide(color: p.border)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              height: 30,
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: [
                  if (_voiceInputMode) ...[
                    ListenableBuilder(
                      listenable: VoiceService.instance,
                      builder: (_, _) {
                        final on = VoiceService.instance.loopEnabled;
                        return _composerChip(
                          p,
                          icon: LucideIcons.repeat,
                          iconColor: on ? p.brandStart : p.textSecondary,
                          label: on
                              ? S.t('连说已开', 'Loop On')
                              : S.t('连说模式', 'Voice Loop'),
                          accent: on,
                          subtle: !on,
                          onTap: () {
                            AppPreferences.instance.hapticSelection();
                            final voice = VoiceService.instance;
                            if (!on && (!voice.autoSend || !voice.ttsEnabled)) {
                              ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(
                                S.t('请先开启松手自动发送和回复播报', 'Enable auto-send and spoken replies first'),
                              )));
                              return;
                            }
                            voice.saveConfig(continuousLoop: !on);
                          },
                        );
                      },
                    ),
                    const SizedBox(width: 6),
                  ],
                  if (models.isNotEmpty || _selectedModel.isNotEmpty) ...[
                    _composerChip(
                      p,
                      icon: LucideIcons.sparkles,
                      iconColor: p.brandStart,
                      label: _displayModelName(),
                      trailing: models.isNotEmpty ? Icons.keyboard_arrow_down_rounded : null,
                      onTap: models.isEmpty ? null : _pickModel,
                    ),
                    const SizedBox(width: 6),
                  ],
                  if (effortLevels.isNotEmpty) ...[
                    _composerChip(
                      p,
                      icon: LucideIcons.brain,
                      iconColor: p.textSecondary,
                      label: S.t('推理 ${effortShortLabel(curEffort)}', 'Effort ${curEffort.toUpperCase()}'),
                      trailing: Icons.keyboard_arrow_down_rounded,
                      onTap: _pickEffort,
                    ),
                    const SizedBox(width: 6),
                  ],
                  ListenableBuilder(
                    listenable: PromptTemplateStore.instance,
                    builder: (_, _) {
                      final templates = PromptTemplateStore.instance.templates;
                      return Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (final tpl in templates) ...[
                            _composerChip(
                              p,
                              label: tpl.title,
                              subtle: true,
                              onTap: () {
                                AppPreferences.instance.hapticLight();
                                if (tpl.autoSend) {
                                  _send(tpl.prompt);
                                } else {
                                  _insertTemplateText(tpl.prompt);
                                }
                              },
                            ),
                            const SizedBox(width: 6),
                          ],
                          _composerChip(
                            p,
                            icon: LucideIcons.sparkles,
                            iconColor: p.brandStart,
                            label: S.t('模板', 'Templates'),
                            accent: true,
                            onTap: () {
                              AppPreferences.instance.hapticLight();
                              showPromptTemplateSheet(
                                context,
                                onSend: _send,
                                onInsert: _insertTemplateText,
                              );
                            },
                          ),
                        ],
                      );
                    },
                  ),
                ],
              ),
            ),
            if (_session.canSend) PromptQueueBanner(
              queue: _st.combinedQueue,
              streaming: streaming,
              canControl: _session.canControl,
              onRemove: (qid) => _mgr.removeQueued(_session.id, qid, client: widget.client),
              onClear: () => _mgr.clearQueue(_session.id, client: widget.client),
              onResumeSend: () => _mgr.flushNextQueued(_session.id, client: widget.client),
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
            if (_pendingImage != null) ...[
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
                      child: Image.memory(_pendingImage!.bytes, width: 36, height: 36, fit: BoxFit.cover),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        _pendingImage!.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: p.textPrimary, fontSize: 12),
                      ),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      icon: Icon(Icons.close_rounded, size: 18, color: p.textSecondary),
                      onPressed: () => setState(() => _pendingImage = null),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 8),
            ValueListenableBuilder<TextEditingValue>(
              valueListenable: _inputCtrl,
              builder: (context, val, _) {
                final hasDraft = val.text.trim().isNotEmpty || _pendingImage != null;
                return Container(
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(
                    color: p.surfaceElevated,
                    borderRadius: BorderRadius.circular(28),
                    border: Border.all(color: p.border.withValues(alpha: 0.9)),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      _composerCircleBtn(
                        p,
                        tooltip: _voiceInputMode
                            ? S.t('切换键盘输入', 'Switch to keyboard')
                            : S.t('切换语音输入', 'Switch to voice'),
                        icon: _voiceInputMode ? LucideIcons.keyboard : LucideIcons.mic,
                        active: _voiceInputMode,
                        onTap: () async {
                          if (!_voiceInputMode) {
                            final target = _voiceTarget;
                            final ok = await prepareVoice(context);
                            if (!ok || !context.mounted || _voiceTarget != target ||
                                VoiceService.instance.target != target) {
                              return;
                            }
                          }
                          if (!_voiceInputMode) {
                            FocusScope.of(context).unfocus();
                          }
                          if (!mounted) return;
                          setState(() => _voiceInputMode = !_voiceInputMode);
                        },
                      ),
                      const SizedBox(width: 2),
                      _composerCircleBtn(
                        p,
                        tooltip: S.t('发送图片', 'Attach image'),
                        icon: LucideIcons.imagePlus,
                        onTap: _pickImage,
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: AnimatedSwitcher(
                          duration: const Duration(milliseconds: 160),
                          switchInCurve: Curves.easeOutCubic,
                          switchOutCurve: Curves.easeInCubic,
                          child: _voiceInputMode
                              ? KeyedSubtree(
                                  key: ValueKey(('voice_bar', _voiceTarget)),
                                  child: ListenableBuilder(
                                    listenable: VoiceService.instance,
                                    builder: (_, _) => VoiceHoldToTalkBar(
                                      height: 44,
                                      destination: _voiceTarget,
                                      autoListen: VoiceService.instance.loopEnabled,
                                      disabled: false,
                                      onTranscribed: _onVoiceTranscribed,
                                      onTranscribedForEdit: (text) => _onVoiceTranscribed(text, forceEdit: true),
                                      onError: (msg) {
                                        if (!mounted) return;
                                        ScaffoldMessenger.of(context).showSnackBar(
                                          SnackBar(content: Text(msg)),
                                        );
                                      },
                                    ),
                                  ),
                                )
                              : KeyedSubtree(
                                  key: const ValueKey('text_bar'),
                                  child: ConstrainedBox(
                                    constraints: const BoxConstraints(minHeight: 44),
                                    child: Align(
                                      alignment: Alignment.centerLeft,
                                      child: TextField(
                                        controller: _inputCtrl,
                                        minLines: 1,
                                        maxLines: 5,
                                        style: TextStyle(
                                          color: p.textPrimary,
                                          fontSize: 15.5,
                                          height: 1.4,
                                        ),
                                        textInputAction: TextInputAction.send,
                                        onSubmitted: (_) => _send(),
                                        decoration: InputDecoration(
                                          isDense: true,
                                          filled: false,
                                          border: InputBorder.none,
                                          enabledBorder: InputBorder.none,
                                          focusedBorder: InputBorder.none,
                                          contentPadding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                            vertical: 11,
                                          ),
                                          hintText: streaming
                                              ? S.t('输入下一条指令加入队列...', 'Queue next prompt...')
                                              : S.t('输入任务指令...', 'Enter prompt...'),
                                          hintStyle: TextStyle(
                                            color: p.textSecondary.withValues(alpha: 0.78),
                                            fontSize: 15,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      AnimatedSwitcher(
                        duration: const Duration(milliseconds: 180),
                        transitionBuilder: (child, anim) => ScaleTransition(
                          scale: Tween<double>(begin: 0.84, end: 1.0).animate(
                            CurvedAnimation(parent: anim, curve: Curves.easeOutCubic),
                          ),
                          child: FadeTransition(opacity: anim, child: child),
                        ),
                        child: streaming
                            ? Row(
                                key: ValueKey('stop_$hasDraft'),
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (_st.canCancel && _session.canSend) _composerActionBtn(
                                    tooltip: S.t('停止生成', 'Stop'),
                                    bg: p.danger,
                                    fg: Colors.white,
                                    icon: Icons.stop_rounded,
                                    onTap: _stopStreaming,
                                  ),
                                  if (hasDraft) ...[
                                    const SizedBox(width: 5),
                                    _composerActionBtn(
                                      tooltip: S.t('加入发送队列', 'Add to queue'),
                                      bg: p.brandStart,
                                      fg: Colors.white,
                                      icon: Icons.schedule_send_rounded,
                                      iconSize: 17,
                                      onTap: () => _send(),
                                    ),
                                  ],
                                ],
                              )
                            : KeyedSubtree(
                                key: ValueKey('send_$hasDraft'),
                                child: _composerActionBtn(
                                  tooltip: S.t('发送', 'Send'),
                                  bg: hasDraft ? p.brandStart : p.border.withValues(alpha: 0.8),
                                  fg: hasDraft ? Colors.white : p.textSecondary,
                                  icon: Icons.arrow_upward_rounded,
                                  onTap: hasDraft ? () => _send() : null,
                                ),
                              ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _composerChip(
    AppPalette p, {
    IconData? icon,
    Color? iconColor,
    required String label,
    IconData? trailing,
    bool subtle = false,
    bool accent = false,
    VoidCallback? onTap,
  }) {
    final bg = accent
        ? p.brandStart.withValues(alpha: 0.10)
        : (subtle ? p.bg : p.surfaceElevated);
    final border = accent ? p.brandStart.withValues(alpha: 0.30) : p.border;
    final fg = accent
        ? p.brandStart
        : (subtle ? p.textSecondary : p.textPrimary);
    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: Container(
          height: 30,
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: border),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              if (icon != null) ...[
                Icon(icon, size: 12.5, color: iconColor ?? fg),
                const SizedBox(width: 4.5),
              ],
              Text(
                label,
                style: TextStyle(
                  color: fg,
                  fontSize: 11.5,
                  height: 1.0,
                  fontWeight: subtle ? FontWeight.w500 : FontWeight.w600,
                ),
              ),
              if (trailing != null) ...[
                const SizedBox(width: 2),
                Icon(trailing, size: 14, color: p.textSecondary),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _composerCircleBtn(
    AppPalette p, {
    required String tooltip,
    required IconData icon,
    bool active = false,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: active ? p.brandStart.withValues(alpha: 0.14) : Colors.transparent,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: SizedBox(
            width: 44,
            height: 44,
            child: Icon(
              icon,
              size: 21.5,
              color: active ? p.brandStart : p.textSecondary,
            ),
          ),
        ),
      ),
    );
  }

  Widget _composerActionBtn({
    required String tooltip,
    required Color bg,
    required Color fg,
    required IconData icon,
    double iconSize = 21.5,
    VoidCallback? onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: bg,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: SizedBox(
            width: 44,
            height: 44,
            child: Icon(icon, size: iconSize, color: fg),
          ),
        ),
      ),
    );
  }
  void _onVoiceTranscribed(
    String text, {
    bool forceEdit = false,
  }) {
    final clean = text.trim();
    if (clean.isEmpty) return;
    final voice = VoiceService.instance;
    if (!_voiceForeground || voice.target != _voiceTarget || ModalRoute.of(context)?.isCurrent != true) return;
    // An existing draft or attachment was not part of this utterance.
    if (voice.shouldSend(
      edit: forceEdit,
      hasDraft: _inputCtrl.text.isNotEmpty,
      hasAttachment: _pendingImage != null,
    )) {
      if (!_st.streaming && !_remoteRunning) voice.armLoop(_voiceTarget);
      unawaited(_send(clean));
      return;
    }
    final existing = _inputCtrl.text;
    final combined = existing.isEmpty || existing.endsWith('\n') ? '$existing$clean' : '$existing $clean';
    _inputCtrl.text = combined;
    _inputCtrl.selection = TextSelection.collapsed(offset: combined.length);
    setState(() {
      _voiceInputMode = false;
      _voiceDraftReview = true;
    });
  }

  String _displayModelName() {
    if (_selectedModel.isEmpty) return '默认模型';
    for (final m in _currentModels) {
      if (m.id == _selectedModel) return m.name;
    }
    return _selectedModel;
  }

  Future<void> _pickModel() async {
    final models = _currentModels;
    if (models.isEmpty) return;
    final picked = await showModelPickerSheet(
      context,
      providerId: _session.providerId,
      models: models,
      selectedModel: _selectedModel,
    );
    if (picked != null && mounted) {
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
    final picked = await showEffortPickerSheet(
      context,
      levels: levels,
      selectedEffort: _selectedEffort.isNotEmpty
          ? _selectedEffort
          : (_activeModelOption?.defaultReasoning ?? levels.first),
    );
    if (picked != null && mounted) {
      AppPreferences.instance.hapticSelection();
      setState(() {
        _selectedEffort = picked;
        _userPickedEffort = true;
      });
    }
  }

  Widget _buildArtifactList(AppPalette p, List<ArtifactItem> artifacts) {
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
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => ArtifactViewerScreen(
                  client: widget.client,
                  sessionId: _session.id,
                  item: item,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
