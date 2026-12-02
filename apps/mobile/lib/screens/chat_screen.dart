import 'package:material_ui/material_ui.dart';
import '../app_theme.dart';
import '../models/bridge_models.dart';
import '../services/direct_bridge_client.dart';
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

class _ChatScreenState extends State<ChatScreen> {
  final _inputCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();
  final List<ChatMessage> _messages = [];
  final List<ArtifactItem> _artifacts = [];
  late String _selectedModel = widget.session.model;
  bool _showArtifacts = false;
  bool _loading = true;
  bool _streaming = false;
  String? _statusHint;

  @override
  void initState() {
    super.initState();
    _loadHistory();
  }

  @override
  void dispose() {
    _inputCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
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

  Future<void> _send() async {
    final text = _inputCtrl.text.trim();
    if (text.isEmpty || _streaming) return;
    _inputCtrl.clear();

    final now = DateTime.now();
    setState(() {
      _streaming = true;
      _statusHint = '正在连接 ${widget.session.providerId}...';
      _messages.add(ChatMessage(id: 'u_$now', role: 'user', content: text, createdAt: now));
      _messages.add(ChatMessage(id: 'a_$now', role: 'assistant', content: '', createdAt: now));
    });
    _scrollToBottom();

    final buf = StringBuffer();
    await for (final evt in widget.client.streamPrompt(
      widget.session.id,
      text,
      model: _selectedModel,
    )) {
      if (!mounted) break;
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
    }
    if (mounted) setState(() => _streaming = false);
  }

  void _scrollToBottom() {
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
                    : ListView.builder(
                        controller: _scrollCtrl,
                        padding: const EdgeInsets.all(16),
                        itemCount: _messages.length,
                        itemBuilder: (_, i) => ChatBubble(
                          message: _messages[i],
                          isStreaming: _streaming && i == _messages.length - 1,
                        ),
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
                  if (widget.availableModels.isNotEmpty || _selectedModel.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Row(
                        children: [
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
                                  const SizedBox(width: 6),
                                  Text(
                                    _displayModelName(),
                                    style: TextStyle(
                                      color: p.textPrimary,
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  if (widget.availableModels.isNotEmpty) ...[
                                    const SizedBox(width: 4),
                                    Icon(Icons.keyboard_arrow_down_rounded,
                                        size: 15, color: p.textSecondary),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  Row(
                    children: [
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
                          backgroundColor: p.brandStart,
                          foregroundColor: Colors.white,
                          minimumSize: const Size(46, 46),
                        ),
                        onPressed: _streaming ? null : _send,
                        icon: const Icon(Icons.arrow_upward_rounded),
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
