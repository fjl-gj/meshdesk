import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../models/bridge_models.dart';
import '../services/app_preferences.dart';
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
  GitStatusSnapshot? _status;
  bool _loading = true;
  String? _error;
  final Set<String> _expanded = {};
  final Set<String> _loadingDiffs = {};
  final Map<String, ({String diff, bool truncated})> _diffCache = {};

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final st = await widget.client.getSessionGitStatus(widget.session.id);
      if (!mounted) return;
      setState(() {
        _status = st;
        _diffCache.clear();
        _expanded.removeWhere((p) => !st.files.any((f) => f.path == p));
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  Future<void> _toggleFile(GitFileChange file) async {
    AppPreferences.instance.hapticLight();
    if (_expanded.contains(file.path)) {
      setState(() => _expanded.remove(file.path));
      return;
    }
    setState(() => _expanded.add(file.path));
    if (_diffCache.containsKey(file.path) || _loadingDiffs.contains(file.path)) {
      return;
    }
    setState(() => _loadingDiffs.add(file.path));
    try {
      final res = await widget.client.getSessionGitDiff(
        widget.session.id,
        file.path,
        untracked: file.untracked,
      );
      if (!mounted) return;
      setState(() {
        _diffCache[file.path] = res;
        _loadingDiffs.remove(file.path);
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _diffCache[file.path] = (diff: 'Error: $e', truncated: false);
        _loadingDiffs.remove(file.path);
      });
    }
  }

  Future<void> _confirmDiscard(GitFileChange file) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(file.untracked
            ? S.t('删除未跟踪文件？', 'Delete untracked file?')
            : S.t('放弃文件修改？', 'Discard changes?')),
        content: Text(
          file.untracked
              ? S.t('将永久删除 ${file.path}，无法恢复。',
                  'This permanently deletes ${file.path}.')
              : S.t('将把 ${file.path} 恢复到最近一次提交状态，未提交修改会丢失。',
                  'This reverts ${file.path} to HEAD and discards local edits.'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(S.t('取消', 'Cancel')),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: context.palette.danger,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(file.untracked
                ? S.t('删除', 'Delete')
                : S.t('放弃修改', 'Discard')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      final next = await widget.client.discardSessionGitFile(
        widget.session.id,
        file.path,
        expectedTarget: widget.session.sendTarget,
        untracked: file.untracked,
      );
      if (!mounted) return;
      AppPreferences.instance.hapticMedium();
      setState(() {
        _status = next;
        _diffCache.remove(file.path);
        _expanded.remove(file.path);
      });
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('$e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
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
            onPressed: _loading ? null : _refresh,
            icon: const Icon(LucideIcons.refreshCw, size: 18),
          ),
        ],
      ),
      body: _buildBody(p, st, files),
      bottomNavigationBar: files.isEmpty ? null : _buildActionBar(p, files),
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
        return const Color(0xFF8B5CF6);
      default:
        return p.brandStart;
    }
  }

  Widget _buildFileCard(AppPalette p, GitFileChange f) {
    final open = _expanded.contains(f.path);
    final loadingDiff = _loadingDiffs.contains(f.path);
    final cached = _diffCache[f.path];
    final sc = _statusColor(p, f.status);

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
                          f.path,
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
                        AppPreferences.instance.hapticLight();
                        Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => FullscreenCodeScreen(
                              title: f.path,
                              content: cached.diff,
                              isDiff: true,
                              truncated: cached.truncated,
                              onQuoteToChat: (_) {
                                final draft = S.t(
                                  'DRAFT:请检查 `${f.path}` 当前改动：',
                                  'DRAFT:Please review the diff in `${f.path}`: ',
                                );
                                WidgetsBinding.instance.addPostFrameCallback((_) {
                                  if (mounted) Navigator.of(context).pop(draft);
                                });
                              },
                            ),
                          ),
                        );
                      },
                      icon: Icon(LucideIcons.maximize2, size: 15.5, color: p.textSecondary),
                    ),
                  IconButton(
                    tooltip: S.t('回退此文件', 'Discard file'),
                    visualDensity: VisualDensity.compact,
                    onPressed: () => _confirmDiscard(f),
                    icon: Icon(LucideIcons.undo2, size: 16, color: p.textSecondary),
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
            else if (cached != null)
              GitDiffViewer(diff: cached.diff, truncated: cached.truncated),
          ],
        ],
      ),
    );
  }

  Future<void> _openCommitSheet(List<GitFileChange> files, String aiCommitPrompt) async {
    final input = await showGitCommitSheet(
      context,
      branch: _status?.branch ?? '',
      files: files,
    );
    if (input == null || !mounted) return;
    if (input.delegateToAi) {
      Navigator.of(context).pop(aiCommitPrompt);
      return;
    }
    try {
      final res = await widget.client.commitSessionGitChanges(
        widget.session.id,
        expectedTarget: widget.session.sendTarget,
        message: input.message,
        paths: input.paths,
        stageAll: input.stageAll,
      );
      if (!mounted) return;
      AppPreferences.instance.hapticMedium();
      setState(() {
        _status = res.status;
        _diffCache.clear();
        _expanded.clear();
      });
      final hashPart = res.commitHash.isNotEmpty ? ' (${res.commitHash})' : '';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(S.t('已提交至本地仓库$hashPart', 'Committed locally$hashPart')),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
      );
    }
  }

  Widget _buildActionBar(AppPalette p, List<GitFileChange> files) {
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
