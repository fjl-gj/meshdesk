class AgentProviderInfo {
  const AgentProviderInfo({
    required this.id,
    required this.name,
    required this.available,
    this.version,
    this.description = '',
  });

  final String id;
  final String name;
  final bool available;
  final String? version;
  final String description;

  factory AgentProviderInfo.fromJson(Map<String, dynamic> j) =>
      AgentProviderInfo(
        id: j['id'] as String? ?? '',
        name: j['name'] as String? ?? '',
        available: (j['available'] as bool?) ?? false,
        version: j['version'] as String?,
        description: j['description'] as String? ?? '',
      );
}

class ChatMessage {
  const ChatMessage({
    required this.id,
    required this.role,
    required this.content,
    required this.createdAt,
  });

  final String id;
  final String role;
  final String content;
  final DateTime createdAt;

  factory ChatMessage.fromJson(Map<String, dynamic> j) => ChatMessage(
        id: j['id'] as String? ?? '',
        role: j['role'] as String? ?? 'assistant',
        content: j['content'] as String? ?? '',
        createdAt: DateTime.tryParse(j['createdAt'] as String? ?? '') ??
            DateTime.now(),
      );
}

class AgentSession {
  const AgentSession({
    required this.id,
    required this.providerId,
    required this.title,
    required this.workdir,
    required this.updatedAt,
    this.remoteSessionId,
    this.messages = const [],
  });

  final String id;
  final String providerId;
  final String title;
  final String workdir;
  final DateTime updatedAt;
  final String? remoteSessionId;
  final List<ChatMessage> messages;

  factory AgentSession.fromJson(Map<String, dynamic> j) {
    final rawMsgs = (j['messages'] as List<dynamic>?) ?? const [];
    return AgentSession(
      id: j['id'] as String? ?? '',
      providerId: j['providerId'] as String? ?? 'codex',
      title: j['title'] as String? ?? '未命名会话',
      workdir: j['workdir'] as String? ?? '',
      updatedAt: DateTime.tryParse(j['updatedAt'] as String? ?? '') ??
          DateTime.now(),
      remoteSessionId: j['remoteSessionId'] as String?,
      messages: rawMsgs
          .whereType<Map<String, dynamic>>()
          .map(ChatMessage.fromJson)
          .toList(),
    );
  }
}

class BridgeStreamEvent {
  const BridgeStreamEvent({
    required this.type,
    this.text,
    this.toolName,
    this.remoteSessionId,
  });

  final String type; // status | delta | tool | session | done | error
  final String? text;
  final String? toolName;
  final String? remoteSessionId;

  factory BridgeStreamEvent.fromJson(Map<String, dynamic> j) =>
      BridgeStreamEvent(
        type: j['type'] as String? ?? 'delta',
        text: j['text'] as String?,
        toolName: j['toolName'] as String?,
        remoteSessionId: j['remoteSessionId'] as String?,
      );
}
