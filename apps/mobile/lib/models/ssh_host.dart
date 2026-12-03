enum SshAuthType { password, privateKey }

class SshHostProfile {
  const SshHostProfile({
    required this.id,
    required this.name,
    required this.host,
    this.port = 22,
    required this.username,
    this.authType = SshAuthType.password,
    this.secret = '',
    this.passphrase = '',
    this.note = '',
  });

  final String id;
  final String name;
  final String host;
  final int port;
  final String username;
  final SshAuthType authType;
  final String secret; // password or PEM private key
  final String passphrase;
  final String note;

  String get addressLabel => '$username@$host${port == 22 ? '' : ':$port'}';

  SshHostProfile copyWith({
    String? name,
    String? host,
    int? port,
    String? username,
    SshAuthType? authType,
    String? secret,
    String? passphrase,
    String? note,
  }) =>
      SshHostProfile(
        id: id,
        name: name ?? this.name,
        host: host ?? this.host,
        port: port ?? this.port,
        username: username ?? this.username,
        authType: authType ?? this.authType,
        secret: secret ?? this.secret,
        passphrase: passphrase ?? this.passphrase,
        note: note ?? this.note,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'host': host,
        'port': port,
        'username': username,
        'authType': authType.name,
        'secret': secret,
        'passphrase': passphrase,
        'note': note,
      };

  factory SshHostProfile.fromJson(Map<String, dynamic> j) => SshHostProfile(
        id: j['id'] as String? ?? '',
        name: j['name'] as String? ?? '',
        host: j['host'] as String? ?? '',
        port: (j['port'] as num?)?.toInt() ?? 22,
        username: j['username'] as String? ?? 'root',
        authType: j['authType'] == SshAuthType.privateKey.name
            ? SshAuthType.privateKey
            : SshAuthType.password,
        secret: j['secret'] as String? ?? '',
        passphrase: j['passphrase'] as String? ?? '',
        note: j['note'] as String? ?? '',
      );
}
