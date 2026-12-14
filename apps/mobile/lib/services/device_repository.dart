import 'dart:convert';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/remote_device.dart';
import 'link_parser.dart';

class DeviceRepository extends ChangeNotifier {
  static const _devicesKey = 'meshdesk_devices_v1';
  static const _themeKey = 'meshdesk_theme_v1';

  final List<RemoteDevice> _devices = [];
  ThemeMode _themeMode = ThemeMode.dark;
  final ValueNotifier<ThemeMode> themeModeNotifier =
      ValueNotifier<ThemeMode>(ThemeMode.dark);
  bool _loaded = false;

  List<RemoteDevice> get devices => List.unmodifiable(_sortedDevices());
  ThemeMode get themeMode => _themeMode;
  bool get isLoaded => _loaded;

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_devicesKey);
    if (raw != null && raw.isNotEmpty) {
      final list = jsonDecode(raw) as List<dynamic>;
      _devices
        ..clear()
        ..addAll(list
            .whereType<Map<String, dynamic>>()
            .map(RemoteDevice.fromJson));
    }

    final themeRaw = prefs.getString(_themeKey);
    _themeMode = switch (themeRaw) {
      'light' => ThemeMode.light,
      'system' => ThemeMode.system,
      _ => ThemeMode.dark,
    };
    themeModeNotifier.value = _themeMode;

    _loaded = true;
    notifyListeners();
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    _themeMode = mode;
    themeModeNotifier.value = mode;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    final value = switch (mode) {
      ThemeMode.dark => 'dark',
      ThemeMode.light => 'light',
      ThemeMode.system => 'system',
    };
    await prefs.setString(_themeKey, value);
  }

  Future<RemoteDevice> addOrUpdateFromParsed(
    ParsedLink parsed, {
    String? customName,
    String? note,
    String? clientDeviceId,
    String? sharedKey,
  }) async {
    final existingIdx = _devices.indexWhere((d) =>
        d.mode == parsed.mode &&
        (d.endpoint == parsed.endpoint ||
            (parsed.instanceId != null && d.instanceId == parsed.instanceId)));

    final resolvedName = (customName != null && customName.trim().isNotEmpty)
        ? customName.trim()
        : parsed.suggestedName;

    if (existingIdx >= 0) {
      final updated = _devices[existingIdx].copyWith(
        name: customName != null && customName.trim().isNotEmpty
            ? resolvedName
            : _devices[existingIdx].name,
        endpoint: parsed.endpoint,
        token: parsed.token ?? _devices[existingIdx].token,
        clientDeviceId: clientDeviceId ?? _devices[existingIdx].clientDeviceId,
        sharedKey: sharedKey ?? _devices[existingIdx].sharedKey,
        conversationId: parsed.conversationId,
        note: note ?? _devices[existingIdx].note,
      );
      _devices[existingIdx] = updated;
      await _persist();
      notifyListeners();
      return updated;
    }

    final device = RemoteDevice(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      name: resolvedName,
      mode: parsed.mode,
      endpoint: parsed.endpoint,
      token: parsed.token,
      clientDeviceId: clientDeviceId,
      sharedKey: sharedKey,
      instanceId: parsed.instanceId,
      conversationId: parsed.conversationId,
      note: note,
      createdAt: DateTime.now(),
    );
    _devices.add(device);
    await _persist();
    notifyListeners();
    return device;
  }

  Future<void> markConnected(String id) async {
    final idx = _devices.indexWhere((d) => d.id == id);
    if (idx < 0) return;
    _devices[idx] = _devices[idx].copyWith(lastConnectedAt: DateTime.now());
    await _persist();
    notifyListeners();
  }

  Future<void> togglePin(String id) async {
    final idx = _devices.indexWhere((d) => d.id == id);
    if (idx < 0) return;
    _devices[idx] = _devices[idx].copyWith(pinned: !_devices[idx].pinned);
    await _persist();
    notifyListeners();
  }

  Future<void> rename(String id, String newName, {String? note}) async {
    final idx = _devices.indexWhere((d) => d.id == id);
    if (idx < 0) return;
    _devices[idx] = _devices[idx].copyWith(
      name: newName.trim(),
      note: note?.trim(),
    );
    await _persist();
    notifyListeners();
  }

  Future<void> remove(String id) async {
    _devices.removeWhere((d) => d.id == id);
    await _persist();
    notifyListeners();
  }

  List<Map<String, dynamic>> exportVaultHosts() {
    return _devices
        .where((d) => d.mode == ConnectionMode.directBridge && d.hasE2ee)
        .map((d) => {
              'id': d.id,
              'name': d.name,
              'baseUrl': d.endpoint,
              'deviceId': d.clientDeviceId,
              'sharedKey': d.sharedKey,
            })
        .toList();
  }

  Future<int> mergeVaultHosts(List<Map<String, dynamic>> remoteHosts) async {
    var count = 0;
    for (final r in remoteHosts) {
      final baseUrl = (r['baseUrl'] as String?)?.trim() ?? '';
      final sharedKey = (r['sharedKey'] as String?)?.trim() ?? '';
      final deviceId = (r['deviceId'] as String?)?.trim() ?? '';
      if (baseUrl.isEmpty || sharedKey.isEmpty || deviceId.isEmpty) continue;
      final name = ((r['name'] as String?)?.trim().isNotEmpty ?? false)
          ? (r['name'] as String).trim()
          : 'MeshDesk 主机';
      final idx = _devices.indexWhere((d) =>
          d.mode == ConnectionMode.directBridge &&
          (d.endpoint == baseUrl && d.clientDeviceId == deviceId));
      if (idx >= 0) {
        _devices[idx] = _devices[idx].copyWith(
          name: name,
          sharedKey: sharedKey,
        );
      } else {
        _devices.add(RemoteDevice(
          id: ((r['id'] as String?)?.trim().isNotEmpty ?? false)
              ? (r['id'] as String).trim()
              : 'vault_${DateTime.now().microsecondsSinceEpoch}_$count',
          name: name,
          mode: ConnectionMode.directBridge,
          endpoint: baseUrl,
          clientDeviceId: deviceId,
          sharedKey: sharedKey,
          createdAt: DateTime.now(),
        ));
      }
      count++;
    }
    if (count > 0) {
      await _persist();
      notifyListeners();
    }
    return count;
  }

  List<RemoteDevice> _sortedDevices() {
    final copy = List<RemoteDevice>.from(_devices);
    copy.sort((a, b) {
      if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
      final aTime = a.lastConnectedAt ?? a.createdAt;
      final bTime = b.lastConnectedAt ?? b.createdAt;
      return bTime.compareTo(aTime);
    });
    return copy;
  }

  Future<void> _persist() async {
    final prefs = await SharedPreferences.getInstance();
    final encoded = jsonEncode(_devices.map((d) => d.toJson()).toList());
    await prefs.setString(_devicesKey, encoded);
  }
}
