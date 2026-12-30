import 'dart:async';
import 'dart:convert';

import 'package:cryptography/dart.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../models/bridge_models.dart';
import '../services/app_preferences.dart';
import '../services/bridge_event_bus.dart';
import '../services/direct_bridge_client.dart';
import '../widgets/git_commit_sheet.dart';
import '../widgets/git_diff_viewer.dart';
import 'fullscreen_code_screen.dart';

class GitDiffScreen extends StatefulWidget {
  const GitDiffScreen({
    super.key,
    required this.client,
    required this.session,
  });

  final DirectBridgeClient client;
  final AgentSession session;

  @override
  State<GitDiffScreen> createState() => _GitDiffScreenState();
}

class _GitDiffScreenState extends State<GitDiffScreen> {
  // Writing and recovery belong to this pairing and working directory, even
  // while the initiating route is closed or showing a different project.
  static final _busy = <String>{};
  static final _reviews = <String, ({SessionTarget target, GitReviewRequired error})>{};
  static final _changes = StreamController<(String, _GitDiffScreenState?)>.broadcast(sync: true);
  late final StreamSubscription<(String, _GitDiffScreenState?)> _updates;
  StreamSubscription<BridgeHubEvent>? _events;
  late String _repo;
  bool _verifyAccess = false;
  GitStatusSnapshot? _status;
  late GitReplacements _replacements;
  bool _loading = true;
  bool get _writing => _busy.contains(_repo);
  int _generation = 0;
  bool get _canWrite => !_loading && !_verifyAccess && _status?.isGitRepo == true &&
      !_writing && !_reviews.containsKey(_repo) &&
      widget.session.sendTarget.projectAccess == 'control';
  Route<dynamic>? _detail;
  // Status reads can be invalidated without changing the owner of a write.
  // Change the owner even on A -> B -> A, so a late reply cannot reattach.
  int _owner = 0;
  String? _pendingNotice;
  var _messenger = GlobalKey<ScaffoldMessengerState>();
  String? _messageDraft;
  bool _reviewAgain = false;
  String? _error;
  final Set<String> _expanded = {};
  final Set<String> _loadingDiffs = {};
  final Map<String, String> _diffErrors = {};
  final Map<String, ({String diff, bool truncated})> _diffCache = {};

  @override
  void initState() {
    super.initState();
    _updates = _changes.stream.listen((change) {
      if (change.$1 != _repo || change.$2 == this) return;
      if (_writing) {
        _invalidateDetail();
        setState(() => _generation++);
      } else {
        _refresh();
      }
    });
    _bind();
  }

  // Windows sessions can use either slash and drive-letter case.
  String _directory(String path) => RegExp(r'^[a-zA-Z]:[\\/]|^\\\\').hasMatch(path)
      ? path.replaceAll('\\', '/').toLowerCase().replaceFirst(RegExp(r'/+$'), '')
      : path;

  Future<T?> _present<T>(Route<T> route) async {
    if (!mounted || _detail != null || ModalRoute.of(context)?.isCurrent != true) return null;
    _detail = route;
    try {
      return await Navigator.of(context).push(route);
    } finally {
      if (_detail == route) _detail = null;
    }
  }

  void _invalidateDetail() {
    final route = _detail;
    if (route == null) return;
    _detail = null;
    _reviewAgain = true;
    // A new page can cover the dialog, and a rebind can happen during build.
    // Remove exactly our stale route, after the navigator unlocks.
    scheduleMicrotask(() {
      if (route.isActive) route.navigator!.removeRoute(route);
    });
  }

  void _forgetDraft() {
    _messageDraft = null;
    _reviewAgain = false;
  }

  void _forgetOwner() {
    _owner++;
    _pendingNotice = null;
    _forgetDraft();
  }

  bool _accessLost(Object error) => error is SessionAccessDenied ||
      (error is SessionRequestException && const {401, 403, 404, 409, 410}.contains(error.statusCode));

  void _bind([GitDiffScreen? previous]) {
    _events?.cancel();
    _invalidateDetail();
    final device = widget.client.device;
    final identity = jsonEncode([
      device.id, device.clientDeviceId, device.sharedKey, _directory(widget.session.workdir),
    ]);
    final repo = base64Url.encode(const DartSha256().hashSync(utf8.encode(identity)).bytes);
    _verifyAccess = previous != null && repo == _repo &&
        previous.session.id == widget.session.id && previous.session.sendTarget == widget.session.sendTarget;
    if (!_verifyAccess) _forgetOwner();
    _messenger = GlobalKey<ScaffoldMessengerState>();
    _repo = repo;
    _events = BridgeEventBus.forDevice(device.id).events.listen((event) {
      if (event.type != 'project_access_changed') return;
      _messenger = GlobalKey<ScaffoldMessengerState>();
      _verifyAccess = true;
      _refresh();
    });
    _refresh();
  }

  @override
  void dispose() {
    _invalidateDetail();
    _events?.cancel();
    _updates.cancel();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant GitDiffScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.client != widget.client ||
        oldWidget.session.id != widget.session.id ||
        oldWidget.session.sendTarget != widget.session.sendTarget) {
      _bind(oldWidget);
    }
  }

  bool _current(int generation) => mounted && generation == _generation;

  void _showStatus(GitStatusSnapshot st) {
    if (st.isGitRepo && (st.workdir.isEmpty || _directory(st.workdir) != _directory(widget.session.workdir))) {
      _forgetOwner();
      throw SessionAccessDenied(S.t('项目已变化，请重新打开会话', 'Project changed. Reopen the session.'));
    }
    if (!st.isGitRepo) _forgetOwner();
    setState(() {
      _generation++;
      _status = st;
      _replacements = GitReplacements(st);
      _loading = false;
      _diffCache.clear();
      _diffErrors.clear();
      _loadingDiffs.clear();
      _expanded.clear();
    });
    if (_pendingNotice != null) {
      final generation = _generation;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_current(generation) || !_canWrite || _pendingNotice == null) return;
        _messenger.currentState?.showSnackBar(SnackBar(content: Text(_pendingNotice!)));
        _pendingNotice = null;
      });
    }
  }

  Future<void> _refresh({GitReviewRequired? acknowledged}) async {
    final generation = ++_generation;
    _invalidateDetail();
    setState(() {
      _status = null;
      _loading = true;
      _error = null;
      _diffCache.clear();
      _diffErrors.clear();
      _loadingDiffs.clear();
      _expanded.clear();
    });
    if (_writing) return; // The pending operation will trigger a fresh read.
    try {
      if (_verifyAccess) {
        final session = await widget.client.getSession(widget.session.id, limit: 1);
        if (!_current(generation)) return;
        if (session.sendTarget != widget.session.sendTarget || !session.canView) {
          _forgetOwner();
          throw SessionAccessDenied(S.t('会话权限已变化，请重新打开会话', 'Session access changed. Reopen the session.'));
        }
        _verifyAccess = false;
      }
      final st = await widget.client.getSessionGitStatus(widget.session.id);
      if (!_current(generation)) return;
      _showStatus(st);
      if (acknowledged != null && st.isGitRepo && _reviews[_repo]?.error == acknowledged) {
        _reviews.remove(_repo);
        _changes.add((_repo, this));
      }
    } catch (e) {
      if (!_current(generation)) return;
      if (_accessLost(e)) {
        _forgetOwner();
        _verifyAccess = true;
      }
      setState(() {
        _error = SessionRequestException.readMessage(
          e, S.t('无法读取代码变更，请核对项目和访问权限。', 'Cannot load Git changes. Check the project and your access.'),
        );
        _loading = false;
      });
    }
  }

  Future<void> _write(Future<GitStatusSnapshot> Function() send, {
    required String Function() success,
    bool commit = false,
  }) async {
    if (!_canWrite) return;
    final repo = _repo;
    final target = widget.session.sendTarget;
    final owner = _owner;
    _busy.add(repo);
    _changes.add((repo, null));
    final generation = _generation;
    var updated = false;
    try {
      final next = await send();
      if (!next.isGitRepo || next.workdir.isEmpty || _directory(next.workdir) != _directory(target.workdir)) {
        throw GitReviewRequired.unconfirmed();
      }
      if (!mounted || owner != _owner) return;
      if (commit) _forgetDraft();
      _pendingNotice = success();
      // A permission event supersedes the snapshot, not the receipt. Present
      // it only after the latest access check and a read of the same repo.
      if (!_current(generation)) return;
      _showStatus(next);
      updated = true;
      AppPreferences.instance.hapticMedium();
    } on GitReviewRequired catch (e) {
      if (mounted && owner == _owner && commit) _forgetDraft();
      _reviews[repo] = (target: target, error: e);
    } catch (e) {
      if (!mounted || owner != _owner) return;
      if (_accessLost(e)) {
        _forgetOwner();
        _verifyAccess = true;
        return;
      }
      if (e is GitWriteRejected) _verifyAccess = true;
      // Keep only the user's text. A retry must select files from the new
      // snapshot, including after a rejection without any access event.
      if (commit) _reviewAgain = true;
      _pendingNotice = e.toString().replaceFirst('Exception: ', '');
    } finally {
      _busy.remove(repo);
      // Refresh other open views and every failed write. Never replay a POST.
      _changes.add((repo, updated ? this : null));
    }
  }

  Future<void> _toggleFile(GitFileChange file) async {
    AppPreferences.instance.hapticLight();
    if (_writing || _status?.files.contains(file) != true) return;
    if (_expanded.contains(file.path)) {
      setState(() => _expanded.remove(file.path));
      return;
    }
    setState(() => _expanded.add(file.path));
    await _readDiff(file);
  }

  Future<void> _readDiff(GitFileChange file) async {
    if (_writing || _status?.files.contains(file) != true || !_expanded.contains(file.path)) return;
    final generation = _generation;
    if (_diffCache.containsKey(file.path) || _loadingDiffs.contains(file.path)) {
      return;
    }
    setState(() {
      _diffErrors.remove(file.path);
      _loadingDiffs.add(file.path);
    });
    try {
      final res = await widget.client.getSessionGitDiff(
        widget.session.id,
        file.path,
        version: file.version,
        untracked: file.untracked,
      );
      if (!_current(generation)) return;
      setState(() {
        _diffCache[file.path] = res;
        _loadingDiffs.remove(file.path);
      });
    } catch (e) {
      if (!_current(generation)) return;
      if (_accessLost(e)) {
        _forgetOwner();
        _verifyAccess = true;
        await _refresh();
        return;
      }
      setState(() {
        _diffErrors[file.path] = SessionRequestException.readMessage(
          e, S.t('无法读取差异，请刷新变更列表。', 'Cannot read the diff. Refresh the changes list.'),
        );
        _loadingDiffs.remove(file.path);
      });
    }
  }

  Future<void> _confirmDiscard(GitFileChange file) async {
    if (!_canWrite || file.version.isEmpty || _status?.files.contains(file) != true ||
        _replacements.contains(file.path)) {
      return;
    }
    final generation = _generation;
    void close(BuildContext ctx, bool result) {
      if (_current(generation) && ctx.mounted && ModalRoute.of(ctx)?.isCurrent == true) {
        Navigator.of(ctx).pop(result);
      }
    }
    final ok = await _present(DialogRoute<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(file.untracked
            ? S.t('删除未跟踪文件？', 'Delete untracked file?')
            : S.t('放弃文件修改？', 'Discard changes?')),
        content: Text(
          file.untracked
              ? S.t('将永久删除 ${file.displayPath}，无法恢复。',
                  'This permanently deletes ${file.displayPath}.')
              : S.t('将把 ${file.displayPath} 恢复到最近一次提交状态，未提交修改会丢失。',
                  'This reverts ${file.displayPath} to HEAD and discards local edits.'),
        ),
        actions: [
          TextButton(
            onPressed: () => close(ctx, false),
            child: Text(S.t('取消', 'Cancel')),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: context.palette.danger,
            ),
            onPressed: () => close(ctx, true),
            child: Text(file.untracked
                ? S.t('删除', 'Delete')
                : S.t('放弃修改', 'Discard')),
          ),
        ],
      ),
    ));
    if (ok != true || !_current(generation)) return;
    await _write(() => widget.client.discardSessionGitFile(
      widget.session.id,
      file.path,
      expectedTarget: widget.session.sendTarget,
      version: file.version,
      untracked: file.untracked,
    ), success: () => file.untracked
        ? S.t('已删除未跟踪文件', 'Untracked file deleted')
        : S.t('已放弃文件修改', 'Changes discarded'));
  }

  @override
  Widget build(BuildContext context) => ScaffoldMessenger(
    key: _messenger,
    child: _buildPage(context),
  );

  Widget _buildPage(BuildContext context) {
    final p = context.palette;
    final st = _status;
    final files = st?.files ?? const <GitFileChange>[];

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: Row(
          children: [
            Flexible(
              child: Text(
                S.t('代码变更', 'Git Changes'),
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
              ),
            ),
            if (st != null && st.branch.isNotEmpty) ...[
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: p.surfaceElevated,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: p.border),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(LucideIcons.gitBranch, size: 12, color: p.brandStart),
                    const SizedBox(width: 4),
                    Text(
                      st.branch,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: p.textPrimary,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
        actions: [
          IconButton(
            tooltip: S.t('刷新', 'Refresh'),
            onPressed: _loading || _writing ? null : _refresh,
            icon: const Icon(LucideIcons.refreshCw, size: 18),
          ),
        ],
      ),
      body: Column(children: [
        if (_reviewAgain && _canWrite)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Text(
              _messageDraft == null
                  ? S.t('列表已刷新，请重新核对文件后再操作。', 'Files refreshed. Review them before continuing.')
                  : S.t('提交说明已保留，请重新打开提交窗口并勾选文件。',
                      'Commit message saved. Reopen Commit and select files again.'),
              style: TextStyle(color: p.textSecondary, fontSize: 13),
            ),
          ),
        Expanded(child: _buildBody(p, st, files)),
      ]),
      bottomNavigationBar: st?.isGitRepo == true ? _buildActionBar(p, files) : null,
    );
  }

  Widget _buildBody(AppPalette p, GitStatusSnapshot? st, List<GitFileChange> files) {
    if (_loading && st == null) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    if (_error != null && st == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(LucideIcons.circleAlert, size: 32, color: p.danger),
              const SizedBox(height: 10),
              Text(_error!, textAlign: TextAlign.center, style: TextStyle(color: p.textSecondary)),
              const SizedBox(height: 12),
              OutlinedButton(onPressed: _refresh, child: Text(S.t('重试', 'Retry'))),
            ],
          ),
        ),
      );
    }
    if (st == null || !st.isGitRepo) {
      return _emptyState(p, LucideIcons.folderGit2,
          S.t('当前会话目录不是 Git 仓库', 'Workdir is not a Git repository'));
    }
    if (files.isEmpty) {
      return _emptyState(p, LucideIcons.check,
          S.t('工作区干净，暂无未提交改动', 'Working tree clean — no pending changes'));
    }
    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView.separated(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 24),
        itemCount: files.length,
        separatorBuilder: (_, _) => const SizedBox(height: 8),
        itemBuilder: (_, i) => _buildFileCard(p, files[i]),
      ),
    );
  }

  Widget _emptyState(AppPalette p, IconData icon, String label) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 36, color: p.textSecondary.withValues(alpha: 0.7)),
          const SizedBox(height: 10),
          Text(label, style: TextStyle(color: p.textSecondary, fontSize: 13.5)),
        ],
      ),
    );
  }

  Color _statusColor(AppPalette p, String st) {
    switch (st) {
      case 'A':
      case '?':
        return p.onlineGreen;
      case 'D':
        return p.danger;
      case 'R':
        return p.blue;
      default:
        return p.brandStart;
    }
  }

  Widget _buildFileCard(AppPalette p, GitFileChange f) {
    final generation = _generation;
    final open = _expanded.contains(f.path);
    final loadingDiff = _loadingDiffs.contains(f.path);
    final diffError = _diffErrors[f.path];
    final cached = _diffCache[f.path];
    final sc = _statusColor(p, f.status);
    final staged = f.status == 'R' || (f.status == 'A' && !f.untracked);
    final grouped = _replacements.contains(f.path);

    return Container(
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: open ? p.brandStart.withValues(alpha: 0.45) : p.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => _toggleFile(f),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
              child: Row(
                children: [
                  Container(
                    width: 22,
                    height: 22,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: sc.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      f.status,
                      style: TextStyle(color: sc, fontSize: 11.5, fontWeight: FontWeight.w700),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          f.displayPath,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: 'JetBrainsMono',
                            fontSize: 12.5,
                            color: p.textPrimary,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        if (f.added > 0 || f.deleted > 0 || f.untracked)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Row(
                              children: [
                                if (f.added > 0)
                                  Text('+${f.added} ',
                                      style: TextStyle(color: p.onlineGreen, fontSize: 11, fontWeight: FontWeight.w600)),
                                if (f.deleted > 0)
                                  Text('-${f.deleted}',
                                      style: TextStyle(color: p.danger, fontSize: 11, fontWeight: FontWeight.w600)),
                                if (f.untracked)
                                  Text(S.t('新文件', 'Untracked'),
                                      style: TextStyle(color: p.onlineGreen, fontSize: 11)),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: S.t('针对此文件提问', 'Ask about this file'),
                    visualDensity: VisualDensity.compact,
                    onPressed: () {
                      if (!_current(generation) || _writing || ModalRoute.of(context)?.isCurrent != true) return;
                      AppPreferences.instance.hapticLight();
                      final draft = S.t(
                        'DRAFT:请检查 `${f.path}` 当前改动：',
                        'DRAFT:Please explain the changes in `${f.path}`: ',
                      );
                      Navigator.of(context).pop(draft);
                    },
                    icon: Icon(LucideIcons.messageSquareQuote, size: 16, color: p.brandStart),
                  ),
                  if (cached != null)
                    IconButton(
                      tooltip: S.t('全屏/横屏查看 Diff', 'Fullscreen diff'),
                      visualDensity: VisualDensity.compact,
                      onPressed: () {
                        if (!_current(generation) || _writing) return;
                        AppPreferences.instance.hapticLight();
                        _present(
                          MaterialPageRoute<void>(
                            builder: (_) => FullscreenCodeScreen(
                              title: f.displayPath,
                              content: cached.diff,
                              isDiff: true,
                              truncated: cached.truncated,
                              onQuoteToChat: (_) {
                                final draft = S.t(
                                  'DRAFT:请检查 `${f.path}` 当前改动：',
                                  'DRAFT:Please review the diff in `${f.path}`: ',
                                );
                                WidgetsBinding.instance.addPostFrameCallback((_) {
                                  if (_current(generation) && ModalRoute.of(context)?.isCurrent == true) {
                                    Navigator.of(context).pop(draft);
                                  }
                                });
                              },
                            ),
                          ),
                        );
                      },
                      icon: Icon(LucideIcons.maximize2, size: 15.5, color: p.textSecondary),
                    ),
                  IconButton(
                    tooltip: grouped
                        ? S.t('文件与目录互换，不能单独撤销', 'Cannot discard one part of a file/directory replacement')
                        : staged
                        ? S.t('请在 Git 中处理暂存的新增或重命名', 'Use Git for staged additions and renames')
                        : S.t('回退此文件', 'Discard file'),
                    visualDensity: VisualDensity.compact,
                    onPressed: _canWrite && f.version.isNotEmpty && !staged && !grouped
                        ? () => _confirmDiscard(f) : null,
                    color: p.textSecondary,
                    icon: const Icon(LucideIcons.undo2, size: 16),
                  ),
                  Icon(
                    open ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                    size: 18,
                    color: p.textSecondary,
                  ),
                ],
              ),
            ),
          ),
          if (open) ...[
            Divider(height: 1, color: p.border),
            if (loadingDiff)
              const Padding(
                padding: EdgeInsets.all(16),
                child: Center(child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))),
              )
            else if (diffError != null)
              Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  children: [
                    Text(diffError, textAlign: TextAlign.center, style: TextStyle(color: p.textSecondary)),
                    TextButton(onPressed: _writing ? null : () => _readDiff(f), child: Text(S.t('重试', 'Retry'))),
                  ],
                ),
              )
            else if (cached != null)
              GitDiffViewer(diff: cached.diff, truncated: cached.truncated),
          ],
        ],
      ),
    );
  }

  Future<void> _openCommitSheet(List<GitFileChange> files, String aiCommitPrompt) async {
    if (!_canWrite || files != _status?.files || _detail != null) return;
    final generation = _generation;
    final input = await _present(gitCommitSheetRoute(
      context,
      branch: _status?.branch ?? '',
      files: files,
      replacements: _replacements,
      message: _messageDraft,
      reviewFiles: _reviewAgain,
      onEdit: (text) {
        if (_current(generation)) _messageDraft = text;
      },
    ));
    if (!mounted || generation != _generation || !_canWrite || ModalRoute.of(context)?.isCurrent != true) return;
    if (input == null) {
      if (!_reviewAgain) _forgetDraft();
      return;
    }
    if (input.delegateToAi) {
      _forgetDraft();
      Navigator.of(context).pop(aiCommitPrompt);
      return;
    }
    final versions = {for (final f in files) f.path: f.version};
    if (input.paths.isEmpty || _replacements.hasPartialGroup(input.paths.toSet()) ||
        input.paths.any((p) => versions[p]?.isNotEmpty != true)) {
      return;
    }
    var hashPart = '';
    await _write(() async {
      final res = await widget.client.commitSessionGitChanges(
        widget.session.id,
        expectedTarget: widget.session.sendTarget,
        message: input.message,
        paths: input.paths,
        versions: {for (final path in input.paths) path: versions[path]!},
        stageAll: false,
      );
      if (res.commitHash.isNotEmpty) hashPart = ' (${res.commitHash})';
      return res.status;
    }, commit: true, success: () => S.t('已提交至本地仓库$hashPart', 'Committed locally$hashPart'));
  }

  Widget? _buildActionBar(AppPalette p, List<GitFileChange> files) {
    if (_writing) return const SafeArea(child: LinearProgressIndicator());
    final review = _reviews[_repo];
    if (review != null && widget.session.sendTarget.projectAccess == 'control') {
      final generation = _generation;
      return SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .25),
              child: SingleChildScrollView(
                child: Text(
                  review.target == widget.session.sendTarget
                      ? review.error.message
                      : S.t('此目录有待核对的操作，请在电脑上核对 Git 状态。',
                          'A Git operation here needs review. Check Git on the computer.'),
                  style: TextStyle(color: p.danger, fontSize: 13),
                ),
              ),
            ),
            TextButton(
              onPressed: () {
                if (_current(generation)) _refresh(acknowledged: review.error);
              },
              child: Text(S.t('已核对 Git 状态，刷新列表', 'Checked Git status. Refresh files')),
            ),
          ]),
        ),
      );
    }
    if (files.isEmpty) return null;
    if (!_canWrite || files.any((f) => f.version.isEmpty)) {
      return SafeArea(child: Padding(
        padding: const EdgeInsets.all(12),
        child: Text(!_canWrite
            ? S.t('需项目控制权限才能修改文件', 'Project control is required to make changes.')
            : S.t('仅可查看差异，请更新 Studio 后再操作', 'Read-only. Update Studio to make changes.')),
      ));
    }
    final reviewPrompt = S.t(
      '请审查当前 Git 工作区的所有未提交改动（共 ${files.length} 个文件），指出潜在 bug、边界条件和改进建议。',
      'Please review all pending Git changes (${files.length} files) and highlight potential bugs, edge cases, or improvements.',
    );
    final commitPrompt = S.t(
      '请检查当前 Git 变更并帮我生成规范的提交说明后执行 git commit（不要自动 push）。',
      'Please inspect current Git changes, write a clear commit message, and run git commit (do not push).',
    );
    return SafeArea(
      top: false,
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        decoration: BoxDecoration(
          color: p.surface,
          border: Border(top: BorderSide(color: p.border)),
        ),
        child: Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () {
                  if (!_canWrite || files != _status?.files || ModalRoute.of(context)?.isCurrent != true) return;
                  AppPreferences.instance.hapticLight();
                  Navigator.of(context).pop(reviewPrompt);
                },
                icon: const Icon(LucideIcons.searchCheck, size: 15),
                label: Text(S.t('AI 审查变更', 'Review Diff')),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: FilledButton.icon(
                onPressed: () {
                  AppPreferences.instance.hapticMedium();
                  _openCommitSheet(files, commitPrompt);
                },
                icon: const Icon(LucideIcons.gitCommitHorizontal, size: 15),
                label: Text(S.t('提交变更', 'Commit')),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
