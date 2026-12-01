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

class ArtifactItem {
  const ArtifactItem({
    required this.path,
    required this.name,
    required this.kind,
    required this.size,
    required this.updatedAt,
  });

  final String path;
  final String name;
  final String kind; // doc | image | video | file
  final int size;
  final DateTime updatedAt;

  factory ArtifactItem.fromJson(Map<String, dynamic> j) => ArtifactItem(
        path: j['path'] as String? ?? '',
        name: j['name'] as String? ?? '',
        kind: j['kind'] as String? ?? 'file',
        size: (j['size'] as num?)?.toInt() ?? 0,
        updatedAt: DateTime.tryParse(j['updatedAt'] as String? ?? '') ??
            DateTime.now(),
      );

  String get sizeLabel {
    if (size < 1024) return '$size B';
    if (size < 1024 * 1024) return '${(size / 1024).toStringAsFixed(1)} KB';
    return '${(size / (1024 * 1024)).toStringAsFixed(2)} MB';
  }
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
    this.source = 'local',
    this.artifactCount = 0,
    this.remoteSessionId,
    this.messages = const [],
    this.artifacts = const [],
  });

  final String id;
  final String providerId;
  final String title;
  final String workdir;
  final DateTime updatedAt;
  final String source;
  final int artifactCount;
  final String? remoteSessionId;
  final List<ChatMessage> messages;
  final List<ArtifactItem> artifacts;

  factory AgentSession.fromJson(Map<String, dynamic> j) {
    final rawMsgs = (j['messages'] as List<dynamic>?) ?? const [];
    final rawArts = (j['artifacts'] as List<dynamic>?) ?? const [];
    final arts = rawArts
        .whereType<Map<String, dynamic>>()
        .map(ArtifactItem.fromJson)
        .toList();
    return AgentSession(
      id: j['id'] as String? ?? '',
      providerId: j['providerId'] as String? ?? 'codex',
      title: j['title'] as String? ?? '未命名会话',
      workdir: j['workdir'] as String? ?? '',
      source: j['source'] as String? ?? 'local',
      artifactCount: (j['artifactCount'] as num?)?.toInt() ?? arts.length,
      updatedAt: DateTime.tryParse(j['updatedAt'] as String? ?? '') ??
          DateTime.now(),
      remoteSessionId: j['remoteSessionId'] as String?,
      messages: rawMsgs
          .whereType<Map<String, dynamic>>()
          .map(ChatMessage.fromJson)
          .toList(),
      artifacts: arts,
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

  final String type;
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
