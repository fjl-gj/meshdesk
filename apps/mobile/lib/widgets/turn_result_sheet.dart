import 'package:material_ui/material_ui.dart';

import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../models/bridge_models.dart';
import '../services/local_preview_proxy.dart';
import '../services/task_outcome.dart';
import '../services/turn_review.dart';

sealed class ReviewDestination {
  const ReviewDestination();
}

class ReviewDiff extends ReviewDestination {
  const ReviewDiff();
}

class ReviewFile extends ReviewDestination {
  const ReviewFile(this.file);
  final ArtifactItem file;
}

class ReviewWeb extends ReviewDestination {
  const ReviewWeb(this.url);
  final String url;
}

/// Opened from the selected answer. It never starts a network request.
/// The chat route revalidates any selected destination after closing.
class TurnResultSheet extends StatelessWidget {
  const TurnResultSheet({
    super.key,
    required this.review,
    required this.files,
    required this.steps,
    required this.canControl,
    required this.current,
    this.acceptanceKey,
  });

  final TurnReview? review;
  final List<ArtifactItem> files;
  final List<SavedToolStep> steps;
  final bool canControl;
  final bool Function() current;
  final String? acceptanceKey;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final data = review;
    return FractionallySizedBox(
      heightFactor: .92,
      child: Material(
        color: p.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        clipBehavior: Clip.antiAlias,
        child: SafeArea(
          top: false,
          child: Column(
            children: [
              const SizedBox(height: 10),
              Container(
                width: 34,
                height: 4,
                decoration: BoxDecoration(color: p.border, borderRadius: BorderRadius.circular(4)),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 2, 8, 2),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        S.t('核对结果', 'Review result'),
                        style: TextStyle(color: p.textPrimary, fontSize: 18, fontWeight: FontWeight.w700),
                      ),
                    ),
                    CloseButton(color: p.textSecondary),
                  ],
                ),
              ),
              Expanded(
                child: data == null
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(
                            S.t('会话或权限已变化，请返回会话重新核对。', 'Session or access changed. Reopen this reply.'),
                            style: TextStyle(color: p.textSecondary),
                          ),
                        ),
                      )
                    : _body(context, p, data),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _body(BuildContext context, AppPalette p, TurnReview data) {
    final answer = data.answer;
    final summary = answer.content.trim().split('\n').first.trimRight();
    final time = answer.createdAt.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    final when = '${two(time.month)}/${two(time.day)}  ${two(time.hour)}:${two(time.minute)}';
    final (status, color, icon) = switch (data.execution) {
      TaskOutcome.succeeded => (
        S.t('执行成功', 'Execution succeeded'),
        p.onlineGreen,
        Icons.check_circle_outline,
      ),
      TaskOutcome.failed => (S.t('执行失败', 'Execution failed'), p.danger, Icons.error_outline),
      TaskOutcome.cancelled => (S.t('已中断', 'Interrupted'), p.amber, Icons.stop_circle_outlined),
      TaskOutcome.rejected => (S.t('已拒绝', 'Rejected'), p.amber, Icons.block_outlined),
      TaskOutcome.unknown => (
        S.t('缺少本轮执行回执', 'No verified result for this turn'),
        p.amber,
        Icons.help_outline,
      ),
    };
    final secondary = TextStyle(color: p.textSecondary, fontSize: 12.5, height: 1.5);
    final label = TextStyle(color: p.textPrimary, fontSize: 14, fontWeight: FontWeight.w600);
    final urls = canControl
        ? LocalhostPreviewTarget.extractFromText(answer.content)
        : const <LocalhostPreviewTarget>[];

    Widget section(String title) => Padding(
      padding: const EdgeInsets.only(top: 18, bottom: 6),
      child: Text(title, style: label),
    );
    Widget divider() => Divider(height: 1, color: p.border);
    Widget link(IconData icon, String title, String caption, ReviewDestination to) => InkWell(
      onTap: () {
        if (current()) Navigator.of(context).pop(to);
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 9),
        child: Row(
          children: [
            Icon(icon, size: 19, color: p.brandStart),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: label, overflow: TextOverflow.ellipsis, maxLines: 2),
                  Text(caption, style: secondary, overflow: TextOverflow.ellipsis, maxLines: 2),
                ],
              ),
            ),
            Icon(Icons.chevron_right_rounded, size: 20, color: p.textSecondary),
          ],
        ),
      ),
    );

    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 10,
          runSpacing: 4,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 18, color: color),
                const SizedBox(width: 7),
                Flexible(
                  child: Text(status, style: label.copyWith(color: color)),
                ),
              ],
            ),
            Text(when, style: secondary),
          ],
        ),
        const SizedBox(height: 10),
        Text(
          summary,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: p.textPrimary, fontSize: 15, height: 1.55),
        ),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          shape: const Border(),
          collapsedShape: const Border(),
          childrenPadding: const EdgeInsets.only(bottom: 14),
          expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
          title: Text(S.t('查看本轮原文', 'View original turn'), style: label.copyWith(color: p.brandStart)),
          children: [
            if (answer.runId.isNotEmpty)
              SelectableText(S.t('任务编号  ${answer.runId}', 'Run ID  ${answer.runId}'), style: secondary),
            const SizedBox(height: 6),
            if (data.question case final question?) ...[
              Text(S.t('提问', 'Prompt'), style: secondary),
              SelectableText(question.content),
            ] else
              Text(S.t('未找到能对应本轮的提问。', 'No matching prompt in the loaded history.'), style: secondary),
            const SizedBox(height: 10),
            Text(S.t('回复', 'Reply'), style: secondary),
            SelectableText(answer.content),
          ],
        ),
        divider(),
        section(S.t('交付核验', 'Delivery checks')),
        Text(
          S.t('尚无测试、提交、推送、CI 或发布的独立回执。', 'No separate receipts for tests, commit, push, CI or release.'),
          style: secondary,
        ),
        if (acceptanceKey case final key?)
          _LocalReviewMark(key: ValueKey(key), storageKey: key, current: current)
        else
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Text(S.t('人工验收未确认', 'Manual acceptance unconfirmed'), style: secondary),
          ),
        divider(),
        section(S.t('本轮证据', 'Turn evidence')),
        if (steps.isEmpty)
          Text(S.t('没有工具记录或独立测试输出。', 'No tool history or separate test output.'), style: secondary)
        else
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            shape: const Border(),
            collapsedShape: const Border(),
            expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
            title: Text(S.t('工具记录 · ${steps.length}', 'Tool history · ${steps.length}'), style: label),
            subtitle: Text(
              S.t('仅供核对执行过程，未提供独立测试输出。', 'Execution summaries only. No separate test output.'),
              style: secondary,
            ),
            children: [
              for (final step in steps)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(step.toolName, style: label),
                      if (step.summary.isNotEmpty) SelectableText(step.summary, style: secondary),
                    ],
                  ),
                ),
            ],
          ),
        for (final url in urls)
          link(
            Icons.language_rounded,
            S.t('预览网页 · ${url.port}', 'Web preview · ${url.port}'),
            S.t('打开回复中提到的电脑端页面', 'Open the page on your computer'),
            ReviewWeb(url.rawUrl),
          ),
        section(S.t('当前项目与会话', 'Current project and session')),
        if (canControl)
          link(
            Icons.difference_outlined,
            S.t('查看 Git 差异', 'View Git diff'),
            S.t('当前工作树，可能包含其他轮次的修改', 'Live worktree, including changes from other turns'),
            const ReviewDiff(),
          )
        else
          Text(
            S.t('需电脑端授权控制才能打开 Git 或网页。', 'Host control is required for Git and web previews.'),
            style: secondary,
          ),
        if (files.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(S.t('会话暂无可预览文件。', 'No previewable files for this session.'), style: secondary),
          )
        else ...[
          Text(
            S.t(
              '会话文件 · ${files.length}，可能包含其他轮次的文件',
              'Session files · ${files.length}, possibly from other turns',
            ),
            style: secondary,
          ),
          for (final file in files)
            link(
              Icons.insert_drive_file_outlined,
              file.name,
              '${file.sizeLabel} · ${file.path}',
              ReviewFile(file),
            ),
        ],
      ],
    );
  }
}

class _LocalReviewMark extends StatefulWidget {
  const _LocalReviewMark({super.key, required this.storageKey, required this.current});
  final String storageKey;
  final bool Function() current;

  @override
  State<_LocalReviewMark> createState() => _LocalReviewMarkState();
}

class _LocalReviewMarkState extends State<_LocalReviewMark> {
  bool? _accepted;
  bool _busy = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _read();
  }

  Future<void> _read() async {
    try {
      final value = await TurnReview.accepted(widget.storageKey);
      if (mounted) setState(() => _accepted = value);
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  Future<void> _toggle() async {
    if (_busy || !widget.current()) return;
    if (_accepted == null) return _read();
    final value = !_accepted!;
    setState(() => _busy = true);
    var saved = false;
    try {
      saved = await TurnReview.setAccepted(widget.storageKey, value, () => mounted && widget.current());
    } catch (_) {
      saved = false;
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _failed = !saved;
      if (saved) _accepted = value;
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        spacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _accepted == true ? S.t('已人工验收', 'Accepted manually') : S.t('人工验收', 'Manual acceptance'),
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: p.textPrimary),
              ),
              Text(
                _failed
                    ? S.t('本机记录失败，请重试', 'Local storage unavailable. Retry.')
                    : S.t('仅保存在这台手机', 'On this phone only'),
                style: TextStyle(fontSize: 12, color: _failed ? p.danger : p.textSecondary),
              ),
            ],
          ),
          TextButton(
            onPressed: _busy || (_accepted == null && !_failed) ? null : _toggle,
            child: Text(
              _accepted == null && _failed
                  ? S.t('重试', 'Retry')
                  : _accepted == true
                  ? S.t('撤销标记', 'Undo mark')
                  : S.t('标为已验收', 'Mark accepted'),
            ),
          ),
        ],
      ),
    );
  }
}
