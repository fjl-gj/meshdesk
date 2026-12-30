import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/remote_device.dart';
import 'workspace_catalog.dart';
import 'workspace_identity.dart';

/// The grouping and sort are user choices. A source filter and browsing
/// history only make sense for the same set of paired computers.
class ProjectViewPreferences {
  ProjectViewPreferences(this._prefs, this.workspace);

  static const _group = 'workspace_grouping_v1';
  static const _sort = 'workspace_sort';
  static final revision = ValueNotifier<int>(0);
  final SharedPreferences _prefs;
  final String workspace;

  static String workspaceFor(List<RemoteDevice> hosts) =>
      workspaceKey(hosts.map(pairingKey).toList()..sort());

  // Stamp this before a new user's first pairing, even if they skip Projects.
  static Future<SharedPreferences> initialize() async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.get(_group) == null) {
      final returning =
          prefs.containsKey(_sort) ||
          prefs.containsKey('meshdesk_devices_v1') ||
          prefs.containsKey('meshdesk_theme_v1') ||
          prefs.getKeys().any((k) => k.startsWith('meshdesk_sessions_'));
      await prefs.setString(_group, (returning ? ProjectGrouping.source : ProjectGrouping.agent).name);
    }
    return prefs;
  }

  ProjectGrouping get grouping =>
      ProjectGrouping.values.where((g) => g.name == _prefs.get(_group)).firstOrNull ??
      ProjectGrouping.agent;
  ProjectSort get sort =>
      ProjectSort.values.where((s) => s.name == _prefs.get(_sort)).firstOrNull ?? ProjectSort.desktop;

  String get _filter => 'workspace_filter_$workspace';
  WorkspaceScope? get scope {
    final v = _prefs.get(_filter);
    if (v is! List || v.length != 2 || v[0] is! String || v[1] is! String) return null;
    final provider = v[0] as String;
    final origin = v[1] as String;
    if (provider.isEmpty || !const {'cli', 'desktop', ''}.contains(origin)) return null;
    return (provider: provider, origin: origin);
  }

  Future<void> select({
    required ProjectGrouping grouping,
    required ProjectSort sort,
    required WorkspaceScope? scope,
  }) async {
    final writes = [
      if (this.grouping != grouping) _prefs.setString(_group, grouping.name),
      if (this.sort != sort) _prefs.setString(_sort, sort.name),
      if (this.scope != scope)
        if (scope == null)
          _prefs.remove(_filter)
        else
          _prefs.setStringList(_filter, [scope.provider, scope.origin]),
    ];
    // SharedPreferences updates the in-memory cache synchronously. Other
    // mounted host pages must see the selection before their next frame.
    if (writes.isNotEmpty) revision.value++;
    await Future.wait(writes);
  }

  final _history = <ProjectGrouping, ProjectHistory>{};
  ProjectHistory history(ProjectGrouping grouping) => _history.putIfAbsent(
    grouping,
    () => ProjectHistory(_prefs, 'workspace_tree_${workspace}_${grouping.name}'),
  );
}

class ProjectHistory {
  ProjectHistory(this._prefs, this._key) {
    final data = _prefs.get(_key);
    if (data is! String) return;
    try {
      final fields = jsonDecode(data);
      if (fields is! Map) return;
      final nodes = fields['expanded'];
      if (nodes is Map) {
        for (final e in nodes.entries) {
          if (e.value is bool) expanded[e.key] = e.value;
        }
      }
      final positions = fields['positions'];
      if (positions is Map) {
        for (final e in positions.entries) {
          final n = e.value;
          if (n is num && n.isFinite && n >= 0) _positions[e.key] = n.toDouble();
        }
      }
    } on FormatException {
      // A damaged browsing position must never prevent opening the workspace.
    }
  }

  final SharedPreferences _prefs;
  final String _key;
  final expanded = <String, bool>{};
  final _positions = <String, double>{};

  String _filter(WorkspaceScope? scope) =>
      scope == null ? 'all' : jsonEncode([scope.provider, scope.origin]);

  double offset(WorkspaceScope? scope) => _positions[_filter(scope)] ?? 0;

  Future<void> rememberOffset(WorkspaceScope? scope, double offset) async {
    if (!offset.isFinite || offset < 0 || offset == this.offset(scope)) return;
    _positions[_filter(scope)] = offset;
    await _save();
  }

  Future<void> toggle(String id, bool open) async {
    expanded.remove(id);
    expanded[id] = open;
    if (expanded.length > 1024) expanded.remove(expanded.keys.first);
    await _save();
  }

  Future<void> _save() =>
      _prefs.setString(_key, jsonEncode({'expanded': expanded, 'positions': _positions}));
}
