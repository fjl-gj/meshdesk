enum ConnectionMode {
  officialTunnel,
  directBridge,
}

enum OfficialProvider {
  antigravity,
  codex,
  claude,
  other,
}

extension OfficialProviderMeta on OfficialProvider {
  String get label => switch (this) {
        OfficialProvider.antigravity => 'Antigravity 官方',
        OfficialProvider.codex => 'Codex 官方',
        OfficialProvider.claude => 'Claude 官方',
        OfficialProvider.other => '官方远控',
      };
}

extension ConnectionModeMeta on ConnectionMode {
  String get id => switch (this) {
        ConnectionMode.officialTunnel => 'official_tunnel',
        ConnectionMode.directBridge => 'direct_bridge',
      };

  String get label => switch (this) {
        ConnectionMode.officialTunnel => '官方远控',
        ConnectionMode.directBridge => 'E2EE Bridge',
      };

  static ConnectionMode fromId(String? value) {
    return value == 'direct_bridge'
        ? ConnectionMode.directBridge
        : ConnectionMode.officialTunnel;
  }
}

class RemoteDevice {
  const RemoteDevice({
    required this.id,
    required this.name,
    required this.mode,
    required this.endpoint,
    required this.createdAt,
    this.token,
    this.clientDeviceId,
    this.sharedKey,
    this.instanceId,
    this.conversationId,
    this.note,
    this.pinned = false,
    this.legacyDrafts = false,
    this.lastConnectedAt,
  });

  final String id;
  final String name;
  final ConnectionMode mode;
  final String endpoint;
  final String? token;
  final String? clientDeviceId;
  final String? sharedKey;
  final String? instanceId;
  final String? conversationId;
  final String? note;
  final bool pinned;
  // New scans and vault imports must not inherit an old host's unbound drafts.
  final bool legacyDrafts;
  final DateTime createdAt;
  final DateTime? lastConnectedAt;

  bool get hasE2ee =>
      clientDeviceId != null &&
      clientDeviceId!.isNotEmpty &&
      sharedKey != null &&
      sharedKey!.isNotEmpty;

  OfficialProvider get officialProvider {
    final lower = endpoint.toLowerCase();
    if (lower.contains('antigravity.google')) {
      return OfficialProvider.antigravity;
    }
    if (lower.contains('chatgpt.com/codex') ||
        lower.contains('chat.openai.com/codex')) {
      return OfficialProvider.codex;
    }
    if (lower.contains('claude.ai/code')) {
      return OfficialProvider.claude;
    }
    return OfficialProvider.other;
  }

  RemoteDevice copyWith({
    String? name,
    String? endpoint,
    String? token,
    String? clientDeviceId,
    String? sharedKey,
    String? instanceId,
    String? conversationId,
    String? note,
    bool? pinned,
    bool? legacyDrafts,
    DateTime? lastConnectedAt,
  }) {
    return RemoteDevice(
      id: id,
      name: name ?? this.name,
      mode: mode,
      endpoint: endpoint ?? this.endpoint,
      token: token ?? this.token,
      clientDeviceId: clientDeviceId ?? this.clientDeviceId,
      sharedKey: sharedKey ?? this.sharedKey,
      instanceId: instanceId ?? this.instanceId,
      conversationId: conversationId ?? this.conversationId,
      note: note ?? this.note,
      pinned: pinned ?? this.pinned,
      legacyDrafts: (legacyDrafts ?? this.legacyDrafts) &&
          (clientDeviceId == null || clientDeviceId == this.clientDeviceId) &&
          (sharedKey == null || sharedKey == this.sharedKey) &&
          (instanceId == null || this.instanceId == null || instanceId == this.instanceId),
      createdAt: createdAt,
      lastConnectedAt: lastConnectedAt ?? this.lastConnectedAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'mode': mode.id,
        'endpoint': endpoint,
        'token': token,
        'clientDeviceId': clientDeviceId,
        'sharedKey': sharedKey,
        'instanceId': instanceId,
        'conversationId': conversationId,
        'note': note,
        'pinned': pinned,
        'legacyDrafts': legacyDrafts,
        'createdAt': createdAt.toIso8601String(),
        'lastConnectedAt': lastConnectedAt?.toIso8601String(),
      };

  factory RemoteDevice.fromJson(Map<String, dynamic> json) => RemoteDevice(
        id: json['id'] as String,
        name: json['name'] as String,
        mode: ConnectionModeMeta.fromId(json['mode'] as String?),
        endpoint: json['endpoint'] as String,
        token: json['token'] as String?,
        clientDeviceId: json['clientDeviceId'] as String?,
        sharedKey: json['sharedKey'] as String?,
        instanceId: json['instanceId'] as String?,
        conversationId: json['conversationId'] as String?,
        note: json['note'] as String?,
        pinned: (json['pinned'] as bool?) ?? false,
        legacyDrafts: json['legacyDrafts'] == true,
        createdAt: DateTime.tryParse(json['createdAt'] as String? ?? '') ??
            DateTime.now(),
        lastConnectedAt: json['lastConnectedAt'] != null
            ? DateTime.tryParse(json['lastConnectedAt'] as String)
            : null,
      );
}
