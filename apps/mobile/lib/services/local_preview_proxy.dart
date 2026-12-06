import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:material_ui/material_ui.dart';
import '../l10n/app_strings.dart';
import '../models/remote_device.dart';
import 'direct_bridge_client.dart';
import 'official_connector.dart';

typedef PreviewForwarder = Future<PreviewProxyResponse> Function({
  required int port,
  required String method,
  required String path,
  required Map<String, String> headers,
  required String bodyBase64,
});

class LocalhostPreviewTarget {
  const LocalhostPreviewTarget({
    required this.port,
    required this.pathAndQuery,
    required this.rawUrl,
  });

  final int port;
  final String pathAndQuery;
  final String rawUrl;

  static LocalhostPreviewTarget? tryParse(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final uri = Uri.tryParse(trimmed);
    if (uri == null) return null;
    if (uri.scheme != 'http' && uri.scheme != 'https') return null;
    final host = uri.host.toLowerCase();
    if (host != '127.0.0.1' && host != 'localhost' && host != '::1') {
      return null;
    }
    if (!uri.hasPort) return null;
    final port = uri.port;
    if (port < 1024 || port > 65535 || port == 7890) return null;
    final path = uri.path.isEmpty ? '/' : uri.path;
    final pq = uri.hasQuery ? '$path?${uri.query}' : path;
    return LocalhostPreviewTarget(port: port, pathAndQuery: pq, rawUrl: trimmed);
  }

  static final _urlRe = RegExp(
    r'https?://(?:127\.0\.0\.1|localhost|\[::1\]):(\d{4,5})(?:[^\s)`"<>\]，。；！]*)',
    caseSensitive: false,
  );

  static List<LocalhostPreviewTarget> extractFromText(String text, {int max = 2}) {
    final seenPorts = <int>{};
    final out = <LocalhostPreviewTarget>[];
    for (final m in _urlRe.allMatches(text)) {
      final raw = m.group(0) ?? '';
      final parsed = tryParse(raw);
      if (parsed == null || !seenPorts.add(parsed.port)) continue;
      out.add(parsed);
      if (out.length >= max) break;
    }
    return out;
  }
}

class LocalPreviewProxy {
  LocalPreviewProxy._();
  static final LocalPreviewProxy instance = LocalPreviewProxy._();

  HttpServer? _server;
  int? _remotePort;
  String? _deviceKey;
  PreviewForwarder? _forwarder;
  Timer? _idleTimer;

  static const _idleTimeout = Duration(minutes: 20);

  int? get activeLocalPort => _server?.port;
  int? get activeRemotePort => _remotePort;
  String? get activeDeviceKey => _deviceKey;

  Future<Uri> startForDevice(RemoteDevice device, LocalhostPreviewTarget target) {
    final client = DirectBridgeClient(device);
    return startWithForwarder(
      deviceKey: device.id,
      remotePort: target.port,
      initialPathAndQuery: target.pathAndQuery,
      forwarder: ({
        required int port,
        required String method,
        required String path,
        required Map<String, String> headers,
        required String bodyBase64,
      }) =>
          client.proxyLocalHttp(
        port: port,
        method: method,
        path: path,
        headers: headers,
        bodyBase64: bodyBase64,
      ),
    );
  }

  Future<Uri> startWithForwarder({
    required String deviceKey,
    required int remotePort,
    required PreviewForwarder forwarder,
    String initialPathAndQuery = '/',
  }) async {
    _remotePort = remotePort;
    _deviceKey = deviceKey;
    _forwarder = forwarder;

    if (_server == null) {
      final srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      _server = srv;
      srv.listen(
        _handleRequest,
        onError: (_) {},
      );
    }
    _bumpIdle();
    final pq = initialPathAndQuery.startsWith('/')
        ? initialPathAndQuery
        : '/$initialPathAndQuery';
    return Uri.parse('http://127.0.0.1:${_server!.port}$pq');
  }

  void _bumpIdle() {
    _idleTimer?.cancel();
    _idleTimer = Timer(_idleTimeout, () {
      stop();
    });
  }

  Future<void> _handleRequest(HttpRequest req) async {
    _bumpIdle();
    final port = _remotePort;
    final forwarder = _forwarder;
    if (port == null || forwarder == null) {
      req.response
        ..statusCode = HttpStatus.serviceUnavailable
        ..headers.contentType = ContentType.text
        ..write('MeshDesk preview proxy stopped');
      await req.response.close();
      return;
    }

    try {
      final reqHeaders = <String, String>{};
      req.headers.forEach((name, values) {
        final lk = name.toLowerCase();
        if (lk == 'host' || lk == 'connection' || lk == 'content-length' || lk == 'accept-encoding') {
          return;
        }
        if (values.isNotEmpty) reqHeaders[name] = values.join(', ');
      });

      final bodyChunks = <int>[];
      await for (final chunk in req) {
        bodyChunks.addAll(chunk);
        if (bodyChunks.length > 10 * 1024 * 1024) {
          throw Exception('Request body too large');
        }
      }
      final bodyB64 = bodyChunks.isEmpty ? '' : base64Encode(bodyChunks);

      final path = req.uri.hasQuery ? '${req.uri.path}?${req.uri.query}' : req.uri.path;
      final res = await forwarder(
        port: port,
        method: req.method,
        path: path.isEmpty ? '/' : path,
        headers: reqHeaders,
        bodyBase64: bodyB64,
      );

      req.response.statusCode = res.status;
      res.headers.forEach((k, v) {
        final lk = k.toLowerCase();
        if (lk == 'content-length' || lk == 'transfer-encoding' || lk == 'connection' || lk == 'content-encoding') {
          return;
        }
        req.response.headers.set(k, v);
      });
      req.response.headers.contentLength = res.bodyBytes.length;
      if (req.method.toUpperCase() != 'HEAD') {
        req.response.add(res.bodyBytes);
      }
      await req.response.close();
    } catch (e) {
      final errText = e.toString().replaceFirst('Exception: ', '');
      final escaped = const HtmlEscape().convert(errText);
      req.response
        ..statusCode = HttpStatus.badGateway
        ..headers.contentType = ContentType.html
        ..write(
          '<!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">'
          '<body style="font-family:sans-serif;padding:28px;background:#fafafa;color:#111">'
          '<h3>MeshDesk E2EE 预览暂不可用</h3>'
          '<p style="color:#555">电脑本地端口 <b>:$port</b> 响应失败：$escaped</p>'
          '<p style="color:#777;font-size:13px">请确认电脑端的开发服务仍在运行，且 MeshDesk Bridge 已升级至 v0.12.8+。</p>'
          '</body>',
        );
      await req.response.close();
    }
  }

  Future<void> stop() async {
    _idleTimer?.cancel();
    _idleTimer = null;
    _remotePort = null;
    _deviceKey = null;
    _forwarder = null;
    final srv = _server;
    _server = null;
    if (srv != null) {
      await srv.close(force: true);
    }
  }
}

Future<void> openRemoteLocalhostPreview(
  BuildContext context,
  RemoteDevice device,
  String rawUrl,
) async {
  final target = LocalhostPreviewTarget.tryParse(rawUrl);
  if (target == null) return;
  try {
    final localUri = await LocalPreviewProxy.instance.startForDevice(device, target);
    if (!context.mounted) return;
    await OfficialConnector.open(context, localUri.toString());
  } catch (e) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(S.t(
            '无法启动 5G 端口预览：${e.toString().replaceFirst('Exception: ', '')}',
            'Preview proxy failed: ${e.toString().replaceFirst('Exception: ', '')}',
          )),
        ),
      );
  }
}
