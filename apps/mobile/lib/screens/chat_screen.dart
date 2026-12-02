import 'dart:async';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../app_theme.dart';
import '../models/bridge_models.dart';
import '../services/direct_bridge_client.dart';
import '../services/native_bridge.dart';
import '../widgets/chat_bubble.dart';
import 'artifact_viewer_screen.dart';

class ChatScreen extends StatefulWidget {
  const ChatScreen({
    super.key,
    required this.client,
    required this.session,
    this.availableModels = const [],
  });

  final DirectBridgeClient client;
  final AgentSession session;
  final List<ModelOption> availableModels;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> with WidgetsBindingObserver {
  static const _quickPrompts = ['继续', '总结改动', '跑一下测试', 'git status'];
  final _inputCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();
  final List<ChatMessage> _messages = [];
  final List<ArtifactItem> _artifacts = [];
  late String _selectedModel = widget.session.model;
  StreamSubscription<BridgeStreamEvent>? _streamSub;
  PickedImage? _pendingImage;
  bool _showArtifacts = false;
  bool _loading = true;
  bool _streaming = false;
  bool _stickToBottom = true;
  bool _inBackground = false;
  String? _statusHint;

  String get _draftKey => 'meshdesk_draft_${widget.session.id}';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scrollCtrl.addListener(_onScroll);
    _inputCtrl.addListener(_saveDraft);
    _restoreDraft();
    _loadHistory();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _streamSub?.cancel();
    _scrollCtrl.removeListener(_onScroll);
    _inputCtrl.removeListener(_saveDraft);
    _inputCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _inBackground = state != AppLifecycleState.resumed;
  }

  void _onScroll() {
    if (!_scrollCtrl.hasClients) return;
    final dist = _scrollCtrl.position.maxScrollExtent - _scrollCtrl.position.pixels;
    final near = dist < 110;
    if (near != _stickToBottom) setState(() => _stickToBottom = near);
  }

  Future<void> _restoreDraft() async {
    final prefs = await SharedPreferences.getInstance();
    final d = prefs.getString(_draftKey);
    if (d != null && d.isNotEmpty && mounted && _inputCtrl.text.isEmpty) {
      _inputCtrl.text = d;
    }
  }

  Future<void> _saveDraft() async {
    final prefs = await SharedPreferences.getInstance();
    final text = _inputCtrl.text;
    if (text.isEmpty) {
      await prefs.remove(_draftKey);
    } else {
      await prefs.setString(_draftKey, text);
    }
  }

  Future<void> _pickImage() async {
    try {
      final img = await NativeBridge.pickImage();
      if (img != null && mounted) {
        HapticFeedback.selectionClick();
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
    _streamSub?.cancel();
    _streamSub = null;
    HapticFeedback.selectionClick();
    if (mounted) {
      setState(() {
        _streaming = false;
        _statusHint = null;
      });
    }
  }

  Future<void> _loadHistory() async {
    try {
      final full = await widget.client.getSession(widget.session.id);
      if (!mounted) return;
      setState(() {
        _messages
          ..clear()
          ..addAll(full.messages);
        _artifacts
          ..clear()
          ..addAll(full.artifacts);
        if (_selectedModel.isEmpty && full.model.isNotEmpty) {
          _selectedModel = full.model;
        }
        _loading = false;
      });
      _scrollToBottom();
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _send([String? overrideText]) async {
    final rawText = (overrideText ?? _inputCtrl.text).trim();
    final img = _pendingImage;
    if ((rawText.isEmpty && img == null) || _streaming) return;
    if (overrideText == null) _inputCtrl.clear();

    final now = DateTime.now();
    final userDisplay = img != null
        ? '[图片: ${img.name}]${rawText.isNotEmpty ? '\n$rawText' : ''}'
        : rawText;
    setState(() {
      _pendingImage = null;
      _streaming = true;
      _stickToBottom = true;
      _statusHint = img != null ? '正在 E2EE 加密上传图片...' : '正在连接 ${widget.session.providerId}...';
      _messages.add(ChatMessage(id: 'u_$now', role: 'user', content: userDisplay, createdAt: now));
      _messages.add(ChatMessage(id: 'a_$now', role: 'assistant', content: '', createdAt: now));
    });
    _scrollToBottom(force: true);

    var promptToSend = rawText;
    if (img != null) {
      try {
        final remotePath = await widget.client.uploadImage(
          sessionId: widget.session.id,
          fileName: img.name,
          bytes: img.bytes,
          workdir: widget.session.workdir,
        );
        final prefix = '请查看我刚从手机上传的本地图片文件：$remotePath';
        promptToSend = rawText.isEmpty ? '$prefix\n请分析图片内容。' : '$prefix\n\n$rawText';
      } catch (e) {
        if (!mounted) return;
        setState(() {
          _streaming = false;
          _statusHint = null;
          _messages[_messages.length - 1] = ChatMessage(
            id: _messages.last.id,
            role: 'error',
            content: '图片上传失败：$e',
            createdAt: now,
          );
        });
        return;
      }
    }

    final startedAt = DateTime.now();
    final buf = StringBuffer();
    var hadError = false;
    _streamSub = widget.client
        .streamPrompt(widget.session.id, promptToSend, model: _selectedModel)
        .listen(
      (evt) {
        if (!mounted) return;
        setState(() {
          switch (evt.type) {
            case 'status':
              _statusHint = evt.text;
            case 'tool':
              _statusHint = '执行工具 ${evt.toolName ?? ''}: ${evt.text ?? ''}';
            case 'delta':
              buf.write(evt.text ?? '');
              _messages[_messages.length - 1] = ChatMessage(
                id: _messages.last.id,
                role: 'assistant',
                content: buf.toString(),
                createdAt: now,
              );
            case 'error':
              hadError = true;
              _statusHint = null;
              _messages[_messages.length - 1] = ChatMessage(
                id: _messages.last.id,
                role: 'error',
                content: evt.text ?? '执行失败',
                createdAt: now,
              );
            case 'done':
              _statusHint = null;
          }
        });
        _scrollToBottom();
      },
      onDone: () {
        final elapsed = DateTime.now().difference(startedAt).inSeconds;
        if (_inBackground || elapsed >= 6) {
          final summary = hadError
              ? '任务执行遇到错误，点击查看详情'
              : (buf.toString().trim().isEmpty
                  ? '任务已执行完成'
                  : buf.toString().trim().replaceAll('\n', ' '));
          NativeBridge.notifyTask(
            '${widget.session.projectName} · ${widget.session.title}',
            summary.length > 80 ? '${summary.substring(0, 80)}...' : summary,
          );
        }
        if (mounted) setState(() { _streaming = false; _statusHint = null; });
      },
      onError: (e) {
        if (mounted) {
          setState(() {
            _streaming = false;
            _statusHint = null;
            _messages[_messages.length - 1] = ChatMessage(
              id: _messages.last.id,
              role: 'error',
              content: '连接中断：$e',
              createdAt: now,
            );
          });
        }
      },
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
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.session.title, style: const TextStyle(fontSize: 16)),
            Text(
              '${widget.session.projectName}${_selectedModel.isNotEmpty ? ' · $_selectedModel' : ''}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: p.textSecondary, fontSize: 11),
            ),
          ],
        ),
        actions: [
          if (_artifacts.isNotEmpty)
            TextButton.icon(
              onPressed: () => setState(() => _showArtifacts = !_showArtifacts),
              icon: Icon(
                _showArtifacts ? Icons.chat_bubble_outline_rounded : Icons.folder_open_rounded,
                size: 17,
              ),
              label: Text(_showArtifacts ? '对话' : '产物(${_artifacts.length})'),
            ),
        ],
      ),
      body: _showArtifacts ? _buildArtifactList(p) : Column(
        children: [
          if (_statusHint != null)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              color: p.brandStart.withValues(alpha: 0.14),
              child: Text(
                '⚡ $_statusHint',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: p.brandStart, fontSize: 12, fontWeight: FontWeight.w600),
              ),
            ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _messages.isEmpty
                    ? Center(
                        child: Text(
                          '发送任意指令，直接操控电脑上的 ${widget.session.providerId}',
                          style: TextStyle(color: p.textSecondary),
                        ),
                      )
                    : Stack(
                        children: [
                          ListView.builder(
                            controller: _scrollCtrl,
                            padding: const EdgeInsets.all(16),
                            itemCount: _messages.length,
                            itemBuilder: (_, i) => ChatBubble(
                              message: _messages[i],
                              isStreaming: _streaming && i == _messages.length - 1,
                              onQuote: (q) {
                                _inputCtrl.text = '$q${_inputCtrl.text}';
                                _inputCtrl.selection = TextSelection.collapsed(
                                  offset: _inputCtrl.text.length,
                                );
                              },
                            ),
                          ),
                          if (!_stickToBottom)
                            Positioned(
                              right: 16,
                              bottom: 14,
                              child: FloatingActionButton.small(
                                heroTag: 'scroll_bottom',
                                backgroundColor: p.surfaceElevated,
                                foregroundColor: p.textPrimary,
                                onPressed: () {
                                  setState(() => _stickToBottom = true);
                                  _scrollToBottom(force: true);
                                },
                                child: const Icon(Icons.arrow_downward_rounded, size: 18),
                              ),
                            ),
                        ],
                      ),
          ),
          SafeArea(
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
                        if (widget.availableModels.isNotEmpty || _selectedModel.isNotEmpty) ...[
                          GestureDetector(
                            onTap: widget.availableModels.isEmpty ? null : _pickModel,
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
                                  Icon(Icons.auto_awesome_rounded, size: 13, color: p.brandStart),
                                  const SizedBox(width: 5),
                                  Text(
                                    _displayModelName(),
                                    style: TextStyle(color: p.textPrimary, fontSize: 11.5, fontWeight: FontWeight.w600),
                                  ),
                                  if (widget.availableModels.isNotEmpty)
                                    Icon(Icons.keyboard_arrow_down_rounded, size: 15, color: p.textSecondary),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                        ],
                        for (final qp in _quickPrompts) ...[
                          GestureDetector(
                            onTap: _streaming ? null : () => _send(qp),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                              decoration: BoxDecoration(
                                color: p.bg,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: p.border),
                              ),
                              child: Text(qp, style: TextStyle(color: p.textSecondary, fontSize: 11.5)),
                            ),
                          ),
                          const SizedBox(width: 6),
                        ],
                      ],
                    ),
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
                  Row(
                    children: [
                      IconButton(
                        tooltip: '发送图片',
                        onPressed: _streaming ? null : _pickImage,
                        icon: Icon(Icons.image_outlined, color: p.textSecondary),
                      ),
                      Expanded(
                        child: TextField(
                          controller: _inputCtrl,
                          minLines: 1,
                          maxLines: 4,
                          textInputAction: TextInputAction.send,
                          onSubmitted: (_) => _send(),
                          decoration: const InputDecoration(
                            hintText: '向 Agent 下发任务指令...',
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      IconButton.filled(
                        style: IconButton.styleFrom(
                          backgroundColor: _streaming ? p.danger : p.brandStart,
                          foregroundColor: Colors.white,
                          minimumSize: const Size(46, 46),
                        ),
                        onPressed: _streaming ? _stopStreaming : () => _send(),
                        icon: Icon(_streaming ? Icons.stop_rounded : Icons.arrow_upward_rounded),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _displayModelName() {
    if (_selectedModel.isEmpty) return '默认模型';
    for (final m in widget.availableModels) {
      if (m.id == _selectedModel) return m.name;
    }
    return _selectedModel;
  }

  Future<void> _pickModel() async {
    final p = context.palette;
    final picked = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: p.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
          children: [
            Text(
              '选择模型 (${widget.session.providerId})',
              style: TextStyle(
                color: p.textPrimary,
                fontSize: 16,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 10),
            for (final m in widget.availableModels)
              ListTile(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                title: Text(m.name, style: TextStyle(color: p.textPrimary, fontSize: 14)),
                subtitle: Text(m.id, style: TextStyle(color: p.textSecondary, fontSize: 11)),
                trailing: m.id == _selectedModel
                    ? Icon(Icons.check_circle_rounded, color: p.brandStart)
                    : null,
                onTap: () => Navigator.of(ctx).pop(m.id),
              ),
          ],
        ),
      ),
    );
    if (picked != null && mounted) setState(() => _selectedModel = picked);
  }

  Widget _buildArtifactList(AppPalette p) {
    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: _artifacts.length,
      itemBuilder: (_, i) {
        final item = _artifacts[i];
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
                  sessionId: widget.session.id,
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
