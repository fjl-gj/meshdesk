import 'dart:async';
import 'package:material_ui/material_ui.dart';
import '../models/bridge_models.dart';
import 'direct_bridge_client.dart';
import 'native_bridge.dart';

class ToolTraceStep {
  const ToolTraceStep({
    required this.toolName,
    required this.detail,
    required this.timestamp,
  });

  final String toolName;
  final String detail;
  final DateTime timestamp;
}

class ActiveSessionState {
  ActiveSessionState();

  final List<ChatMessage> messages = [];
  final List<ArtifactItem> artifacts = [];
  final Map<String, List<ToolTraceStep>> toolTraces = {};
  bool loadedOnce = false;
  bool streaming = false;
  String? statusHint;
  StreamSubscription<BridgeStreamEvent>? _sub;
}

class SessionStreamManager extends ChangeNotifier {
  SessionStreamManager._();
  static final SessionStreamManager instance = SessionStreamManager._();

  final Map<String, ActiveSessionState> _states = {};
  String? activeVisibleSessionId;
  bool appInBackground = false;

  ActiveSessionState stateOf(String sessionId) =>
      _states.putIfAbsent(sessionId, ActiveSessionState.new);

  bool isStreaming(String sessionId) => _states[sessionId]?.streaming == true;

  Set<String> get streamingSessionIds => _states.entries
      .where((e) => e.value.streaming)
      .map((e) => e.key)
      .toSet();

  void seedHistory(
    String sessionId,
    List<ChatMessage> messages,
    List<ArtifactItem> artifacts,
  ) {
    final st = stateOf(sessionId);
    st.loadedOnce = true;
    st.artifacts
      ..clear()
      ..addAll(artifacts);
    if (!st.streaming) {
      st.messages
        ..clear()
        ..addAll(messages);
    }
    notifyListeners();
  }

  void stop(String sessionId) {
    final st = _states[sessionId];
    if (st == null) return;
    st._sub?.cancel();
    st._sub = null;
    st.streaming = false;
    st.statusHint = null;
    notifyListeners();
  }
  Future<void> sendPrompt({
    required DirectBridgeClient client,
    required AgentSession session,
    required String rawText,
    PickedImage? image,
    String? model,
  }) async {
    final st = stateOf(session.id);
    if (st.streaming) return;
    final now = DateTime.now();
    final userDisplay = image != null
        ? '[图片: ${image.name}]${rawText.isNotEmpty ? '\n$rawText' : ''}'
        : rawText;

    st.streaming = true;
    st.loadedOnce = true;
    st.statusHint = image != null
        ? '正在 E2EE 加密上传图片...'
        : '正在连接 ${session.providerId}...';
    st.messages.add(ChatMessage(
      id: 'u_${now.microsecondsSinceEpoch}',
      role: 'user',
      content: userDisplay,
      createdAt: now,
    ));
    final assistantId = 'a_${now.microsecondsSinceEpoch}';
    st.messages.add(ChatMessage(
      id: assistantId,
      role: 'assistant',
      content: '',
      createdAt: now,
    ));
    notifyListeners();

    var promptToSend = rawText;
    if (image != null) {
      try {
        final remotePath = await client.uploadImage(
          sessionId: session.id,
          fileName: image.name,
          bytes: image.bytes,
          workdir: session.workdir,
        );
        final prefix = '请查看我刚从手机上传的本地图片文件：$remotePath';
        promptToSend =
            rawText.isEmpty ? '$prefix\n请分析图片内容。' : '$prefix\n\n$rawText';
      } catch (e) {
        st.streaming = false;
        st.statusHint = null;
        _replaceLast(st, assistantId, 'error', '图片上传失败：$e', now);
        notifyListeners();
        return;
      }
    }

    final startedAt = DateTime.now();
    final buf = StringBuffer();
    var hadError = false;
    st._sub = client
        .streamPrompt(session.id, promptToSend, model: model)
        .listen(
      (evt) {
        switch (evt.type) {
          case 'status':
            st.statusHint = evt.text;
          case 'tool':
            final name = (evt.toolName ?? 'tool').trim();
            final detail = (evt.text ?? '').trim();
            st.statusHint = detail.isNotEmpty ? '执行 $name: $detail' : '执行 $name';
            st.toolTraces.putIfAbsent(assistantId, () => []).add(
                  ToolTraceStep(
                    toolName: name.isEmpty ? 'tool' : name,
                    detail: detail,
                    timestamp: DateTime.now(),
                  ),
                );
          case 'delta':
            buf.write(evt.text ?? '');
            _replaceLast(st, assistantId, 'assistant', buf.toString(), now);
          case 'error':
            hadError = true;
            st.statusHint = null;
            _replaceLast(st, assistantId, 'error', evt.text ?? '执行失败', now);
          case 'done':
            st.statusHint = null;
        }
        notifyListeners();
      },
      onDone: () {
        st._sub = null;
        st.streaming = false;
        st.statusHint = null;
        final elapsed = DateTime.now().difference(startedAt).inSeconds;
        final shouldNotify = appInBackground ||
            activeVisibleSessionId != session.id ||
            elapsed >= 6;
        if (shouldNotify) {
          final summary = hadError
              ? '任务执行遇到错误，点击查看详情'
              : (buf.toString().trim().isEmpty
                  ? '任务已执行完成'
                  : buf.toString().trim().replaceAll('\n', ' '));
          NativeBridge.notifyTask(
            '${session.projectName} · ${session.title}',
            summary.length > 80 ? '${summary.substring(0, 80)}...' : summary,
          );
        }
        notifyListeners();
      },
      onError: (e) {
        st._sub = null;
        st.streaming = false;
        st.statusHint = null;
        _replaceLast(st, assistantId, 'error', '连接中断：$e', now);
        notifyListeners();
      },
    );
  }

  void _replaceLast(
    ActiveSessionState st,
    String id,
    String role,
    String content,
    DateTime ts,
  ) {
    final idx = st.messages.lastIndexWhere((m) => m.id == id);
    final updated = ChatMessage(id: id, role: role, content: content, createdAt: ts);
    if (idx >= 0) {
      st.messages[idx] = updated;
    } else {
      st.messages.add(updated);
    }
  }
}
