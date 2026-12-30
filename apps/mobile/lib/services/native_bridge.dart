import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class PickedImage {
  const PickedImage({required this.name, required this.bytes});
  final String name;
  final Uint8List bytes;
}

class RecordedAudio {
  const RecordedAudio({
    required this.path,
    required this.durationMs,
    required this.size,
    this.peakLevel = 1.0,
  });

  final String path;
  final int durationMs;
  final int size;
  final double peakLevel;
}

class TtsSpeakResult {
  const TtsSpeakResult({
    required this.ok,
    this.muted = false,
    this.speechId = '',
    this.engine = '',
    this.warning = '',
    this.error = '',
  });

  final bool ok;
  final bool muted;
  final String speechId;
  final String engine;
  final String warning;
  final String error;
}

// Android passes this string unchanged through both notification intent paths.
// A legacy notification carries only the session ID.
class SessionLink {
  const SessionLink(this.sessionId, [this.deviceId, this.clientDeviceId]);
  final String sessionId;
  final String? deviceId;
  final String? clientDeviceId;

  // md1 and unscoped links may predate a re-pairing of this same host.
  bool matchesPairing(String host, String? pairing) =>
      deviceId == host && pairing?.isNotEmpty == true && clientDeviceId == pairing;

  String encode() {
    if (deviceId == null) return sessionId;
    final host = Uri.encodeComponent(deviceId!);
    if (clientDeviceId?.isNotEmpty != true) return 'md1:$host:$sessionId';
    return 'md2:$host:${Uri.encodeComponent(clientDeviceId!)}:$sessionId';
  }

  static SessionLink? parse(String raw) {
    if (raw.isEmpty) return null;
    final paired = raw.startsWith('md2:');
    if (!paired && !raw.startsWith('md1:')) return SessionLink(raw);
    final split = raw.indexOf(':', 4);
    if (split <= 4) return null;
    try {
      final host = Uri.decodeComponent(raw.substring(4, split));
      if (!paired) return SessionLink(raw.substring(split + 1), host);
      final end = raw.indexOf(':', split + 1);
      if (end <= split + 1) return null;
      return SessionLink(raw.substring(end + 1), host, Uri.decodeComponent(raw.substring(split + 1, end)));
    } catch (_) {
      return null;
    }
  }
}

class NativeBridge {
  static const _ch = MethodChannel('com.meshdesk.app/device_info');
  static final ValueNotifier<String?> pendingSessionIdNotifier =
      ValueNotifier<String?>(null);
  static final ValueNotifier<String> networkTransportNotifier =
      ValueNotifier<String>('unknown');
  // A different Wi-Fi network or restored validation can keep the same transport.
  static final headsetDisconnected = ValueNotifier<int>(0);
  static final networkPathNotifier = ValueNotifier<int>(0);
  static bool _deepLinkListening = false;

  static Future<void> initDeepLinkListener() async {
    if (_deepLinkListening) return;
    _deepLinkListening = true;
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'openSession') {
        final sid = (call.arguments as String?)?.trim();
        if (sid != null && sid.isNotEmpty) {
          pendingSessionIdNotifier.value = sid;
        }
      } else if (call.method == 'headsetDisconnected') {
        headsetDisconnected.value++;
      } else if (call.method == 'networkPathChanged') {
        networkPathNotifier.value++;
      } else if (call.method == 'networkChanged') {
        final kind = (call.arguments as String?)?.trim() ?? 'unknown';
        if (kind.isNotEmpty && networkTransportNotifier.value != kind) {
          networkTransportNotifier.value = kind;
        }
      }
      return null;
    });
    try {
      final initial =
          (await _ch.invokeMethod<String>('consumePendingSessionId'))?.trim();
      if (initial != null && initial.isNotEmpty) {
        pendingSessionIdNotifier.value = initial;
      }
    } catch (_) {}
    await refreshNetworkTransport();
  }

  /// A manual retry can recover a missed Android callback. A newer callback
  /// wins if the active network changes during the platform read.
  static Future<void> refreshNetworkTransport() async {
    final previous = networkTransportNotifier.value;
    final path = networkPathNotifier.value;
    try {
      final net = (await _ch.invokeMethod<String>('getNetworkTransport'))?.trim();
      if (net != null && net.isNotEmpty &&
          previous == networkTransportNotifier.value && path == networkPathNotifier.value) {
        networkTransportNotifier.value = net;
      }
    } catch (_) {}
  }

  static void clearPendingSessionId() {
    pendingSessionIdNotifier.value = null;
  }

  static Future<PickedImage?> pickImage() async {
    final res = await _ch.invokeMapMethod<String, dynamic>('pickImage');
    if (res == null) return null;
    final bytes = res['bytes'];
    if (bytes is! Uint8List || bytes.isEmpty) return null;
    return PickedImage(
      name: (res['name'] as String?) ?? 'image.png',
      bytes: bytes,
    );
  }

  static Future<String?> saveToDownloads({
    required String name,
    required Uint8List bytes,
    String mimeType = 'application/octet-stream',
  }) async {
    return _ch.invokeMethod<String>('saveToDownloads', {
      'name': name,
      'mimeType': mimeType,
      'bytes': bytes,
    });
  }

  static Future<void> notifyTask(
    String title,
    String body, {
    bool important = false,
    String? sessionId,
    String? deviceId,
    String? clientDeviceId,
    String? approvalId,
    DateTime? expiresAt,
  }) async {
    try {
      await _ch.invokeMethod('showNotification', {
        'title': title,
        'body': body,
        'important': important,
        if (approvalId != null && deviceId != null) ...{
          'approvalId': approvalId,
          'deviceId': deviceId,
          if (expiresAt != null) 'expiresAt': expiresAt.millisecondsSinceEpoch,
        },
        if (sessionId?.isNotEmpty == true || deviceId?.isNotEmpty == true)
          'sessionId': SessionLink(sessionId ?? '', deviceId, clientDeviceId).encode(),
      });
    } catch (_) {}
  }

  /// Only pass an authoritative snapshot. A failed poll leaves alerts intact.
  static Future<void> syncApprovalNotifications(String deviceId, Iterable<String> pending) async {
    try {
      await _ch.invokeMethod('syncApprovalNotifications', {
        'deviceId': deviceId,
        'pending': pending.toList(),
      });
    } catch (_) {}
  }

  static Future<void> startWatchService({
    required String title,
    required String body,
    String? sessionId,
    String? deviceId,
    String? clientDeviceId,
  }) async {
    try {
      await _ch.invokeMethod('startWatchService', {
        'title': title,
        'body': body,
        if (sessionId != null && sessionId.isNotEmpty) 'sessionId': SessionLink(sessionId, deviceId, clientDeviceId).encode(),
      });
    } catch (_) {}
  }

  static Future<void> stopWatchService() async {
    try {
      await _ch.invokeMethod('stopWatchService');
    } catch (_) {}
  }

  static Future<bool> requestAudioPermission() async {
    try {
      return (await _ch.invokeMethod<bool>('requestAudioPermission')) == true;
    } catch (_) {
      return false;
    }
  }

  static Future<String> readVoiceKey() async =>
      await _ch.invokeMethod<String>('readVoiceKey') ?? '';

  static Future<bool> writeVoiceKey(String value) async =>
      await _ch.invokeMethod<bool>('writeVoiceKey', {'value': value}) == true;

  static Future<bool> startRecording() async {
    return (await _ch.invokeMethod<bool>('startRecording')) == true;
  }

  static Future<RecordedAudio?> stopRecording() async {
    final res = await _ch.invokeMapMethod<String, dynamic>('stopRecording');
    if (res == null) return null;
    final path = (res['path'] as String?) ?? '';
    if (path.isEmpty) return null;
    return RecordedAudio(
      path: path,
      durationMs: (res['durationMs'] as num?)?.toInt() ?? 0,
      size: (res['size'] as num?)?.toInt() ?? 0,
      peakLevel: (res['peakLevel'] as num?)?.toDouble() ?? 1.0,
    );
  }

  static Future<double> getRecordingLevel() async {
    try {
      return (await _ch.invokeMethod<num>('getRecordingLevel'))?.toDouble() ?? 0.0;
    } catch (_) {
      return 0.0;
    }
  }

  static Future<bool> isSpeaking() async {
    try {
      return (await _ch.invokeMethod<bool>('isSpeaking')) == true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> completedSpeech(String id) async {
    if (id.isEmpty) return false;
    try {
      return await _ch.invokeMethod<String>('completedSpeechId') == id;
    } catch (_) {
      return false;
    }
  }

  static Future<void> cancelRecording() async {
    try {
      await _ch.invokeMethod('cancelRecording');
    } catch (_) {}
  }

  static Future<TtsSpeakResult> speakText(
    String text, {
    String lang = 'zh',
    double rate = 1.0,
  }) async {
    try {
      final raw = await _ch.invokeMethod<dynamic>(
        'speakText',
        {'text': text, 'lang': lang, 'rate': rate},
      );
      if (raw is Map) {
        return TtsSpeakResult(
          ok: raw['ok'] == true,
          muted: raw['muted'] == true,
          speechId: (raw['speechId'] as String?) ?? '',
          engine: (raw['engine'] as String?) ?? '',
          warning: (raw['warning'] as String?) ?? '',
          error: (raw['error'] as String?) ?? '',
        );
      }
      return TtsSpeakResult(ok: raw == true);
    } catch (e) {
      return TtsSpeakResult(ok: false, error: '语音通道调用失败：$e');
    }
  }

  static Future<bool> openTtsSettings() async {
    try {
      return (await _ch.invokeMethod<bool>('openTtsSettings')) == true;
    } catch (_) {
      return false;
    }
  }

  static Future<void> stopSpeaking() async {
    try {
      await _ch.invokeMethod('stopSpeaking');
    } catch (_) {}
  }

  static Future<bool> isHeadsetAudioConnected() async {
    try {
      return (await _ch.invokeMethod<bool>('isHeadsetAudioConnected')) == true;
    } catch (_) {
      return false;
    }
  }
}
