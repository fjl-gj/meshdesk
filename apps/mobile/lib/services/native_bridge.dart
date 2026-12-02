import 'package:flutter/services.dart';

class PickedImage {
  const PickedImage({required this.name, required this.bytes});
  final String name;
  final Uint8List bytes;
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
}
