import 'dart:convert';

import '../l10n/app_strings.dart';
import '../models/bridge_models.dart';
import '../models/remote_device.dart';
import '../widgets/session_row_tile.dart' show providerShortLabel;
import 'workspace_identity.dart';
import 'workspace_prefs.dart';

enum WorkspaceView { recent, projects, running }

enum ProjectSort { desktop, recent, name }

enum ProjectGrouping { agent, project, source }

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
  Object get id => (pairingKey(host), session.id, session.sendTarget.scope);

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

typedef ProjectLocation = (String, String, String);

ProjectLocation _location(CatalogRow row) {
  final s = row.session;
  return (
    pairingKey(row.host),
    s.workdir,
    isProjectDirectory(s.workdir) ? '' : jsonEncode([s.providerId, s.originForm, s.id]),
  );
}

/// A folder is a presentation group. Its rows always retain their original
/// hosted session. A command must select an explicit source within the folder.
class CatalogProject {
  CatalogProject(this.location, this.host, this.name);
  final ProjectLocation location;
  final RemoteDevice host;
  String get dir => location.$2;
  bool get resolved => location.$3.isEmpty;
  final String name;
  final rows = <CatalogRow>[];
  final bySource = <WorkspaceScope, List<CatalogRow>>{};
  final pinnedSources = <WorkspaceScope, String>{};
  late DateTime latest;
  int? order;
  bool showPath = false;

  bool get pinned => pinnedSources.isNotEmpty;
  bool get ungrouped =>
      !resolved && (name.isEmpty || const {'未分组', '默认工作区', 'ungrouped'}.contains(name.toLowerCase()));

  String pinFor(WorkspaceScope source) =>
      'project-v2-${workspaceKey([location.$1, dir, source.provider, source.origin])}';
  String get pinId => pinFor(bySource.keys.single);

  void add(CatalogRow row) {
    if (rows.isEmpty || row.session.updatedAt.isAfter(latest)) latest = row.session.updatedAt;
    if (_order(row.session.projectOrder, order) < 0) order = row.session.projectOrder;
    rows.add(row);
    bySource.putIfAbsent(row.scope, () => []).add(row);
  }

  void include(CatalogProject source) {
    for (final row in source.rows) {
      add(row);
    }
    if (_order(source.order, order) < 0) order = source.order;
    showPath |= source.showPath;
    pinnedSources.addAll(source.pinnedSources);
  }

  /// Re-evaluate against the live concrete rows again after each modal.
  List<WorkspaceScope> createTargets(List<AgentProviderInfo> providers) {
    if (!resolved) return const [];
    final targets = <WorkspaceScope>{};
    for (final entry in bySource.entries) {
      if (!entry.value.every((r) => canCreateFromSession(r.session))) continue;
      final source = entry.key;
      final agent = providers.where((p) => p.id == source.provider && p.available).firstOrNull;
      if (agent == null) continue;
      if (source.origin.isNotEmpty) {
        if (agent.supports(source.origin)) targets.add(source);
      } else {
        // No history for a particular runtime. A modern host advertises its
        // choices explicitly. A legacy host must keep its own default.
        if (agent.hasCli == true) targets.add((provider: agent.id, origin: 'cli'));
        if (agent.hasDesktop == true) targets.add((provider: agent.id, origin: 'desktop'));
        if (agent.hasCli == null && agent.hasDesktop == null) targets.add(source);
      }
    }
    return targets.where((s) => bySource[s]?.every((r) => r.session.canCreateHere) ?? true).toList();
  }

  bool allowsCreation(
    WorkspaceScope target, {
    required List<AgentProviderInfo> providers,
    required List<AgentSession> sessions,
    required List<BridgeProject>? projects,
  }) {
    if (!createTargets(providers).contains(target)) return false;
    final records = bySource[target] ?? bySource[(provider: target.provider, origin: '')];
    if (records == null) return false;
    if (projects?.any((p) => p.dir == dir && !p.canCreate) == true) return false;
    final current = sessions.where(
      (s) =>
          s.providerId == target.provider &&
          s.workdir == dir &&
          (s.origin == target.origin || s.origin == records.first.scope.origin),
    );
    final original = {for (final row in records) (row.session.id, row.session.sendTarget.scope)};
    return current.every(canCreateFromSession) &&
        current.any((s) => original.contains((s.id, s.sendTarget.scope)));
  }

  final _keys = <ProjectGrouping, String>{};
  String expansionKey(ProjectGrouping grouping) => _keys.putIfAbsent(
    grouping,
    () => workspaceKey([
      grouping.name,
      location.$1,
      dir,
      location.$3,
      if (grouping != ProjectGrouping.project) bySource.keys.first.provider,
      if (grouping == ProjectGrouping.source) bySource.keys.single.origin,
    ]),
  );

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
    final path = a.dir.compareTo(b.dir);
    if (path != 0) return path;
    final binding = a.location.$1.compareTo(b.location.$1);
    return binding != 0 ? binding : a.location.$3.compareTo(b.location.$3);
  }
}

class CatalogSection {
  CatalogSection(this.scope, this.projects);
  final WorkspaceScope scope;
  final List<CatalogProject> projects;
}

/// Build once per catalog revision. Keep the source tree as the authority for
/// sorting, targeted actions and totals. Build the other trees only on demand.
class WorkspaceCatalog {
  WorkspaceCatalog(List<CatalogRow> rows, {this.sort = ProjectSort.desktop}) {
    recent = [...rows]..sort(CatalogRow.byTime);
    final grouped = <WorkspaceScope, Map<ProjectLocation, CatalogProject>>{};
    final desktopOrders = <(ProjectLocation, String), Set<int>>{};
    final names = <(String, String), Set<ProjectLocation>>{};
    for (final r in rows) {
      final s = r.session;
      final scope = r.scope;
      final location = _location(r);
      final name = s.displayProjectName;
      final project = grouped
          .putIfAbsent(scope, () => {})
          .putIfAbsent(location, () => CatalogProject(location, r.host, name));
      project.add(r);
      if (scope.origin == 'desktop' && project.resolved && s.projectOrder != null) {
        desktopOrders.putIfAbsent((location, s.providerId), () => {}).add(s.projectOrder!);
      }
      names.putIfAbsent((location.$1, name), () => {}).add(location);
    }
    final scopes = grouped.keys.toList()
      ..sort((a, b) {
        final provider = a.provider.compareTo(b.provider);
        if (provider != 0) return provider;
        const order = ['cli', 'desktop', ''];
        return order.indexOf(a.origin).compareTo(order.indexOf(b.origin));
      });
    final locations = <ProjectLocation>{};
    for (final scope in scopes) {
      final projects = grouped[scope]!.values.toList();
      for (final p in projects) {
        locations.add(p.location);
        if (scope.origin == 'cli' && p.order == null) {
          final source = desktopOrders[(p.location, scope.provider)];
          if (source?.length == 1) p.order = source!.single;
        }
        final prefs = p.rows.first.item.prefs;
        p.showPath = names[(p.location.$1, p.name)]!.length > 1;
        for (final row in p.rows) {
          row.projectLabel = p.showPath && p.dir.isNotEmpty ? p.dir : null;
        }
        if (p.resolved) {
          final pin = [
            p.pinId,
            if (prefs.ownsLegacyPins(p.host)) ...[
              jsonEncode([scope.provider, scope.origin, p.dir]),
              p.dir,
              if (!p.showPath) p.name,
            ],
          ].where(prefs.isProjectPinned).firstOrNull;
          if (pin != null) p.pinnedSources[scope] = pin;
        }
        p.rows.sort(sort == ProjectSort.desktop ? CatalogRow.byThread : CatalogRow.byTime);
      }
      _sortProjects(projects);
      sections.add(CatalogSection(scope, projects));
    }
    projectCount = locations.length;
  }

  final ProjectSort sort;
  late final int projectCount;
  late final List<CatalogRow> recent;
  final sections = <CatalogSection>[];

  bool get multipleProviders =>
      sections.isNotEmpty && sections.first.scope.provider != sections.last.scope.provider;

  void _sortProjects(List<CatalogProject> projects) =>
      projects.sort((a, b) => CatalogProject.compare(a, b, sort));

  List<CatalogProject> _merge(Iterable<CatalogSection> sources) {
    final groups = <ProjectLocation, CatalogProject>{};
    for (final source in sources) {
      for (final p in source.projects) {
        groups.putIfAbsent(p.location, () => CatalogProject(p.location, p.host, p.name)).include(p);
      }
    }
    final folders = groups.values.toList();
    for (final p in folders) {
      // Thread positions are local to a runtime. Keep desktop order within
      // each run of rows and sort across runtimes by time for other modes.
      if (sort != ProjectSort.desktop) p.rows.sort(CatalogRow.byTime);
    }
    _sortProjects(folders);
    return folders;
  }

  late final _byAgent = <String, List<CatalogProject>>{
    for (final provider in sections.map((s) => s.scope.provider).toSet())
      provider: _merge(sections.where((s) => s.scope.provider == provider)),
  };
  late final _byProject = _merge(sections);

  List<Object> visible({
    required WorkspaceView view,
    required WorkspaceScope? scope,
    required String query,
    required Map<Object, bool> expanded,
    ProjectGrouping grouping = ProjectGrouping.source,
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
    final state = q.isEmpty ? expanded : searchExpansion;
    void append(List<CatalogProject> projects, {String? provider, String? origin}) {
      final heading = provider == null ? null : CatalogHeading(provider, origin);
      final show = heading == null || (state[heading.id] ?? true);
      var count = 0;
      for (final project in projects) {
        final matches = q.isEmpty ? project.rows : project.rows.where(match).toList();
        if (matches.isEmpty) continue;
        final first = count == 0;
        if (first && heading != null) result.add(heading);
        count += matches.length;
        if (!show) continue;
        final id = project.expansionKey(grouping);
        final open = state[id] ?? (q.isNotEmpty || (initiallyExpandFirst && first));
        result.add(ProjectHeader(project, id, matches.length, open));
        if (!open) continue;
        if (grouping == ProjectGrouping.project) {
          for (final source in project.bySource.entries) {
            final rows = q.isEmpty ? source.value : source.value.where(match).toList();
            if (rows.isEmpty) continue;
            result.add(ProjectSourceLabel(source.key, rows.length));
            result.addAll(rows);
          }
        } else {
          result.addAll(matches);
        }
      }
      heading?.count = count;
    }

    if (scope != null) {
      for (final section in sections) {
        if (scope == section.scope) append(section.projects);
      }
    } else {
      switch (grouping) {
        case ProjectGrouping.source:
          for (final s in sections) {
            append(s.projects, provider: s.scope.provider, origin: s.scope.origin);
          }
        case ProjectGrouping.agent:
          for (final e in _byAgent.entries) {
            append(e.value, provider: e.key);
          }
        case ProjectGrouping.project:
          append(_byProject);
      }
    }
    return result;
  }
}

class CatalogHeading {
  CatalogHeading(this.provider, this.origin);
  final String provider;
  final String? origin;
  int count = 0;
  late final String id = jsonEncode(['heading', provider, origin]);
}

class ProjectHeader {
  ProjectHeader(this.project, this.id, this.matches, this.expanded);
  final CatalogProject project;
  final String id;
  final int matches;
  final bool expanded;
}

class ProjectSourceLabel {
  const ProjectSourceLabel(this.scope, this.count);
  final WorkspaceScope scope;
  final int count;
}
