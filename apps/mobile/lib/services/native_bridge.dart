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
    this.engine = '',
    this.warning = '',
    this.error = '',
  });

  final bool ok;
  final bool muted;
  final String engine;
  final String warning;
  final String error;
}

class NativeBridge {
  static const _ch = MethodChannel('com.meshdesk.app/device_info');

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

  static Future<void> notifyTask(
    String title,
    String body, {
    bool important = false,
  }) async {
    try {
      await _ch.invokeMethod('showNotification', {
        'title': title,
        'body': body,
        'important': important,
      });
    } catch (_) {}
  }

  static Future<bool> requestAudioPermission() async {
    try {
      return (await _ch.invokeMethod<bool>('requestAudioPermission')) == true;
    } catch (_) {
      return false;
    }
  }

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
