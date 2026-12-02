import 'package:flutter/services.dart';
import 'app_updater.dart';

class ClientDeviceMeta {
  const ClientDeviceMeta({
    this.brand = '',
    this.manufacturer = '',
    this.model = '',
    this.device = '',
    this.product = '',
    this.androidVer = '',
    this.androidId = '',
    this.mac = '',
    this.appVersion = AppUpdater.currentVersion,
  });

  final String brand;
  final String manufacturer;
  final String model;
  final String device;
  final String product;
  final String androidVer;
  final String androidId;
  final String mac;
  final String appVersion;

  String get displayName {
    final b = brand.trim();
    final m = model.trim();
    if (b.isEmpty && m.isEmpty) return 'Android 设备';
    if (m.toLowerCase().startsWith(b.toLowerCase())) return m;
    return '$b $m'.trim();
  }

  Map<String, String> toJson() => {
        'brand': brand,
        'manufacturer': manufacturer,
        'model': model,
        'device': device,
        'product': product,
        'androidVer': androidVer,
        'androidId': androidId,
        'mac': mac,
        'appVersion': appVersion,
      };
}

class DeviceInfoService {
  static const _ch = MethodChannel('com.meshdesk.app/device_info');
  static ClientDeviceMeta? _cached;

  static Future<ClientDeviceMeta> getMeta() async {
    if (_cached != null) return _cached!;
    try {
      final raw = await _ch.invokeMapMethod<String, dynamic>('getDeviceInfo');
      if (raw != null) {
        _cached = ClientDeviceMeta(
          brand: (raw['brand'] ?? '').toString(),
          manufacturer: (raw['manufacturer'] ?? '').toString(),
          model: (raw['model'] ?? '').toString(),
          device: (raw['device'] ?? '').toString(),
          product: (raw['product'] ?? '').toString(),
          androidVer: (raw['androidVer'] ?? '').toString(),
          androidId: (raw['androidId'] ?? '').toString(),
          mac: (raw['mac'] ?? '').toString(),
        );
        return _cached!;
      }
    } catch (_) {}
    _cached = const ClientDeviceMeta();
    return _cached!;
  }
}
