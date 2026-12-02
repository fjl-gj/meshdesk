import 'dart:convert';
import 'package:http/http.dart' as http;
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
  }) async {
    final text = utf8.decode(resp.bodyBytes, allowMalformed: true);
    final raw = jsonDecode(text) as Map<String, dynamic>;
    if (raw.containsKey('v') && raw.containsKey('n') && raw.containsKey('c')) {
      return E2eeService.decryptJson(
        sharedKeyB64: sharedKey,
        envelope: raw,
        aad: aad,
      );
    }
    return raw;
  }
}
