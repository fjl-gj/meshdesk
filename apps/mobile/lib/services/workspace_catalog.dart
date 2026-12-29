import 'dart:convert';

import '../l10n/app_strings.dart';
import '../models/bridge_models.dart';
import '../models/remote_device.dart';
import '../widgets/session_row_tile.dart' show providerShortLabel;
import 'workspace_prefs.dart';

enum WorkspaceView { recent, projects, running }

enum ProjectSort { desktop, recent, name }

typedef WorkspaceScope = ({String provider, String origin});

String originName(String form) => switch (form) {
  'cli' => 'CLI',
  'desktop' => S.t('桌面端', 'Desktop'),
  _ => S.t('来源未知', 'Unknown'),
};

String scopeLabel(WorkspaceScope scope) =>
    '${providerShortLabel(scope.provider)} · ${originName(scope.origin)}';

/// The remote origin is useful for comparing clones. Never use it instead
/// of a host and concrete directory when creating or addressing a session.
class HostedSession {
  const HostedSession(this.host, this.session);
  final RemoteDevice host;
  final AgentSession session;

  WorkspaceScope get scope => (provider: session.providerId, origin: session.origin);
  Object get project => session.projectKey.isNotEmpty
      ? session.projectKey
      : (host.id, session.workdir.isEmpty ? session.projectName : session.workdir);
  HostWorkspacePrefs get prefs => WorkspacePrefs.instance.forDevice(host.id);
  bool matches(String query) => query.isEmpty || searchText.contains(query);
  String get searchText => [
    host.name,
    session.projectName,
    session.workdir,
    session.title,
    session.model,
    session.providerId,
    providerShortLabel(session.providerId),
    session.origin,
    originName(session.origin),
    if (session.origin == 'desktop') 'dsk desktop 桌面',
  ].join('\n').toLowerCase();
}

class CatalogRow {
  CatalogRow(this.item, {required this.pinned, required this.watched, required this.running})
    : searchText = item.searchText;
  final HostedSession item;
  final bool pinned;
  final bool watched;
  final bool running;
  final String searchText;
  String? projectLabel;
  WorkspaceScope get scope => item.scope;
  AgentSession get session => item.session;
  RemoteDevice get host => item.host;
  Object get id => (host.id, host.clientDeviceId, session.id);

  static int byTime(CatalogRow a, CatalogRow b) {
    if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
    final time = b.session.updatedAt.compareTo(a.session.updatedAt);
    if (time != 0) return time;
    final host = a.host.id.compareTo(b.host.id);
    return host == 0 ? a.session.id.compareTo(b.session.id) : host;
  }

  static int byThread(CatalogRow a, CatalogRow b) {
    if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
    final order = _order(a.session.threadOrder, b.session.threadOrder);
    return order != 0 ? order : byTime(a, b);
  }
}

int _order(int? a, int? b) => a == b
    ? 0
    : a == null
    ? 1
    : b == null
    ? -1
    : a.compareTo(b);

class CatalogProject {
  CatalogProject(this.host, this.scope, this.dir, this.name);
  final RemoteDevice host;
  final WorkspaceScope scope;
  final String dir;
  final String name;
  final rows = <CatalogRow>[];
  late DateTime latest;
  int? order;
  bool pinned = false;
  bool showPath = false;
  bool get ungrouped =>
      dir.isEmpty && (name.isEmpty || const {'未分组', '默认工作区', 'ungrouped'}.contains(name.toLowerCase()));
  bool get canCreate => dir.isNotEmpty && rows.every((r) => r.session.canCreateHere);
  String get pinId => jsonEncode([scope.provider, scope.origin, dir, if (dir.isEmpty) name]);
  Object get id => (host.id, host.clientDeviceId, scope, dir, dir.isEmpty ? name : '');

  void add(CatalogRow row) {
    if (rows.isEmpty || row.session.updatedAt.isAfter(latest)) latest = row.session.updatedAt;
    if (_order(row.session.projectOrder, order) < 0) order = row.session.projectOrder;
    rows.add(row);
  }

  static int compare(CatalogProject a, CatalogProject b, ProjectSort sort) {
    // Native positions are local to each PC. Keep hosts together in the
    // project tree even when two providers both report project zero.
    if (a.host.id != b.host.id) {
      final host = a.host.name.compareTo(b.host.name);
      return host != 0 ? host : a.host.id.compareTo(b.host.id);
    }
    if (a.ungrouped != b.ungrouped) return a.ungrouped ? 1 : -1;
    if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
    if (sort == ProjectSort.desktop) {
      final index = _order(a.order, b.order);
      if (index != 0) return index;
    }
    if (sort != ProjectSort.name) {
      final date = b.latest.compareTo(a.latest);
      if (date != 0) return date;
    }
    final name = a.name.toLowerCase().compareTo(b.name.toLowerCase());
    if (name != 0) return name;
    return a.dir.compareTo(b.dir);
  }
}

class CatalogSection {
  CatalogSection(this.scope, this.projects);
  final WorkspaceScope scope;
  final List<CatalogProject> projects;
}

/// Build once per directory revision. Search filters these ordered objects
/// without renaming groups, changing their order, or mutating expansion state.
class WorkspaceCatalog {
  WorkspaceCatalog(List<CatalogRow> rows, {this.sort = ProjectSort.desktop}) {
    recent = [...rows]..sort(CatalogRow.byTime);
    final grouped = <WorkspaceScope, Map<Object, CatalogProject>>{};
    final desktopOrders = <(String, String, String), Set<int>>{};
    final names = <(String, String), Set<String>>{};
    for (final r in rows) {
      final s = r.session;
      final scope = r.scope;
      final dir = s.workdir;
      final name = s.displayProjectName;
      final group = grouped.putIfAbsent(scope, () => {});
      final project = group.putIfAbsent((
        r.host.id,
        dir,
        dir.isEmpty ? name : '',
      ), () => CatalogProject(r.host, scope, dir, name));
      project.add(r);
      if (scope.origin == 'desktop' && dir.isNotEmpty && s.projectOrder != null) {
        desktopOrders.putIfAbsent((r.host.id, s.providerId, dir), () => {}).add(s.projectOrder!);
      }
      names.putIfAbsent((r.host.id, name), () => {}).add(dir);
    }
    final scopes = grouped.keys.toList()
      ..sort((a, b) {
        final provider = a.provider.compareTo(b.provider);
        if (provider != 0) return provider;
        const order = ['cli', 'desktop', ''];
        return order.indexOf(a.origin).compareTo(order.indexOf(b.origin));
      });
    for (final scope in scopes) {
      final projects = grouped[scope]!.values.toList();
      for (final p in projects) {
        if (scope.origin == 'cli' && p.order == null) {
          final source = desktopOrders[(p.host.id, scope.provider, p.dir)];
          if (source?.length == 1) p.order = source!.single;
        }
        final prefs = p.rows.first.item.prefs;
        p.showPath = names[(p.host.id, p.name)]!.length > 1;
        for (final row in p.rows) {
          row.projectLabel = p.showPath && p.dir.isNotEmpty ? p.dir : null;
        }
        p.pinned =
            prefs.isProjectPinned(p.pinId) ||
            (!p.showPath && prefs.isProjectPinned(p.name)) ||
            (p.dir.isNotEmpty && prefs.isProjectPinned(p.dir));
        p.rows.sort(sort == ProjectSort.desktop ? CatalogRow.byThread : CatalogRow.byTime);
      }
      projects.sort((a, b) => CatalogProject.compare(a, b, sort));
      sections.add(CatalogSection(scope, projects));
    }
  }

  final ProjectSort sort;
  late final List<CatalogRow> recent;
  final sections = <CatalogSection>[];

  // Sections are ordered by provider, then by origin within each provider.
  bool get multipleProviders =>
      sections.isNotEmpty && sections.first.scope.provider != sections.last.scope.provider;
}

class ProjectHeader {
  ProjectHeader(this.project, this.matches, this.expanded);
  final CatalogProject project;
  final int matches;
  final bool expanded;
}

extension CatalogProjection on WorkspaceCatalog {
  List<Object> visible({
    required WorkspaceView view,
    required WorkspaceScope? scope,
    required String query,
    required Map<Object, bool> expanded,
    Map<Object, bool> searchExpansion = const {},
    bool initiallyExpandFirst = true,
  }) {
    final q = query.trim().toLowerCase();
    bool match(CatalogRow row) => q.isEmpty || row.searchText.contains(q);
    if (view != WorkspaceView.projects) {
      return [
        for (final row in recent)
          if ((scope == null || scope == row.scope) &&
              (view != WorkspaceView.running || row.running) &&
              match(row))
            row,
      ];
    }
    final result = <Object>[];
    for (final section in sections) {
      if (scope != null && scope != section.scope) continue;
      var first = true;
      for (final project in section.projects) {
        final matches = q.isEmpty ? project.rows : project.rows.where(match).toList();
        if (matches.isEmpty) continue;
        if (first && scope == null) {
          result.add(section);
          if ((q.isEmpty ? expanded : searchExpansion)[section.scope] == false) break;
        }
        final open = q.isEmpty
            ? expanded.putIfAbsent(project.id, () => initiallyExpandFirst && first)
            : searchExpansion[project.id] ?? true;
        result.add(ProjectHeader(project, matches.length, open));
        if (open) result.addAll(matches);
        first = false;
      }
    }
    return result;
  }
}
