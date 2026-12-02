import 'dart:convert';
import 'dart:math';
import 'package:cryptography/cryptography.dart';

class E2eePairMaterial {
  const E2eePairMaterial({
    required this.clientPubB64,
    required this.sharedKeyB64,
    required this.proofB64,
  });

  final String clientPubB64;
  final String sharedKeyB64;
  final String proofB64;
}

class E2eeService {
  static final _x25519 = X25519();
  static final _aesGcm = AesGcm.with256bits();
  static final _hmacSha256 = Hmac.sha256();
  static final _hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
  static final _rng = Random.secure();

  static String encodeB64(List<int> bytes) =>
      base64UrlEncode(bytes).replaceAll('=', '');

  static List<int> decodeB64(String b64) =>
      base64Url.decode(base64Url.normalize(b64));

  static String randomHex(int byteLen) {
    final bytes = List<int>.generate(byteLen, (_) => _rng.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  static Future<E2eePairMaterial> preparePairing({
    required String bridgePubB64,
    required String pairCode,
    required String deviceId,
  }) async {
    final keyPair = await _x25519.newKeyPair();
    final clientPub = await keyPair.extractPublicKey();
    final bridgePub = SimplePublicKey(
      decodeB64(bridgePubB64),
      type: KeyPairType.x25519,
    );

    final sharedSecret = await _x25519.sharedSecretKey(
      keyPair: keyPair,
      remotePublicKey: bridgePub,
    );
    final derived = await _hkdf.deriveKey(
      secretKey: sharedSecret,
      nonce: utf8.encode(pairCode),
      info: utf8.encode('meshdesk-e2ee-v1'),
    );
    final keyBytes = await derived.extractBytes();
    final sharedB64 = encodeB64(keyBytes);
    final proof = await computeHmac(sharedB64, 'pair:$deviceId:$pairCode');

    return E2eePairMaterial(
      clientPubB64: encodeB64(clientPub.bytes),
      sharedKeyB64: sharedB64,
      proofB64: proof,
    );
  }

  static Future<String> computeHmac(String sharedKeyB64, String message) async {
    final mac = await _hmacSha256.calculateMac(
      utf8.encode(message),
      secretKey: SecretKey(decodeB64(sharedKeyB64)),
    );
    return encodeB64(mac.bytes);
  }

  static Future<Map<String, dynamic>> encryptJson({
    required String sharedKeyB64,
    required Map<String, dynamic> payload,
    required String aad,
  }) async {
    final nonce = List<int>.generate(12, (_) => _rng.nextInt(256));
    final secretBox = await _aesGcm.encrypt(
      utf8.encode(jsonEncode(payload)),
      secretKey: SecretKey(decodeB64(sharedKeyB64)),
      nonce: nonce,
      aad: utf8.encode(aad),
    );
    final combined = <int>[...secretBox.cipherText, ...secretBox.mac.bytes];
    return {
      'v': 1,
      'n': encodeB64(nonce),
      'c': encodeB64(combined),
    };
  }

  static Future<Map<String, dynamic>> decryptJson({
    required String sharedKeyB64,
    required Map<String, dynamic> envelope,
    required String aad,
  }) async {
    if (envelope['v'] != 1) throw Exception('不支持的 E2EE 协议版本');
    final nonce = decodeB64(envelope['n'] as String);
    final combined = decodeB64(envelope['c'] as String);
    if (combined.length < 16) throw Exception('密文长度无效');
    final ct = combined.sublist(0, combined.length - 16);
    final mac = Mac(combined.sublist(combined.length - 16));
    final plain = await _aesGcm.decrypt(
      SecretBox(ct, nonce: nonce, mac: mac),
      secretKey: SecretKey(decodeB64(sharedKeyB64)),
      aad: utf8.encode(aad),
    );
    return jsonDecode(utf8.decode(plain)) as Map<String, dynamic>;
  }
}
