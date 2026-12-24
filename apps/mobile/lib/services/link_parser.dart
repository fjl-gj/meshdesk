import '../models/remote_device.dart';

class ParsedLink {
  const ParsedLink({
    required this.mode,
    required this.endpoint,
    required this.suggestedName,
    this.token,
    this.pairCode,
    this.bridgePub,
    this.instanceId,
    this.conversationId,
    this.officialProvider,
  });

  final ConnectionMode mode;
  final String endpoint;
  final String suggestedName;
  final String? token;
  final String? pairCode;
  final String? bridgePub;
  final String? instanceId;
  final String? conversationId;
  final OfficialProvider? officialProvider;

  bool get needsE2eePairing =>
      pairCode != null &&
      pairCode!.isNotEmpty &&
      bridgePub != null &&
      bridgePub!.isNotEmpty;
}

class LinkParser {
  static const officialDashboardUrl = 'https://antigravity.google.com';
  static const codexRemoteUrl = 'https://chatgpt.com/codex';

  static const _officialHosts = {
    'antigravity.google.com',
    'antigravity.google',
  };

  static const _codexHosts = {
    'chatgpt.com',
    'chat.openai.com',
  };

  static ParsedLink? parse(String rawInput) {
    final trimmed = rawInput.trim();
    if (trimmed.isEmpty) return null;

    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme) return null;

    final scheme = uri.scheme.toLowerCase();
    if (scheme == 'meshdesk-pair') {
      return _parsePairUri(uri);
    }
    if (scheme == 'meshdesk-direct') {
      return _parseDirectUri(uri);
    }

    if (scheme == 'https' || scheme == 'http') {
      final host = uri.host.toLowerCase();
      if (host == 'accounts.google.com') {
        final cont = uri.queryParameters['continue'];
        if (cont != null) {
          final inner = Uri.tryParse(cont);
          if (inner != null &&
              _officialHosts.contains(inner.host.toLowerCase())) {
            return _parseOfficialUri(inner, rawOriginal: uri.toString());
          }
        }
        return null;
      }

      if (_officialHosts.contains(host)) {
        return _parseOfficialUri(uri);
      }

      if (_codexHosts.contains(host) &&
          (uri.path == '/codex' || uri.path.startsWith('/codex/'))) {
        return _parseCodexRemoteUri(uri);
      }

      if (host == 'claude.ai' &&
          (uri.path == '/code' || uri.path.startsWith('/code/'))) {
        return _parseClaudeRemoteUri(uri);
      }

      if (uri.host.isNotEmpty) {
        final portPart = uri.hasPort ? ':${uri.port}' : '';
        final endpoint = '${uri.scheme}://${uri.host}$portPart';
        return ParsedLink(
          mode: ConnectionMode.directBridge,
          endpoint: endpoint,
          suggestedName: uri.host,
          token: uri.queryParameters['token'],
        );
      }
    }

    return null;
  }

  static ParsedLink _parseOfficialUri(Uri uri, {String? rawOriginal}) {
    String? instanceId;
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segments.length >= 2 && segments[0] == 'r') {
      instanceId = segments[1];
    }

    String? conversationId;
    final p = uri.queryParameters['p'];
    if (p != null && p.startsWith('c/')) {
      conversationId = p.substring(2);
    }

    final shortId = instanceId != null && instanceId.length > 8
        ? instanceId.substring(0, 8)
        : instanceId;
    final name = shortId != null ? 'Antigravity-$shortId' : 'Antigravity 主机';

    return ParsedLink(
      mode: ConnectionMode.officialTunnel,
      endpoint: rawOriginal ?? uri.toString(),
      suggestedName: name,
      instanceId: instanceId,
      conversationId: conversationId,
      officialProvider: OfficialProvider.antigravity,
    );
  }

  static ParsedLink _parseCodexRemoteUri(Uri uri) {
    final envId = uri.queryParameters['environmentId']?.trim();
    final pairCode = uri.queryParameters['pairing_code']?.trim() ??
        uri.queryParameters['code']?.trim();
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    String? instanceId = (envId != null && envId.isNotEmpty)
        ? envId
        : (pairCode != null && pairCode.isNotEmpty)
            ? pairCode
            : (segments.length >= 2 && segments[1] != 'pair'
                ? segments[1]
                : null);

    final shortId = instanceId != null && instanceId.length > 8
        ? instanceId.substring(0, 8)
        : instanceId;
    final name = shortId != null ? 'Codex-$shortId' : 'Codex Remote';

    return ParsedLink(
      mode: ConnectionMode.officialTunnel,
      endpoint: uri.toString(),
      suggestedName: name,
      instanceId: instanceId,
      officialProvider: OfficialProvider.codex,
    );
  }

  static ParsedLink _parseClaudeRemoteUri(Uri uri) {
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    final instanceId = segments.length >= 2 ? segments[1] : null;
    final shortId = instanceId != null && instanceId.length > 8
        ? instanceId.substring(0, 8)
        : instanceId;
    final name = shortId != null ? 'Claude-$shortId' : 'Claude Remote';

    return ParsedLink(
      mode: ConnectionMode.officialTunnel,
      endpoint: uri.toString(),
      suggestedName: name,
      instanceId: instanceId,
      officialProvider: OfficialProvider.claude,
    );
  }

  static ParsedLink? _parseDirectUri(Uri uri) {
    if (uri.host.isEmpty) return null;
    final useTls = uri.queryParameters['tls'] == '1' ||
        uri.queryParameters['tls'] == 'true';
    final scheme = useTls ? 'https' : 'http';
    final portPart = uri.hasPort ? ':${uri.port}' : '';
    final endpoint = '$scheme://${uri.host}$portPart';
    final customName = uri.queryParameters['name']?.trim();

    return ParsedLink(
      mode: ConnectionMode.directBridge,
      endpoint: endpoint,
      suggestedName:
          (customName != null && customName.isNotEmpty) ? customName : uri.host,
      token: uri.queryParameters['token'],
    );
  }

  static bool _shouldDefaultTls(Uri uri) {
    final tlsParam = uri.queryParameters['tls']?.trim().toLowerCase();
    if (tlsParam == '1' || tlsParam == 'true') return true;
    if (tlsParam == '0' || tlsParam == 'false') return false;
    if (uri.hasPort && uri.port == 443) return true;
    if (uri.hasPort) return false;
    final h = uri.host.trim().toLowerCase();
    if (h.isEmpty || h == 'localhost' || h.endsWith('.local') || h.endsWith('.lan')) {
      return false;
    }
    // IPv4 / IPv6 literals default to plain HTTP unless tls=1 is explicitly set.
    if (h.contains(':') || RegExp(r'^\d{1,3}(\.\d{1,3}){3}$').hasMatch(h)) {
      return false;
    }
    return h.contains('.');
  }

  static ParsedLink? _parsePairUri(Uri uri) {
    if (uri.host.isEmpty) return null;
    final code = uri.queryParameters['code']?.trim();
    final pub = uri.queryParameters['pub']?.trim();
    if (code == null || code.isEmpty || pub == null || pub.isEmpty) return null;
    final useTls = _shouldDefaultTls(uri);
    final scheme = useTls ? 'https' : 'http';
    final portPart = uri.hasPort ? ':${uri.port}' : '';
    final cleanPath = uri.path.endsWith('/')
        ? uri.path.substring(0, uri.path.length - 1)
        : uri.path;
    final endpoint = '$scheme://${uri.host}$portPart$cleanPath';
    final customName = uri.queryParameters['name']?.trim();

    return ParsedLink(
      mode: ConnectionMode.directBridge,
      endpoint: endpoint,
      suggestedName:
          (customName != null && customName.isNotEmpty) ? customName : uri.host,
      pairCode: code,
      instanceId: pub,
      bridgePub: pub,
    );
  }
}
