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
  });

  final DirectBridgeClient client;
  final AgentSession session;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final _inputCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();
  final List<ChatMessage> _messages = [];
  final List<ArtifactItem> _artifacts = [];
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
    await for (final evt in widget.client.streamPrompt(widget.session.id, text)) {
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
              '${widget.session.providerId.toUpperCase()} · ${widget.session.workdir}',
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
              child: Row(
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
            ),
          ),
        ],
      ),
    );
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
