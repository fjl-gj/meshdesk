import 'dart:convert';
import 'dart:typed_data';

class DetectedScreenQR {
  const DetectedScreenQR({
    required this.index,
    required this.content,
    required this.kind,
    required this.label,
    required this.isUrl,
    this.pngBytes,
  });

  final int index;
  final String content;
  final String kind;
  final String label;
  final bool isUrl;
  final Uint8List? pngBytes;

  factory DetectedScreenQR.fromJson(Map<String, dynamic> j) {
    Uint8List? bytes;
    final b64 = (j['pngBase64'] as String? ?? '').trim();
    if (b64.isNotEmpty) {
      try {
        bytes = base64Decode(b64);
      } catch (_) {}
    }
    return DetectedScreenQR(
      index: (j['index'] as num?)?.toInt() ?? 1,
      content: (j['content'] as String? ?? '').trim(),
      kind: (j['kind'] as String? ?? 'text').trim(),
      label: (j['label'] as String? ?? '').trim(),
      isUrl: j['isUrl'] == true,
      pngBytes: bytes,
    );
  }
}

class ScreenQRScanResult {
  const ScreenQRScanResult({
    required this.capturedAt,
    required this.screenWidth,
    required this.screenHeight,
    required this.codes,
  });

  final String capturedAt;
  final int screenWidth;
  final int screenHeight;
  final List<DetectedScreenQR> codes;

  factory ScreenQRScanResult.fromJson(Map<String, dynamic> j) {
    final raw = (j['codes'] as List<dynamic>?) ?? const [];
    return ScreenQRScanResult(
      capturedAt: (j['capturedAt'] as String? ?? '').trim(),
      screenWidth: (j['screenWidth'] as num?)?.toInt() ?? 0,
      screenHeight: (j['screenHeight'] as num?)?.toInt() ?? 0,
      codes: raw
          .whereType<Map<String, dynamic>>()
          .map(DetectedScreenQR.fromJson)
          .toList(),
    );
  }
}

class WeixinRemoteStatus {
  const WeixinRemoteStatus({
    required this.state,
    required this.connected,
    this.ownerMasked = '',
    this.activeProvider = '',
    this.activeTitle = '',
    this.qrStatus = '',
    this.qrUrl = '',
    this.qrExpiresAt = '',
    this.lastError = '',
    this.qrPngBytes,
  });

  final String state;
  final bool connected;
  final String ownerMasked;
  final String activeProvider;
  final String activeTitle;
  final String qrStatus;
  final String qrUrl;
  final String qrExpiresAt;
  final String lastError;
  final Uint8List? qrPngBytes;

  factory WeixinRemoteStatus.fromJson(Map<String, dynamic> j) {
    Uint8List? bytes;
    final b64 = (j['qrPngBase64'] as String? ?? '').trim();
    if (b64.isNotEmpty) {
      try {
        bytes = base64Decode(b64);
      } catch (_) {}
    }
    return WeixinRemoteStatus(
      state: (j['state'] as String? ?? 'idle').trim(),
      connected: j['connected'] == true,
      ownerMasked: (j['ownerMasked'] as String? ?? '').trim(),
      activeProvider: (j['activeProvider'] as String? ?? '').trim(),
      activeTitle: (j['activeTitle'] as String? ?? '').trim(),
      qrStatus: (j['qrStatus'] as String? ?? '').trim(),
      qrUrl: (j['qrUrl'] as String? ?? '').trim(),
      qrExpiresAt: (j['qrExpiresAt'] as String? ?? '').trim(),
      lastError: (j['lastError'] as String? ?? '').trim(),
      qrPngBytes: bytes,
    );
  }
}
