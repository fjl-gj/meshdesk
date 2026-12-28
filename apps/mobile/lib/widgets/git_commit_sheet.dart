import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../models/bridge_models.dart';

class GitCommitInput {
  const GitCommitInput({
    required this.message,
    required this.paths,
    required this.stageAll,
    this.delegateToAi = false,
  });

  final String message;
  final List<String> paths;
  final bool stageAll;
  final bool delegateToAi;
}

String suggestCommitMessage(List<GitFileChange> files) {
  if (files.isEmpty) return '';
  final names = files.take(2).map((f) => f.path.split('/').last).join(', ');
  if (files.length == 1) {
    final f = files.first;
    final verb = f.status == 'A' || f.status == '?' ? 'add' : (f.status == 'D' ? 'remove' : 'update');
    return 'chore: $verb $names';
  }
  return 'chore: update ${files.length} files ($names${files.length > 2 ? ', ...' : ''})';
}

ModalBottomSheetRoute<GitCommitInput> gitCommitSheetRoute(
  BuildContext context, {
  required String branch,
  required List<GitFileChange> files,
  required GitReplacements replacements,
  required String? message,
  required ValueChanged<String> onEdit,
  required bool reviewFiles,
}) {
  final labels = MaterialLocalizations.of(context);
  return ModalBottomSheetRoute<GitCommitInput>(
    capturedThemes: InheritedTheme.capture(from: context, to: Navigator.of(context).context),
    barrierLabel: labels.scrimLabel,
    barrierOnTapHint: labels.scrimOnTapHint(labels.bottomSheetLabel),
    modalBarrierColor: Theme.of(context).bottomSheetTheme.modalBarrierColor,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => _GitCommitSheet(
      branch: branch,
      files: files,
      replacements: replacements,
      message: message,
      onEdit: onEdit,
      reviewFiles: reviewFiles,
    ),
  );
}

class _GitCommitSheet extends StatefulWidget {
  const _GitCommitSheet({
    required this.branch,
    required this.files,
    required this.replacements,
    required this.message,
    required this.onEdit,
    required this.reviewFiles,
  });

  final String branch;
  final List<GitFileChange> files;
  final GitReplacements replacements;
  final String? message;
  final ValueChanged<String> onEdit;
  final bool reviewFiles;

  @override
  State<_GitCommitSheet> createState() => _GitCommitSheetState();
}

class _GitCommitSheetState extends State<_GitCommitSheet> {
  // Never carry a selection or a generated suggestion across a refresh.
  late final Set<String> _selected = widget.reviewFiles ? {} : widget.files.map((f) => f.path).toSet();
  late bool _edited = widget.message != null;
  bool _reviewSelection = false;
  late final TextEditingController _msgCtrl = TextEditingController(
    text: widget.message ?? suggestCommitMessage(_selectedFiles),
  );

  List<GitFileChange> get _selectedFiles =>
      widget.files.where((f) => _selected.contains(f.path)).toList();

  bool _canDelegate(List<GitFileChange> files) =>
      files.isNotEmpty && files.length == widget.files.length &&
      !files.any((f) => widget.replacements.contains(f.path));

  void _confirm(List<GitFileChange> displayed, {bool delegateToAi = false}) {
    // Checkbox callbacks can run after build and before this tap, in the same frame.
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    final files = _selectedFiles;
    final message = _msgCtrl.text.trim();
    if (files.isEmpty || widget.replacements.hasPartialGroup(_selected)) return;
    if (delegateToAi ? !_canDelegate(files) : message.isEmpty) return;
    // A removal can take effect immediately. Never add an unseen path, even
    // if another checkbox was cleared and the total count stayed the same.
    if (!displayed.map((f) => f.path).toSet().containsAll(_selected)) {
      setState(() => _reviewSelection = true);
      return;
    }
    Navigator.of(context).pop(GitCommitInput(
      message: delegateToAi ? '' : message,
      paths: delegateToAi ? const [] : files.map((f) => f.path).toList(),
      stageAll: files.length == widget.files.length,
      delegateToAi: delegateToAi,
    ));
  }

  @override
  void dispose() {
    _msgCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final bottom = MediaQuery.viewInsetsOf(context).bottom;
    final selectedFiles = _selectedFiles;
    final partial = widget.replacements.hasPartialGroup(_selected);
    final canCommit = !partial && selectedFiles.isNotEmpty && _msgCtrl.text.trim().isNotEmpty;
    final hasReplacement = selectedFiles.any((f) => widget.replacements.contains(f.path));

    return Ink(
      padding: EdgeInsets.fromLTRB(16, 14, 16, bottom + MediaQuery.paddingOf(context).bottom + 14),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(LucideIcons.gitCommitHorizontal, size: 18, color: p.brandStart),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  S.t('本地 Git 提交', 'Local Git Commit'),
                  style: TextStyle(color: p.textPrimary, fontSize: 16, fontWeight: FontWeight.w700),
                ),
              ),
              if (widget.branch.isNotEmpty)
                Text(widget.branch, style: TextStyle(color: p.textSecondary, fontSize: 12)),
            ],
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _msgCtrl,
            maxLines: 3,
            minLines: 2,
            onChanged: (text) {
              widget.onEdit(text);
              setState(() => _edited = true);
            },
            style: TextStyle(color: p.textPrimary, fontSize: 14),
            decoration: InputDecoration(
              hintText: S.t('输入提交说明（例如 feat: 优化语音交互）', 'Enter commit message'),
              filled: true,
              fillColor: p.surfaceElevated,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: p.border),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: p.border),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Flexible(child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 160),
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final f in widget.files)
                  CheckboxListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    visualDensity: VisualDensity.compact,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: _selected.contains(f.path),
                    onChanged: (_) => setState(() {
                      // Multiple taps can arrive before CheckboxListTile rebuilds.
                      _reviewSelection = false;
                      if (!_selected.remove(f.path)) _selected.add(f.path);
                      if (!_edited) {
                        _msgCtrl.text = suggestCommitMessage(_selectedFiles);
                      }
                    }),
                    title: Text(
                      f.displayPath,
                      style: TextStyle(color: p.textPrimary, fontSize: 12.5),
                    ),
                    secondary: widget.replacements.contains(f.path)
                        ? Icon(LucideIcons.link, size: 15, color: p.textSecondary)
                        : null,
                  ),
              ],
            ),
          )),
          const SizedBox(height: 6),
          Text(
            _reviewSelection
                ? S.t('已选文件有变化，请核对后再次提交。', 'Selection changed. Review the files and confirm again.')
                : widget.reviewFiles && selectedFiles.isEmpty
                ? S.t('列表已更新，请重新勾选要提交的文件。', 'The list was refreshed. Select files again.')
                : hasReplacement
                ? S.t('文件与目录互换，请同时勾选或取消同一路径下的关联项。',
                    'Select or clear each file/directory replacement as a group.')
                : S.t('仅提交到本地仓库，不会自动推送。', 'Commits locally without pushing.'),
            style: TextStyle(color: partial || _reviewSelection ? p.danger : p.textSecondary, fontSize: 11.5),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              OutlinedButton(
                onPressed: _canDelegate(selectedFiles) ? () => _confirm(selectedFiles, delegateToAi: true) : null,
                child: Text(S.t('交由 AI 提交', 'Ask AI')),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton.icon(
                  onPressed: canCommit ? () => _confirm(selectedFiles) : null,
                  icon: const Icon(LucideIcons.check, size: 15),
                  label: Text(S.t('提交 (${selectedFiles.length} 文件)', 'Commit (${selectedFiles.length})')),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
