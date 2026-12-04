import 'dart:async';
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
import '../services/native_bridge.dart';
import '../services/prompt_template_store.dart';
import '../services/session_stream_manager.dart';
import '../services/voice_service.dart';
import '../services/workspace_prefs.dart';
import '../widgets/approval_banner.dart';
import '../widgets/chat_bubble.dart';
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
    this.onSessionCreated,
    this.onSessionUpdated,
  });

  final DirectBridgeClient client;
  final AgentSession session;
  final List<ModelOption> availableModels;
  final List<AgentSession> allSessions;
  final List<AgentProviderInfo> providers;
  final String defaultWorkdir;
  final ValueChanged<AgentSession>? onSessionCreated;
  final ValueChanged<AgentSession>? onSessionUpdated;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> with WidgetsBindingObserver {
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  final _inputCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();

  late AgentSession _session = widget.session;
  late List<AgentSession> _allSessions = widget.allSessions.isEmpty
      ? [widget.session]
      : List<AgentSession>.from(widget.allSessions);
  late String _selectedModel = '';
  String _selectedEffort = '';
  PickedImage? _pendingImage;
  bool _voiceInputMode = false;
  bool _showArtifacts = false;
  bool _loading = true;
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

  SessionStreamManager get _mgr => SessionStreamManager.instance;
  ActiveSessionState get _st => _mgr.stateOf(_session.id);
  String get _draftKey => 'meshdesk_draft_${_session.id}';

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
    _applyModelString(widget.session.model);
    WidgetsBinding.instance.addObserver(this);
    _mgr.activeVisibleSessionId = _session.id;
    DockAlertCenter.instance.markSessionRead(_session.id);
    _bindSessionListener(_session.id);
    unawaited(PromptTemplateStore.instance.ensureLoaded());
    BridgeEventBus.instance.connect(widget.client.device);
    BridgeEventBus.instance.connectedNotifier.addListener(_syncLiveFollow);
    _hubSub = BridgeEventBus.instance.events.listen(_onHubEvent);
    _scrollCtrl.addListener(_onScroll);
    _inputCtrl.addListener(_scheduleSaveDraft);
    _restoreDraft();
    _loadHistory();
  }

  void _onHubEvent(BridgeHubEvent evt) {
    if (!mounted) return;
    final rid = _session.remoteSessionId ?? '';
    final match = evt.sessionId.isNotEmpty &&
        (evt.sessionId == _session.id || (rid.isNotEmpty && evt.sessionId == rid));
    if (!match) return;
    if (evt.type == 'session_started') {
      if (!_remoteRunning) setState(() => _remoteRunning = true);
      if (!_st.streaming) unawaited(_pollLiveFollow());
    } else if (evt.type == 'session_finished') {
      if (_remoteRunning) setState(() => _remoteRunning = false);
      if (!_st.streaming) unawaited(_pollLiveFollow());
    } else if (evt.type == 'queue_changed') {
      unawaited(_pollLiveFollow());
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
      final interval = BridgeEventBus.instance.connected
          ? const Duration(seconds: 30)
          : (_remoteRunning
              ? const Duration(seconds: 3)
              : const Duration(seconds: 6));
      _liveFollowTimer = Timer.periodic(interval, (_) {
        unawaited(_pollLiveFollow());
      });
    }
  }

  Future<void> _pollLiveFollow() async {
    if (!mounted || _liveFollowInFlight || _st.streaming) return;
    _liveFollowInFlight = true;
    final targetId = _session.id;
    try {
      final full = await widget.client.getSession(
        targetId,
        limit: AppPreferences.instance.initialMessageLimit,
      );
      if (!mounted || _session.id != targetId) return;
      _mgr.mergeTailHistory(
        targetId,
        full.messages,
        full.artifacts,
        totalMessages: full.totalMessages,
      );
      _mgr.syncServerQueue(targetId, full.serverQueue);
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
    } catch (_) {
    } finally {
      _liveFollowInFlight = false;
    }
  }

  @override
  void dispose() {
    unawaited(VoiceService.instance.stopSpeaking());
    _draftDebounce?.cancel();
    _liveFollowTimer?.cancel();
    _hubSub?.cancel();
    BridgeEventBus.instance.connectedNotifier.removeListener(_syncLiveFollow);
    _flushDraftNow(_draftKey, _inputCtrl.text);
    WidgetsBinding.instance.removeObserver(this);
    if (_mgr.activeVisibleSessionId == _session.id) {
      _mgr.activeVisibleSessionId = null;
    }
    _sessionListenable?.removeListener(_onManagerUpdate);
    _scrollCtrl.removeListener(_onScroll);
    _inputCtrl.removeListener(_scheduleSaveDraft);
    _inputCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _mgr.appInBackground = state != AppLifecycleState.resumed;
    _syncLiveFollow();
    if (!_mgr.appInBackground) {
      BridgeEventBus.instance.connect(widget.client.device);
      unawaited(ApprovalCenter.instance.refresh());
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
    _draftDebounce?.cancel();
    _liveFollowTimer?.cancel();
    _liveFollowTimer = null;
    _flushDraftNow(_draftKey, _inputCtrl.text);
    AppPreferences.instance.hapticSelection();
    DockAlertCenter.instance.markSessionRead(next.id);
    _bindSessionListener(next.id);
    setState(() {
      _session = next;
      _applyModelString(next.model);
      _remoteRunning = next.running;
      _pendingImage = null;
      _showArtifacts = false;
      _loadingOlder = false;
      _stickToBottom = true;
      _loading = !_mgr.stateOf(next.id).loadedOnce;
      _lastMsgCount = _mgr.stateOf(next.id).messages.length;
    });
    _mgr.activeVisibleSessionId = next.id;
    await _restoreDraft();
    await _loadHistory();
    _scrollToBottom(force: true);
  }

  Future<void> _createInCurrentProject() async {
    if (widget.providers.isEmpty) return;
    final input = await showModalBottomSheet<CreateSessionInput>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => CreateSessionSheet(
        providers: widget.providers,
        defaultWorkdir: _session.workdir.isNotEmpty ? _session.workdir : widget.defaultWorkdir,
        lockedProjectName: _session.projectName,
        initialProviderId: _session.providerId,
      ),
    );
    if (input == null || !mounted) return;
    try {
      final created = await widget.client.createSession(
        providerId: input.providerId,
        title: input.title,
        workdir: input.workdir,
        model: input.model,
      );
      if (!mounted) return;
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
    try {
      final prefs = await SharedPreferences.getInstance();
      final d = prefs.getString(_draftKey) ?? '';
      if (mounted) {
        _inputCtrl.text = d;
        _inputCtrl.selection = TextSelection.collapsed(offset: d.length);
      }
    } finally {
      _restoringDraft = false;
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
      final img = await NativeBridge.pickImage();
      if (img != null && mounted) {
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

  void _stopStreaming() {
    AppPreferences.instance.hapticSelection();
    _mgr.stop(_session.id, client: widget.client);
  }

  Future<void> _loadHistory() async {
    final targetId = _session.id;
    try {
      final full = await widget.client.getSession(
        targetId,
        limit: AppPreferences.instance.initialMessageLimit,
      );
      _mgr.seedHistory(
        targetId,
        full.messages,
        full.artifacts,
        startIndex: full.startIndex,
        totalMessages: full.totalMessages,
        hasMore: full.hasMore,
      );
      _mgr.syncServerQueue(targetId, full.serverQueue);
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
      _scrollToBottom(force: true);
    } catch (_) {
      if (mounted && _session.id == targetId) setState(() => _loading = false);
    }
  }

  bool _isPlaceholderTitle(String t) {
    final s = t.trim().toLowerCase();
    return s.isEmpty ||
        s == '未命名会话' ||
        s == '新会话' ||
        s == 'new session' ||
        s == _session.providerId.toLowerCase() ||
        s.startsWith('${_session.providerId.toLowerCase()} ');
  }

  Future<void> _send([String? overrideText]) async {
    final rawText = (overrideText ?? _inputCtrl.text).trim();
    final img = _pendingImage;
    if (rawText.isEmpty && img == null) return;
    if (overrideText == null) _inputCtrl.clear();

    if (rawText.isNotEmpty && _isPlaceholderTitle(_session.title)) {
      final firstLine = rawText.split('\n').first.trim();
      final nextTitle = firstLine.length > 26
          ? '${firstLine.substring(0, 26)}...'
          : firstLine;
      final updated = AgentSession(
        id: _session.id,
        providerId: _session.providerId,
        projectName: _session.projectName,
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
    final queued = await _mgr.enqueueOrSend(
      client: widget.client,
      session: _session,
      rawText: rawText,
      image: img,
      model: _selectedModel,
      reasoningEffort: _selectedEffort,
    );
    if (queued) {
      AppPreferences.instance.hapticLight();
    }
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

  void _scrollToBottom({bool force = false}) {
    if (!force && !_stickToBottom) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollCtrl.hasClients) {
        _scrollCtrl.animateTo(
          _scrollCtrl.position.maxScrollExtent,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
        );
      }
    });
  }
  @override
  Widget build(BuildContext context) {
    final p = context.palette;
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
        currentSession: _session,
        allSessions: _allSessions,
        onSelect: _switchSession,
        onCreateInProject: widget.providers.isEmpty ? null : _createInCurrentProject,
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
                    Icon(Icons.keyboard_arrow_down_rounded, size: 18, color: p.textSecondary),
                  ],
                ),
                Text(
                  '${_session.projectName}${_selectedModel.isNotEmpty ? ' · $_selectedModel' : ''}',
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
            TextButton.icon(
              onPressed: () => setState(() => _showArtifacts = !_showArtifacts),
              icon: Icon(
                _showArtifacts ? Icons.chat_bubble_outline_rounded : Icons.folder_open_rounded,
                size: 16,
              ),
              label: Text(_showArtifacts
                  ? S.t('对话', 'Chat')
                  : S.t('产物(${artifacts.length})', 'Files(${artifacts.length})')),
            ),
          ListenableBuilder(
            listenable: WorkspacePrefs.instance,
            builder: (context, _) {
              final watched = WorkspacePrefs.instance.isSessionWatched(_session.id);
              return IconButton(
                tooltip: watched
                    ? S.t('已开启重要结束提醒（点击关闭）', 'Important alert on (tap to disable)')
                    : S.t('设为重要会话（结束强提醒）', 'Alert me strongly when finished'),
                onPressed: () async {
                  await WorkspacePrefs.instance.toggleWatchSession(_session.id);
                  AppPreferences.instance.hapticLight();
                  if (!context.mounted) return;
                  final nowOn = WorkspacePrefs.instance.isSessionWatched(_session.id);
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
                },
                icon: Icon(
                  watched ? LucideIcons.bellRing : LucideIcons.bell,
                  size: 19,
                  color: watched ? const Color(0xFFF59E0B) : p.textPrimary,
                ),
              );
            },
          ),
          IconButton(
            tooltip: S.t('代码变更', 'Git Diff'),
            onPressed: _openGitDiff,
            icon: Icon(LucideIcons.gitBranch, size: 19, color: p.textPrimary),
          ),
          IconButton(
            tooltip: S.t('项目终端', 'Project Terminal'),
            onPressed: () {
              AppPreferences.instance.hapticLight();
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => TerminalSessionScreen.bridge(
                    client: widget.client,
                    title: '${_session.projectName} · Shell',
                    initialCwd: _session.workdir,
                  ),
                ),
              );
            },
            icon: Icon(LucideIcons.terminal, size: 19, color: p.textPrimary),
          ),
          IconButton(
            tooltip: S.t('切换会话', 'Switch Session'),
            onPressed: () => _scaffoldKey.currentState?.openDrawer(),
            icon: Stack(
              clipBehavior: Clip.none,
              children: [
                Icon(Icons.forum_outlined, size: 20, color: p.textPrimary),
                if (otherRunning > 0)
                  Positioned(
                    right: -3,
                    top: -3,
                    child: Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(color: p.brandStart, shape: BoxShape.circle),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
      body: _showArtifacts
          ? _buildArtifactList(p, artifacts)
          : Column(
              children: [
                ApprovalBanner(
                  sessionId: _session.id,
                  remoteSessionId: _session.remoteSessionId,
                ),
                ValueListenableBuilder<bool>(
                  valueListenable: BridgeEventBus.instance.connectedNotifier,
                  builder: (_, connected, _) {
                    if (connected || _loading) return const SizedBox.shrink();
                    return Material(
                      color: const Color(0xFFF59E0B).withValues(alpha: 0.14),
                      child: InkWell(
                        onTap: () {
                          AppPreferences.instance.hapticLight();
                          BridgeEventBus.instance.reconnectNow();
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
                if (statusHint != null)
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
                    color: p.brandStart.withValues(alpha: 0.12),
                    child: Text(
                      statusHint,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: p.brandStart, fontSize: 12, fontWeight: FontWeight.w500),
                    ),
                  ),
                Expanded(
                  child: _loading && messages.isEmpty
                      ? const Center(child: CircularProgressIndicator())
                      : messages.isEmpty
                          ? Center(
                              child: Text(
                                '在 ${_session.projectName} 开始对话',
                                style: TextStyle(color: p.textSecondary, fontSize: 13.5),
                              ),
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
                                    final traces = _st.toolTraces[msg.id];
                                    final isLastStreaming =
                                        streaming && i == messages.length - 1;
                                    final bubble = ChatBubble(
                                      message: msg,
                                      isStreaming: isLastStreaming,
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
                                    if (traces == null || traces.isEmpty) {
                                      return bubble;
                                    }
                                    return Column(
                                      crossAxisAlignment: CrossAxisAlignment.stretch,
                                      children: [
                                        ToolTraceCard(
                                          steps: traces,
                                          running: isLastStreaming,
                                        ),
                                        bubble,
                                      ],
                                    );
                                  },
                                ),
                                if (!_stickToBottom)
                                  Positioned(
                                    right: 16,
                                    bottom: 14,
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
                              ],
                            ),
                ),
                _buildComposer(p, streaming),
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
              height: 32,
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: [
                  if (models.isNotEmpty || _selectedModel.isNotEmpty) ...[
                    GestureDetector(
                      onTap: models.isEmpty ? null : _pickModel,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                        decoration: BoxDecoration(
                          color: p.surfaceElevated,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: p.border),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(LucideIcons.sparkles, size: 12.5, color: p.brandStart),
                            const SizedBox(width: 5),
                            Text(
                              _displayModelName(),
                              style: TextStyle(color: p.textPrimary, fontSize: 11.5, fontWeight: FontWeight.w600),
                            ),
                            if (models.isNotEmpty)
                              Icon(Icons.keyboard_arrow_down_rounded, size: 15, color: p.textSecondary),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                  if (effortLevels.isNotEmpty) ...[
                    GestureDetector(
                      onTap: _pickEffort,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                        decoration: BoxDecoration(
                          color: p.surfaceElevated,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: p.border),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(LucideIcons.brain, size: 12.5, color: p.textSecondary),
                            const SizedBox(width: 5),
                            Text(
                              S.t('推理 ${effortShortLabel(curEffort)}', 'Effort ${curEffort.toUpperCase()}'),
                              style: TextStyle(color: p.textPrimary, fontSize: 11.5, fontWeight: FontWeight.w600),
                            ),
                            Icon(Icons.keyboard_arrow_down_rounded, size: 15, color: p.textSecondary),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                  ],
                  ListenableBuilder(
                    listenable: PromptTemplateStore.instance,
                    builder: (_, _) {
                      final templates = PromptTemplateStore.instance.templates;
                      return Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (final tpl in templates) ...[
                            GestureDetector(
                              onTap: () {
                                AppPreferences.instance.hapticLight();
                                if (tpl.autoSend) {
                                  _send(tpl.prompt);
                                } else {
                                  _insertTemplateText(tpl.prompt);
                                }
                              },
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                decoration: BoxDecoration(
                                  color: p.bg,
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(color: p.border),
                                ),
                                child: Text(tpl.title,
                                    style: TextStyle(color: p.textSecondary, fontSize: 11.5)),
                              ),
                            ),
                            const SizedBox(width: 6),
                          ],
                          GestureDetector(
                            onTap: () {
                              AppPreferences.instance.hapticLight();
                              showPromptTemplateSheet(
                                context,
                                onSend: _send,
                                onInsert: _insertTemplateText,
                              );
                            },
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                              decoration: BoxDecoration(
                                color: p.brandStart.withValues(alpha: 0.10),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: p.brandStart.withValues(alpha: 0.30)),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(LucideIcons.sparkles, size: 12, color: p.brandStart),
                                  const SizedBox(width: 4),
                                  Text(
                                    S.t('模板', 'Templates'),
                                    style: TextStyle(
                                      color: p.brandStart,
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ],
              ),
            ),
            PromptQueueBanner(
              queue: _st.combinedQueue,
              streaming: streaming,
              onRemove: (qid) => _mgr.removeQueued(_session.id, qid, client: widget.client),
              onClear: () => _mgr.clearQueue(_session.id, client: widget.client),
              onResumeSend: () => _mgr.flushNextQueued(_session.id, client: widget.client),
            ),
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
                return Row(
                  children: [
                    IconButton(
                      tooltip: _voiceInputMode
                          ? S.t('切换键盘输入', 'Switch to keyboard')
                          : S.t('切换语音输入', 'Switch to voice'),
                      visualDensity: VisualDensity.compact,
                      onPressed: () async {
                        if (!_voiceInputMode && !VoiceService.instance.isConfigured) {
                          final ok = await showQuickVoiceKeySheet(context);
                          if (!ok || !mounted) return;
                        }
                        setState(() => _voiceInputMode = !_voiceInputMode);
                      },
                      icon: Icon(
                        _voiceInputMode ? Icons.keyboard_alt_outlined : LucideIcons.mic,
                        size: 20,
                        color: _voiceInputMode ? p.brandStart : p.textSecondary,
                      ),
                    ),
                    IconButton(
                      tooltip: S.t('发送图片', 'Attach image'),
                      visualDensity: VisualDensity.compact,
                      onPressed: _pickImage,
                      icon: Icon(Icons.image_outlined, size: 21, color: p.textSecondary),
                    ),
                    const SizedBox(width: 2),
                    Expanded(
                      child: _voiceInputMode
                          ? VoiceHoldToTalkBar(
                              disabled: false,
                              onTranscribed: _onVoiceTranscribed,
                              onError: (msg) {
                                if (!mounted) return;
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(content: Text(msg)),
                                );
                              },
                            )
                          : TextField(
                              controller: _inputCtrl,
                              minLines: 1,
                              maxLines: 4,
                              textInputAction: TextInputAction.send,
                              onSubmitted: (_) => _send(),
                              decoration: InputDecoration(
                                hintText: streaming
                                    ? S.t('输入下一条指令加入队列...', 'Queue next prompt...')
                                    : S.t('输入任务指令...', 'Enter prompt...'),
                              ),
                            ),
                    ),
                    const SizedBox(width: 6),
                    if (streaming) ...[
                      IconButton.filled(
                        tooltip: S.t('停止生成', 'Stop'),
                        style: IconButton.styleFrom(
                          backgroundColor: p.danger,
                          foregroundColor: Colors.white,
                          minimumSize: Size(hasDraft ? 38 : 44, 44),
                        ),
                        onPressed: _stopStreaming,
                        icon: const Icon(Icons.stop_rounded, size: 20),
                      ),
                      if (hasDraft) ...[
                        const SizedBox(width: 6),
                        IconButton.filled(
                          tooltip: S.t('加入发送队列', 'Add to queue'),
                          style: IconButton.styleFrom(
                            backgroundColor: p.brandStart,
                            foregroundColor: Colors.white,
                            minimumSize: const Size(42, 44),
                          ),
                          onPressed: () => _send(),
                          icon: const Icon(Icons.schedule_send_rounded, size: 19),
                        ),
                      ],
                    ] else
                      IconButton.filled(
                        style: IconButton.styleFrom(
                          backgroundColor: p.brandStart,
                          foregroundColor: Colors.white,
                          minimumSize: const Size(44, 44),
                        ),
                        onPressed: () => _send(),
                        icon: const Icon(Icons.arrow_upward_rounded),
                      ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
  void _onVoiceTranscribed(String text) {
    final clean = text.trim();
    if (clean.isEmpty) return;
    if (VoiceService.instance.autoSend) {
      unawaited(_send(clean));
      return;
    }
    final existing = _inputCtrl.text.trim();
    final combined = existing.isEmpty ? clean : '$existing $clean';
    _inputCtrl.text = combined;
    _inputCtrl.selection = TextSelection.collapsed(offset: combined.length);
    setState(() => _voiceInputMode = false);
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
      setState(() => _selectedEffort = picked);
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
