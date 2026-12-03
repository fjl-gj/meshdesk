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
  });

  final String path;
  final int durationMs;
  final int size;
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

  static Future<void> notifyTask(String title, String body) async {
    try {
      await _ch.invokeMethod('showNotification', {'title': title, 'body': body});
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
    );
  }

  static Future<void> cancelRecording() async {
    try {
      await _ch.invokeMethod('cancelRecording');
    } catch (_) {}
  }

  static Future<void> speakText(String text, {String lang = 'zh'}) async {
    try {
      await _ch.invokeMethod('speakText', {'text': text, 'lang': lang});
    } catch (_) {}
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
