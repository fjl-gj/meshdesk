import 'dart:convert';

import '../l10n/app_strings.dart';
import 'mobile_image_prompt.dart';

class ModelOption {
  const ModelOption({
    required this.id,
    required this.name,
    this.reasoningLevels = const [],
    this.defaultReasoning = '',
  });
  final String id;
  final String name;
  final List<String> reasoningLevels;
  final String defaultReasoning;

  factory ModelOption.fromJson(Map<String, dynamic> j) {
    final rawLevels = (j['reasoningLevels'] as List<dynamic>?) ?? const [];
    return ModelOption(
      id: j['id'] as String? ?? '',
      name: j['name'] as String? ?? (j['id'] as String? ?? ''),
      reasoningLevels: rawLevels.whereType<String>().toList(),
      defaultReasoning: j['defaultReasoning'] as String? ?? '',
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        if (reasoningLevels.isNotEmpty) 'reasoningLevels': reasoningLevels,
        if (defaultReasoning.isNotEmpty) 'defaultReasoning': defaultReasoning,
      };
}

class AgentProviderInfo {
  const AgentProviderInfo({
    required this.id,
    required this.name,
    required this.available,
    this.version,
    this.description = '',
    this.models = const [],
    this.hasCli,
    this.hasDesktop,
    this.preferredRuntime = '',
  });

  final String id;
  final String name;
  final bool available;
  final String? version;
  final String description;
  final List<ModelOption> models;
  final bool? hasCli;
  final bool? hasDesktop;
  final String preferredRuntime;

  // Older hosts don't advertise individual runtimes. The host still makes
  // the final availability decision for an explicitly selected origin.
  bool supports(String? origin) => available && (
    origin == null || origin.isEmpty || (hasCli == null && hasDesktop == null) ||
    (origin == 'cli' && hasCli == true) || (origin == 'desktop' && hasDesktop == true)
  );

  factory AgentProviderInfo.fromJson(Map<String, dynamic> j) {
    final rawModels = (j['models'] as List<dynamic>?) ?? const [];
    return AgentProviderInfo(
      id: j['id'] as String? ?? '',
      name: j['name'] as String? ?? '',
      available: (j['available'] as bool?) ?? false,
      hasCli: j['hasCli'] as bool?,
      hasDesktop: j['hasDesktop'] as bool?,
      preferredRuntime: j['preferredRuntime'] as String? ?? '',
      version: j['version'] as String?,
      description: j['description'] as String? ?? '',
      models: rawModels
          .whereType<Map<String, dynamic>>()
          .map(ModelOption.fromJson)
          .toList(),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'available': available,
        if (hasCli != null) 'hasCli': hasCli,
        if (hasDesktop != null) 'hasDesktop': hasDesktop,
        if (preferredRuntime.isNotEmpty) 'preferredRuntime': preferredRuntime,
        if (version != null) 'version': version,
        if (description.isNotEmpty) 'description': description,
        'models': [for (final m in models) m.toJson()],
      };
}

class ArtifactItem {
  const ArtifactItem({
    required this.path,
    required this.name,
    required this.kind,
    required this.size,
    required this.updatedAt,
  });

  final String path;
  final String name;
  final String kind;
  final int size;
  final DateTime updatedAt;

  bool sameFile(ArtifactItem other) =>
      path == other.path && name == other.name && kind == other.kind &&
      size == other.size && updatedAt == other.updatedAt;

  factory ArtifactItem.fromJson(Map<String, dynamic> j) => ArtifactItem(
        path: j['path'] as String? ?? '',
        name: j['name'] as String? ?? '',
        kind: j['kind'] as String? ?? 'file',
        size: (j['size'] as num?)?.toInt() ?? 0,
        updatedAt: (DateTime.tryParse(j['updatedAt'] as String? ?? '') ??
                DateTime.now())
            .toLocal(),
      );

  String get sizeLabel {
    if (size < 1024) return '$size B';
    if (size < 1024 * 1024) return '${(size / 1024).toStringAsFixed(1)} KB';
    return '${(size / (1024 * 1024)).toStringAsFixed(2)} MB';
  }
}

class SavedToolStep {
  const SavedToolStep({
    required this.toolName,
    this.summary = '',
  });

  final String toolName;
  final String summary;

  factory SavedToolStep.fromJson(Map<String, dynamic> j) => SavedToolStep(
        toolName: j['toolName'] as String? ?? 'tool',
        summary: j['summary'] as String? ?? '',
      );

  Map<String, dynamic> toJson() => {
        'toolName': toolName,
        if (summary.isNotEmpty) 'summary': summary,
      };
}

class ChatMessage {
  const ChatMessage({
    required this.id,
    required this.role,
    required this.content,
    required this.createdAt,
    this.thought = '',
    this.toolSteps = const [],
    this.runId = '',
    this.outcome = '',
  });

  final String id;
  final String role;
  final String content;
  final DateTime createdAt;
  final String thought;
  final List<SavedToolStep> toolSteps;
  final String runId;
  final String outcome;

  // Native histories and older Studio versions have no per-turn receipt.
  // A session's latest run is never evidence for one of its older replies.
  static String readRunId(Object? raw) =>
      raw is String && raw.isNotEmpty && raw.length <= 128 && raw.trim() == raw &&
              !RegExp(r'[\x00-\x20\x7f]').hasMatch(raw)
          ? raw
          : '';

  ChatMessage withReceipt(String run, {String result = ''}) => ChatMessage(
    id: id,
    role: role,
    content: content,
    createdAt: createdAt,
    thought: thought,
    toolSteps: toolSteps,
    runId: run,
    outcome: result,
  );

  bool sameDetails(ChatMessage other) {
    if (id != other.id || role != other.role || content != other.content ||
        runId != other.runId || outcome != other.outcome ||
        thought != other.thought || toolSteps.length != other.toolSteps.length) {
      return false;
    }
    for (var i = 0; i < toolSteps.length; i++) {
      final a = toolSteps[i], b = other.toolSteps[i];
      if (a.toolName != b.toolName || a.summary != b.summary) return false;
    }
    return true;
  }

  factory ChatMessage.fromJson(Map<String, dynamic> j, {String? Function(String)? imageName}) {
    final rawSteps = (j['toolSteps'] as List<dynamic>?) ?? const [];
    final id = j['id'] as String? ?? '';
    final runId = id.trim().isNotEmpty && const {'user', 'assistant'}.contains(j['role'])
        ? readRunId(j['runId'])
        : '';
    final result = j['outcome'];
    return ChatMessage(
      id: id,
      runId: runId,
      outcome: runId.isNotEmpty && j['role'] == 'assistant' && result is String &&
              const {'succeeded', 'cancelled', 'failed', 'rejected'}.contains(result)
          ? result
          : '',
      role: j['role'] as String? ?? 'assistant',
      content: j['role'] == 'user'
          ? MobileImagePrompt.display(j['content'] as String? ?? '', nameFor: imageName)
          : j['content'] as String? ?? '',
      thought: j['thought'] as String? ?? '',
      toolSteps: rawSteps
          .whereType<Map<String, dynamic>>()
          .map(SavedToolStep.fromJson)
          .toList(),
      createdAt: (DateTime.tryParse(j['createdAt'] as String? ?? '') ??
              DateTime.now())
          .toLocal(),
    );
  }
}

class BridgeProject {
  const BridgeProject({required this.dir, required this.name, required this.access});
  final String dir;
  final String name;
  final String access;
  bool get canCreate => dir.trim().isNotEmpty && const {'chat', 'control'}.contains(access);

  factory BridgeProject.fromJson(Map<String, dynamic> j) => BridgeProject(
    dir: j['dir'] as String? ?? '',
    name: j['name'] as String? ?? '',
    access: j['access'] as String? ?? '',
  );
}

// An immutable snapshot, independent of message history and subsequent refreshes.
typedef SessionTarget = ({
  String providerId,
  String workdir,
  String originForm,
  String canonicalSessionId,
  String projectAccess,
});

extension SessionTargetFields on SessionTarget {
  (String, String, String, String) get scope => (providerId, workdir, originForm, canonicalSessionId);

  Map<String, String> toJson() => {
    'providerId': providerId,
    'workdir': workdir,
    'originForm': originForm,
    'canonicalSessionId': canonicalSessionId,
    'projectAccess': projectAccess,
  };
}

class AgentSession {
  const AgentSession({
    required this.id,
    required this.providerId,
    required this.title,
    required this.workdir,
    required this.updatedAt,
    this.projectName = '未分组',
    this.projectKey = '',
    this.projectAccess = '',
    this.model = '',
    this.running = false,
    this.runId = '',
    this.canonicalSessionId = '',
    this.canCancel,
    this.taskControlVersion,
    this.outcome = '',
    this.source = 'local',
    this.originForm = '',
    this.projectOrder,
    this.threadOrder,
    this.artifactCount = 0,
    this.remoteSessionId,
    this.messages = const [],
    this.artifacts = const [],
    this.serverQueue = const [],
    this.totalMessages = 0,
    this.startIndex = 0,
    this.hasMore = false,
  });

  final String runId;
  final String canonicalSessionId;
  final bool? canCancel;
  final int? taskControlVersion;
  // Older Studio versions included run IDs in discovery and terminal events,
  // but their cancel endpoint still ignored the requested ID.
  bool get supportsRunControl =>
      taskControlVersion == null ? canCancel != null : taskControlVersion! >= 2;
  final String outcome;
  final String id;
  final String providerId;
  final String projectName;
  final String projectKey;
  // Empty is the legacy Bridge contract. Unknown levels fail closed.
  final String projectAccess;
  SessionTarget get sendTarget => (
    providerId: providerId,
    workdir: workdir,
    originForm: originForm,
    canonicalSessionId: canonicalSessionId.isEmpty ? id : canonicalSessionId,
    projectAccess: projectAccess.isEmpty ? 'chat' : projectAccess,
  );
  bool get canView => const {'', 'control', 'chat', 'view'}.contains(projectAccess);
  bool get canSend => const {'', 'control', 'chat'}.contains(projectAccess);
  bool get canCreateHere => canSend && workdir.trim().isNotEmpty;
  bool get canControl => projectAccess.isEmpty || projectAccess == 'control';
  String get accessLabel => switch (projectAccess) {
    'view' => S.t('仅查看', 'View only'),
    'chat' => S.t('可对话', 'Chat'),
    'control' || '' => '',
    _ => S.t('需授权', 'Access required'),
  };
  static String get accessHint => S.t(
    '请在电脑端「设置 → 服务与目录 → 授权项目目录」授权后刷新。',
    'Authorize this project in Studio settings, then refresh.',
  );
  final String title;
  final String workdir;
  final String model;
  final bool running;
  final DateTime updatedAt;
  final String source;
  final String originForm;
  final int? projectOrder;
  final int? threadOrder;
  String get origin => switch (originForm.trim().toLowerCase()) {
    'cli' => 'cli',
    'desktop' => 'desktop',
    _ => '',
  };
  final int artifactCount;
  final String? remoteSessionId;
  final List<ChatMessage> messages;
  final List<ArtifactItem> artifacts;
  final List<ServerQueuedTurn> serverQueue;
  final int totalMessages;
  final int startIndex;
  final bool hasMore;

  static String deriveProjectName(String workdir) {
    final trimmed = workdir.trim().replaceAll(RegExp(r'[/\\]+$'), '');
    if (trimmed.isEmpty) return '';
    final idx = trimmed.lastIndexOf(RegExp(r'[/\\]'));
    if (idx >= 0 && idx + 1 < trimmed.length) {
      return trimmed.substring(idx + 1);
    }
    return trimmed;
  }

  String get displayProjectName {
    final p = projectName.trim();
    if (p.isEmpty || p == '未分组' || p.toLowerCase() == 'ungrouped') {
      final derived = deriveProjectName(workdir);
      if (derived.isNotEmpty) return derived;
      return S.t('未分组', 'Ungrouped');
    }
    return p;
  }

  String get displayOriginLabel {
    switch (originForm.trim().toLowerCase()) {
      case 'desktop':
        return 'Desktop';
      case 'cli':
        return 'CLI';
      default:
        return '';
    }
  }

  factory AgentSession.fromJson(
    Map<String, dynamic> j, {
    List<dynamic>? rawQueue,
    String? Function(String)? imageName,
  }) {
    final rawMsgs = (j['messages'] as List<dynamic>?) ?? const [];
    final rawArts = (j['artifacts'] as List<dynamic>?) ?? const [];
    final arts = rawArts
        .whereType<Map<String, dynamic>>()
        .map(ArtifactItem.fromJson)
        .toList();
    final qList = (rawQueue ?? const [])
        .whereType<Map<String, dynamic>>()
        .map((q) => ServerQueuedTurn.fromJson(q, imageName: imageName))
        .toList();
    final workdir = j['workdir'] as String? ?? '';
    final rawProj = (j['projectName'] as String? ?? '').trim();
    final proj = (rawProj.isEmpty || rawProj == '未分组')
        ? deriveProjectName(workdir)
        : rawProj;
    return AgentSession(
      id: j['id'] as String? ?? '',
      providerId: j['providerId'] as String? ?? 'codex',
      projectName: proj.isEmpty ? S.t('未分组', 'Ungrouped') : proj,
      projectKey: j['projectKey'] as String? ?? '',
      projectAccess: j['projectAccess'] as String? ?? '',
      title: MobileImagePrompt.display(j['title'] as String? ?? S.t('未命名会话', 'Untitled Session'),
          nameFor: imageName, title: true),
      workdir: workdir,
      model: j['model'] as String? ?? '',
      running: (j['hasLiveRun'] as bool?) ?? (j['running'] as bool?) ?? false,
      runId: j['runId'] as String? ?? '',
      canonicalSessionId: j['canonicalSessionId'] as String? ?? '',
      canCancel: j['canCancel'] as bool?,
      taskControlVersion: (j['taskControlVersion'] as num?)?.toInt(),
      outcome: j['outcome'] as String? ?? '',
      source: j['source'] as String? ?? 'local',
      originForm: j['originForm'] as String? ?? '',
      projectOrder: _order(j['projectOrder']),
      threadOrder: _order(j['threadOrder']),
      artifactCount: (j['artifactCount'] as num?)?.toInt() ?? arts.length,
      updatedAt: (DateTime.tryParse(j['updatedAt'] as String? ?? '') ??
              DateTime.now())
          .toLocal(),
      remoteSessionId: j['remoteSessionId'] as String?,
      messages: rawMsgs
          .whereType<Map<String, dynamic>>()
          .map((m) => ChatMessage.fromJson(m, imageName: imageName))
          .toList(),
      artifacts: arts,
      serverQueue: qList,
      totalMessages: (j['totalMessages'] as num?)?.toInt() ?? rawMsgs.length,
      startIndex: (j['startIndex'] as num?)?.toInt() ?? 0,
      hasMore: (j['hasMore'] as bool?) ?? false,
    );
  }

  static int? _order(Object? value) => value is int && value >= 0 ? value : null;

  // Catalog replies carry no chat contents. Keep the existing ordered rows
  // when a heartbeat only updates host metadata (e.g. latency).
  bool sameCatalogEntry(AgentSession other) =>
      id == other.id && updatedAt == other.updatedAt &&
      title == other.title && providerId == other.providerId &&
      workdir == other.workdir && projectAccess == other.projectAccess &&
      projectKey == other.projectKey && projectName == other.projectName &&
      model == other.model && running == other.running && runId == other.runId &&
      outcome == other.outcome && canonicalSessionId == other.canonicalSessionId &&
      canCancel == other.canCancel && taskControlVersion == other.taskControlVersion &&
      source == other.source &&
      originForm == other.originForm && projectOrder == other.projectOrder &&
      threadOrder == other.threadOrder && remoteSessionId == other.remoteSessionId &&
      artifactCount == other.artifactCount && totalMessages == other.totalMessages;

  Map<String, dynamic> toSummaryJson() => {
        'id': id,
        'providerId': providerId,
        'projectName': projectName,
        if (projectKey.isNotEmpty) 'projectKey': projectKey,
        if (projectAccess.isNotEmpty) 'projectAccess': projectAccess,
        'title': title,
        'workdir': workdir,
        'model': model,
        'running': running,
        'source': source,
        if (originForm.isNotEmpty) 'originForm': originForm,
        if (projectOrder != null) 'projectOrder': projectOrder,
        if (threadOrder != null) 'threadOrder': threadOrder,
        if (remoteSessionId != null) 'remoteSessionId': remoteSessionId,
        'artifactCount': artifactCount,
        'updatedAt': updatedAt.toUtc().toIso8601String(),
      };
}

class ServerQueuedTurn {
  const ServerQueuedTurn({
    required this.id,
    required this.prompt,
    this.source = '',
    this.canRemove,
    this.interrupted = false,
    this.wasRunning = false,
  });

  final String id;
  final String prompt;
  final String source;
  final bool? canRemove;
  final bool interrupted;
  final bool wasRunning;

  factory ServerQueuedTurn.fromJson(Map<String, dynamic> j, {String? Function(String)? imageName}) => ServerQueuedTurn(
        id: j['id'] as String? ?? '',
        prompt: MobileImagePrompt.display(j['prompt'] as String? ?? '', nameFor: imageName),
        source: j['source'] as String? ?? '',
        canRemove: j['canRemove'] as bool?,
        interrupted: j['interrupted'] == true,
        wasRunning: j['wasRunning'] == true,
      );
}

class BridgeStreamEvent {
  const BridgeStreamEvent({
    required this.type,
    this.text,
    this.httpStatus,
    this.beforeBody = false,
    this.runId = '',
    this.outcome = '',
    this.toolName,
    this.remoteSessionId,
  });

  final String runId;
  final String outcome;
  final String type;
  final String? text;
  // Set by the local HTTP client only, never from the stream payload.
  final int? httpStatus;
  final bool beforeBody;
  final String? toolName;
  final String? remoteSessionId;

  // The gateway can time out after the Bridge accepted a POST. Preserve
  // the HTTP error for callers, but never treat it as safe to resubmit.
  bool get deliveryUncertain {
    if (type == 'transport_lost') return true;
    final code = httpStatus;
    return type == 'error' && code != null && (code == 408 || code >= 500 || code < 400);
  }

  factory BridgeStreamEvent.fromJson(Map<String, dynamic> j) =>
      BridgeStreamEvent(
        type: j['type'] as String? ?? 'delta',
        text: j['text'] as String?,
        runId: j['runId'] as String? ?? '',
        outcome: j['outcome'] as String? ?? '',
        toolName: j['toolName'] as String?,
        remoteSessionId: j['remoteSessionId'] as String?,
      );
}


class GitFileChange {
  const GitFileChange({
    required this.path,
    required this.status,
    required this.added,
    required this.deleted,
    required this.untracked,
    this.originalPath = '',
    this.version = '',
  });

  final String path;
  final String status; // M | A | D | R | ?
  final int added;
  final int deleted;
  final bool untracked;
  final String originalPath;
  final String version;

  String get displayPath {
    String label(String name) => RegExp(r'(^|/)\s|\s(/|$)|[\x00-\x1f"\\]').hasMatch(name)
        ? jsonEncode(name)
        : name;
    return originalPath.isEmpty ? label(path) : '${label(originalPath)} → ${label(path)}';
  }

  factory GitFileChange.fromJson(Map<String, dynamic> j) => GitFileChange(
        path: j['path'] as String? ?? '',
        status: j['status'] as String? ?? 'M',
        added: (j['added'] as num?)?.toInt() ?? 0,
        deleted: (j['deleted'] as num?)?.toInt() ?? 0,
        untracked: j['untracked'] == true,
        originalPath: j['originalPath'] as String? ?? '',
        version: j['version'] as String? ?? '',
      );
}

/// A file and a directory of the same name cannot coexist in a Git tree.
/// Match by Git path segment, keeping the original row names for requests.
class GitReplacements {
  GitReplacements(GitStatusSnapshot snapshot) {
    final windows = RegExp(r'^[a-zA-Z]:[\\/]|^\\\\').hasMatch(snapshot.workdir);
    final rows = <String, String>{};
    for (final file in snapshot.files) {
      for (final name in [file.path, file.originalPath]) {
        if (name.isNotEmpty) rows[windows ? name.toLowerCase() : name] = file.path;
      }
    }
    for (final MapEntry(key: name, value: row) in rows.entries) {
      for (var i = name.indexOf('/'); i > 0; i = name.indexOf('/', i + 1)) {
        final parent = rows[name.substring(0, i)];
        if (parent == null) continue;
        _pairs.add((parent, row));
        _paths.addAll([parent, row]);
      }
    }
  }

  final _paths = <String>{};
  final _pairs = <(String, String)>[];
  bool contains(String path) => _paths.contains(path);
  bool hasPartialGroup(Set<String> selected) => _pairs.any(
    (pair) => selected.contains(pair.$1) != selected.contains(pair.$2),
  );
}

class GitStatusSnapshot {
  const GitStatusSnapshot({
    required this.isGitRepo,
    required this.branch,
    required this.workdir,
    required this.files,
  });

  final bool isGitRepo;
  final String branch;
  final String workdir;
  final List<GitFileChange> files;

  factory GitStatusSnapshot.fromJson(Map<String, dynamic> j) =>
      GitStatusSnapshot(
        isGitRepo: j['isGitRepo'] == true,
        branch: j['branch'] as String? ?? '',
        workdir: j['workdir'] as String? ?? '',
        files: ((j['files'] as List<dynamic>?) ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(GitFileChange.fromJson)
            .toList(),
      );
}


class BridgeHubEvent {
  const BridgeHubEvent({
    required this.type,
    this.seq = 0,
    this.sessionId = '',
    this.running = false,
    this.runId = '',
    this.outcome = '',
    this.queueCount = 0,
    this.source = '',
    this.title = '',
    this.timestamp = 0,
  });

  final String runId;
  final String outcome;
  final String type;
  final int seq;
  final String sessionId;
  final bool running;
  final int queueCount;
  final String source;
  final String title;
  final int timestamp;

  factory BridgeHubEvent.fromJson(Map<String, dynamic> j) => BridgeHubEvent(
        type: j['type'] as String? ?? '',
        seq: (j['seq'] as num?)?.toInt() ?? 0,
        sessionId: j['sessionId'] as String? ?? '',
        running: j['running'] == true,
        runId: j['runId'] as String? ?? '',
        outcome: j['outcome'] as String? ?? '',
        queueCount: (j['queueCount'] as num?)?.toInt() ?? 0,
        source: j['source'] as String? ?? '',
        title: j['title'] as String? ?? '',
        timestamp: (j['ts'] as num?)?.toInt() ?? 0,
      );
}


class PendingApproval {
  const PendingApproval({
    required this.id,
    required this.sessionId,
    required this.title,
    required this.reason,
    this.providerId = '',
    this.projectName = '',
    this.command = '',
    this.riskLevel = 'high',
    this.createdAt,
    this.expiresAt,
  });

  final String id;
  final String sessionId;
  final String providerId;
  final String projectName;
  final String title;
  final String reason;
  final String command;
  final String riskLevel; // high | critical
  final DateTime? createdAt;
  final DateTime? expiresAt;

  bool get isCritical => riskLevel.toLowerCase() == 'critical';

  factory PendingApproval.fromJson(Map<String, dynamic> j) => PendingApproval(
        id: j['id'] as String? ?? '',
        sessionId: j['sessionId'] as String? ?? '',
        projectName: j['projectName'] as String? ?? '',
        providerId: j['providerId'] as String? ?? '',
        title: j['title'] as String? ?? '',
        reason: j['reason'] as String? ?? '',
        command: j['command'] as String? ?? '',
        riskLevel: j['riskLevel'] as String? ?? 'high',
        createdAt: DateTime.tryParse(j['createdAt'] as String? ?? ''),
        expiresAt: DateTime.tryParse(j['expiresAt'] as String? ?? ''),
      );
}


class BridgeDiagLog {
  const BridgeDiagLog({
    required this.at,
    required this.action,
    required this.ok,
    this.sessionId = '',
    this.trace = '',
    this.provider = '',
    this.model = '',
    this.effort = '',
    this.elapsedMs = 0,
    this.error = '',
  });

  final DateTime? at;
  final String action;
  final String trace;
  final bool ok;
  final String sessionId;
  final String provider;
  final String model;
  final String effort;
  final int elapsedMs;
  final String error;

  factory BridgeDiagLog.fromJson(Map<String, dynamic> j) => BridgeDiagLog(
        at: DateTime.tryParse(j['at'] as String? ?? ''),
        action: j['action'] as String? ?? '',
        trace: j['trace'] as String? ?? '',
        ok: j['ok'] == true,
        sessionId: j['sessionId'] as String? ?? '',
        provider: j['provider'] as String? ?? '',
        model: j['model'] as String? ?? '',
        effort: j['effort'] as String? ?? '',
        elapsedMs: (j['elapsedMs'] as num?)?.toInt() ?? 0,
        error: j['error'] as String? ?? '',
      );
}

class BridgeDiagnosticsSnapshot {
  const BridgeDiagnosticsSnapshot({
    required this.deviceName,
    required this.version,
    required this.goos,
    required this.goarch,
    required this.uptimeSec,
    required this.activeRuns,
    required this.queuedTurns,
    required this.pendingApprovals,
    required this.allowedDirs,
    required this.logs,
    this.pairMode = '',
    this.relayUrl = '',
  });

  final String deviceName;
  final String version;
  final String goos;
  final String goarch;
  final int uptimeSec;
  final String pairMode;
  final String relayUrl;
  final int activeRuns;
  final int queuedTurns;
  final int pendingApprovals;
  final List<String> allowedDirs;
  final List<BridgeDiagLog> logs;

  factory BridgeDiagnosticsSnapshot.fromJson(Map<String, dynamic> j) =>
      BridgeDiagnosticsSnapshot(
        deviceName: j['deviceName'] as String? ?? '',
        version: j['version'] as String? ?? '',
        goos: j['goos'] as String? ?? '',
        goarch: j['goarch'] as String? ?? '',
        uptimeSec: (j['uptimeSec'] as num?)?.toInt() ?? 0,
        pairMode: j['pairMode'] as String? ?? '',
        relayUrl: j['relayUrl'] as String? ?? '',
        activeRuns: (j['activeRuns'] as num?)?.toInt() ?? 0,
        queuedTurns: (j['queuedTurns'] as num?)?.toInt() ?? 0,
        pendingApprovals: (j['pendingApprovals'] as num?)?.toInt() ?? 0,
        allowedDirs: ((j['allowedDirs'] as List<dynamic>?) ?? const [])
            .map((e) => e.toString())
            .toList(),
        logs: ((j['logs'] as List<dynamic>?) ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(BridgeDiagLog.fromJson)
            .toList(),
      );
}


class TerminalStreamEvent {
  const TerminalStreamEvent({
    required this.type,
    this.text = '',
    this.cwd = '',
    this.code = 0,
  });

  final String type; // cwd | status | stdout | stderr | exit | error
  final String text;
  final String cwd;
  final int code;

  factory TerminalStreamEvent.fromJson(Map<String, dynamic> j) =>
      TerminalStreamEvent(
        type: j['type'] as String? ?? '',
        text: j['text'] as String? ?? '',
        cwd: j['cwd'] as String? ?? '',
        code: (j['code'] as num?)?.toInt() ?? 0,
      );
}
