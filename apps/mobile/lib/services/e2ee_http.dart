import 'dart:convert';
import 'package:http/http.dart' as http;
import '../l10n/app_strings.dart';
import 'e2ee_service.dart';

class SignedContext {
  const SignedContext({required this.headers, required this.aad});
  final Map<String, String> headers;
  final String aad;
}

class E2eeHttp {
  static Future<SignedContext> sign({
    required String deviceId,
    required String sharedKey,
    required String method,
    required String path,
    bool jsonBody = false,
    bool sse = false,
  }) async {
    final ts = DateTime.now().millisecondsSinceEpoch.toString();
    final nonce = E2eeService.randomHex(12);
    final sig = await E2eeService.computeHmac(
      sharedKey,
      '$method\n$path\n$ts\n$nonce',
    );
    return SignedContext(
      headers: {
        'Accept': sse ? 'text/event-stream' : 'application/json',
        if (jsonBody) 'Content-Type': 'application/json',
        'X-MeshDesk-Device': deviceId,
        'X-MeshDesk-Ts': ts,
        'X-MeshDesk-Nonce': nonce,
        'X-MeshDesk-Sig': sig,
      },
      aad: '$deviceId|$ts|$method|$path',
    );
  }

  static Future<Map<String, dynamic>> decodeResponse({
    required http.Response resp,
    required String sharedKey,
    required String aad,
    void Function()? onVerified,
  }) async {
    final text = utf8.decode(resp.bodyBytes, allowMalformed: true).trim();
    if (text.isEmpty) {
      return {'error': S.t('服务端返回空响应 (HTTP ${resp.statusCode})', 'Empty server response (HTTP ${resp.statusCode})')};
    }
    final dynamic decoded;
    try {
      decoded = jsonDecode(text);
    } catch (_) {
      if (resp.statusCode == 404) {
        return {
          'error': S.t(
            '电脑端 Bridge 版本过旧或不支持此接口，请更新桌面端后再试 (HTTP 404)',
            'Desktop Bridge is outdated or does not support this endpoint. Please update Desktop (HTTP 404).',
          ),
        };
      }
      if (resp.statusCode == 502) {
        return {
          'error': S.t(
            '电脑端当前离线或正在重启重连 (HTTP 502)',
            'Host appears offline or reconnecting to relay (HTTP 502).',
          ),
        };
      }
      return {
        'error': S.t(
          '服务端返回异常响应 (HTTP ${resp.statusCode})',
          'Unexpected server response (HTTP ${resp.statusCode})',
        ),
      };
    }
    if (decoded is! Map<String, dynamic>) {
      return {
        'error': S.t(
          '服务端响应格式异常 (HTTP ${resp.statusCode})',
          'Invalid response payload format (HTTP ${resp.statusCode})',
        ),
      };
    }
    if (decoded.containsKey('v') &&
        decoded.containsKey('n') &&
        decoded.containsKey('c')) {
      final data = await E2eeService.decryptJson(
        sharedKeyB64: sharedKey,
        envelope: decoded,
        aad: aad,
      );
      onVerified?.call();
      return data;
    }
    return decoded;
  }
}
