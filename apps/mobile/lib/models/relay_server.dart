class RelayServer {
  const RelayServer({
    required this.id,
    required this.name,
    required this.url,
    this.secret = '',
    this.ghProxy = 'https://dl.meshdeskai.com/',
  });

  final String id;
  final String name;
  final String url;
  final String secret;
  final String ghProxy;

  String get normalizedUrl =>
      url.trim().endsWith('/') ? url.trim().substring(0, url.trim().length - 1) : url.trim();

  RelayServer copyWith({
    String? name,
    String? url,
    String? secret,
    String? ghProxy,
  }) {
    return RelayServer(
      id: id,
      name: name ?? this.name,
      url: url ?? this.url,
      secret: secret ?? this.secret,
      ghProxy: ghProxy ?? this.ghProxy,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'url': normalizedUrl,
        'secret': secret,
        'ghProxy': ghProxy,
      };

  factory RelayServer.fromJson(Map<String, dynamic> j) => RelayServer(
        id: j['id'] as String? ?? '',
        name: j['name'] as String? ?? '云端中继',
        url: j['url'] as String? ?? '',
        secret: j['secret'] as String? ?? '',
        ghProxy: j['ghProxy'] as String? ?? 'https://dl.meshdeskai.com/',
      );
}

class RelayNodeItem {
  const RelayNodeItem({required this.id, required this.connectedAt});
  final String id;
  final String connectedAt;
}

class RelayProbeResult {
  const RelayProbeResult({
    required this.online,
    this.code = '',
    this.diagnosis = '',
    this.latencyMs,
    this.version = '',
    this.remoteUpdateEnabled = true,
    this.uptimeSec = 0,
    this.onlineCount = 0,
    this.nodes = const [],
    this.error = '',
  });

  final bool online;
  final String code;
  final String diagnosis;
  final int? latencyMs;
  final String version;
  final bool remoteUpdateEnabled;
  final int uptimeSec;
  final int onlineCount;
  final List<RelayNodeItem> nodes;
  final String error;
}
