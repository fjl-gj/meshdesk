import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/remote_device.dart';
import 'link_parser.dart';
import 'session_summary_cache.dart';
import 'workspace_prefs.dart';

class DeviceRepository extends ChangeNotifier {
  static const _devicesKey = 'meshdesk_devices_v1';
  static const _themeKey = 'meshdesk_theme_v1';

  final List<RemoteDevice> _devices = [];
  ThemeMode _themeMode = ThemeMode.dark;
  final ValueNotifier<ThemeMode> themeModeNotifier = ValueNotifier<ThemeMode>(ThemeMode.dark);
  bool _loaded = false;

  List<RemoteDevice> get devices => List.unmodifiable(_sortedDevices());

  // Short public identifiers distinguish equal names in approvals and alerts.
  // Never write a display suffix back to the local name or encrypted backup.
  List<RemoteDevice> get displayDevices {
    final rows = devices;
    final counts = <String, int>{};
    for (final d in rows.where((d) => d.hasE2ee)) {
      counts.update(d.name, (n) => n + 1, ifAbsent: () => 1);
    }
    return rows.map((d) {
      if (!d.hasE2ee || counts[d.name] == 1) return d;
      final tag = shortHostId(d.instanceId ?? d.id);
      return d.copyWith(name: '${d.name} · $tag');
    }).toList(growable: false);
  }

  static String shortHostId(String id) => id.length <= 6 ? id : id.substring(id.length - 6);
  ThemeMode get themeMode => _themeMode;
  bool get isLoaded => _loaded;

  int skippedDevices = 0;

  String _uniqueId(String id) {
    var value = id;
    var suffix = 0;
    while (_devices.any((d) => d.id == value)) {
      value = '${id}_${++suffix}';
    }
    return value;
  }

  Future<void> load() async {
    skippedDevices = 0;
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.get(_devicesKey);
    if (raw is String && raw.isNotEmpty) {
      _devices.clear();
      try {
        final rows = jsonDecode(raw) as List;
        for (final row in rows) {
          try {
            final device = RemoteDevice.fromJson(row as Map<String, dynamic>);
            if (device.id.trim().isEmpty || device.endpoint.trim().isEmpty) {
              throw const FormatException();
            }
            final duplicate = _devices.indexWhere((d) => d.id == device.id);
            if (duplicate >= 0) {
              // Earlier releases could restore a stale pairing with the same ID.
              // Keep both records accessible until the user chooses one.
              _devices[duplicate] = _devices[duplicate].copyWith(legacyDrafts: false);
              _devices.add(RemoteDevice.fromJson({
                ...row, 'id': _uniqueId(device.id), 'legacyDrafts': false,
              }));
            } else {
              _devices.add(device.hasE2ee && !row.containsKey('legacyDrafts')
                  ? device.copyWith(legacyDrafts: true)
                  : device);
            }
          } catch (_) {
            skippedDevices++;
          }
        }
      } catch (_) {
        skippedDevices++;
      }
      if (skippedDevices > 0 && !prefs.containsKey('${_devicesKey}_recovery')) {
        await prefs.setString('${_devicesKey}_recovery', raw);
      }
    }

    final themeRaw = prefs.get(_themeKey);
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
    // A desktop keeps its identity across LAN/relay changes. Different PCs
    // can also have the same private IP on different networks.
    final byId = parsed.instanceId == null
        ? -1
        : _devices.indexWhere((d) => d.mode == parsed.mode && d.instanceId == parsed.instanceId);
    final existingIdx = byId >= 0 ? byId : _devices.indexWhere(
      (d) => d.mode == parsed.mode && d.endpoint == parsed.endpoint &&
          (parsed.mode != ConnectionMode.directBridge ||
              (d.instanceId == null && (!d.hasE2ee || parsed.instanceId == null))),
    );

    final resolvedName = (customName != null && customName.trim().isNotEmpty)
        ? customName.trim()
        : parsed.suggestedName;

    if (existingIdx >= 0) {
      final previous = _devices[existingIdx];
      final replaced = (clientDeviceId != null && clientDeviceId != previous.clientDeviceId) ||
          (sharedKey != null && sharedKey != previous.sharedKey);
      if (replaced) await WorkspacePrefs.instance.retainLegacyPinOwner(previous);
      // The old position may now belong to another host. A connection status
      // update is harmless, but never overwrite a removal or a newer pairing.
      final index = _devices.indexWhere((d) => d.id == previous.id &&
          d.clientDeviceId == previous.clientDeviceId && d.sharedKey == previous.sharedKey);
      if (index < 0) throw StateError('配对已变更，请重新选择主机');
      final current = _devices[index];
      final updated = current.copyWith(
        name: customName != null && customName.trim().isNotEmpty ? resolvedName : current.name,
        endpoint: parsed.endpoint,
        token: parsed.token ?? current.token,
        clientDeviceId: clientDeviceId ?? current.clientDeviceId,
        sharedKey: sharedKey ?? current.sharedKey,
        instanceId: parsed.instanceId,
        conversationId: parsed.conversationId,
        note: note ?? current.note,
      );
      _devices[index] = updated;
      await _persist();
      if (replaced) {
        await SessionSummaryCache.forgetTurns(updated.id, previousClient: previous.clientDeviceId);
        await SessionSummaryCache.forgetCatalog(updated.id, previousClient: previous.clientDeviceId);
      }
      notifyListeners();
      return updated;
    }

    final device = RemoteDevice(
      id: _uniqueId(DateTime.now().microsecondsSinceEpoch.toString()),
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

  Future<void> rememberHostId(RemoteDevice device, String hostId) async {
    if (hostId.isEmpty || !device.hasE2ee || device.instanceId != null) return;
    final i = _devices.indexWhere((d) => d.id == device.id && d.sharedKey == device.sharedKey &&
        d.instanceId == null && d.mode == ConnectionMode.directBridge);
    if (i < 0) return;
    _devices[i] = _devices[i].copyWith(instanceId: hostId);
    await _persist();
    notifyListeners();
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
    _devices[idx] = _devices[idx].copyWith(name: newName.trim(), note: note?.trim());
    await _persist();
    notifyListeners();
  }

  Future<void> remove(String id) async {
    _devices.removeWhere((d) => d.id == id);
    await _persist();
    notifyListeners();
    await SessionSummaryCache.forgetTurns(id);
    await SessionSummaryCache.forgetCatalog(id);
  }

  List<Map<String, dynamic>> exportVaultHosts() {
    return _devices
        .where((d) => d.mode == ConnectionMode.directBridge && d.hasE2ee)
        .map(
          (d) => {
            'id': d.id,
            'name': d.name,
            'baseUrl': d.endpoint,
            'deviceId': d.clientDeviceId,
            'sharedKey': d.sharedKey,
            if (d.instanceId != null) 'instanceId': d.instanceId,
            if (d.note != null) 'note': d.note,
            'pinned': d.pinned,
            if (d.lastConnectedAt != null)
              'lastConnectedAt': d.lastConnectedAt!.toUtc().toIso8601String(),
          },
        )
        .toList();
  }

  Future<int> mergeVaultHosts(List<Map<String, dynamic>> remoteHosts) async {
    var count = 0;
    for (final row in remoteHosts) {
      String field(String k) => row[k] is String ? (row[k] as String).trim() : '';
      final url = field('baseUrl');
      final key = field('sharedKey');
      final pairing = field('deviceId');
      final id = field('id');
      final instance = field('instanceId');
      if (url.isEmpty || key.isEmpty || pairing.isEmpty) continue;
      final idx = _devices.indexWhere(
        (d) =>
            d.mode == ConnectionMode.directBridge &&
            ((instance.isNotEmpty && instance == d.instanceId) ||
                (d.endpoint == url && (d.clientDeviceId == pairing || d.id == id)) ||
                (d.clientDeviceId == pairing && d.id == id)),
      );
      final name = field('name');
      final last = DateTime.tryParse(field('lastConnectedAt'));
      final pinned = row['pinned'] is bool ? row['pinned'] as bool : null;
      if (idx >= 0) {
        final local = _devices[idx];
        // A backup must never silently undo a new pairing or rotate its key.
        if (local.clientDeviceId != pairing || local.sharedKey != key) continue;
        _devices[idx] = local.copyWith(
          name: name.isEmpty ? null : name,
          note: row['note'] is String ? field('note') : null,
          pinned: pinned,
          lastConnectedAt:
              last != null &&
                  (local.lastConnectedAt == null || last.isAfter(local.lastConnectedAt!))
              ? last
              : null,
        );
      } else {
        _devices.add(
          RemoteDevice(
            id: _uniqueId(id.isEmpty ? 'vault_${DateTime.now().microsecondsSinceEpoch}' : id),
            name: name.isEmpty ? 'MeshDesk 主机' : name,
            mode: ConnectionMode.directBridge,
            endpoint: url,
            clientDeviceId: pairing,
            sharedKey: key,
            instanceId: instance.isEmpty ? null : instance,
            note: row['note'] is String ? field('note') : null,
            pinned: pinned ?? false,
            lastConnectedAt: last,
            createdAt: DateTime.now(),
          ),
        );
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
    if (!await prefs.setString(_devicesKey, encoded)) throw Exception('主机列表保存失败');
  }
}
