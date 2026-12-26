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

Future<GitCommitInput?> showGitCommitSheet(
  BuildContext context, {
  required String branch,
  required List<GitFileChange> files,
}) {
  return showModalBottomSheet<GitCommitInput>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => _GitCommitSheet(branch: branch, files: files),
  );
}

class _GitCommitSheet extends StatefulWidget {
  const _GitCommitSheet({required this.branch, required this.files});

  final String branch;
  final List<GitFileChange> files;

  @override
  State<_GitCommitSheet> createState() => _GitCommitSheetState();
}

class _GitCommitSheetState extends State<_GitCommitSheet> {
  late final Set<String> _selected = widget.files.map((f) => f.path).toSet();
  late final TextEditingController _msgCtrl = TextEditingController(
    text: suggestCommitMessage(widget.files),
  );

  @override
  void dispose() {
    _msgCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final bottom = MediaQuery.viewInsetsOf(context).bottom;
    final selectedFiles = widget.files.where((f) => _selected.contains(f.path)).toList();
    final canCommit = selectedFiles.isNotEmpty && _msgCtrl.text.trim().isNotEmpty;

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
            onChanged: (_) => setState(() {}),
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
          ConstrainedBox(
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
                    onChanged: (v) => setState(() {
                      final suggested = _msgCtrl.text == suggestCommitMessage(selectedFiles);
                      if (v == true) {
                        _selected.add(f.path);
                      } else {
                        _selected.remove(f.path);
                      }
                      if (suggested) {
                        _msgCtrl.text = suggestCommitMessage(
                          widget.files.where((row) => _selected.contains(row.path)).toList(),
                        );
                      }
                    }),
                    title: Text(
                      f.displayPath,
                      style: TextStyle(color: p.textPrimary, fontSize: 12.5),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Text(
            S.t('安全提示：仅执行本地 git commit，不会自动 git push。',
                'Safe mode: commits locally only and never auto-pushes.'),
            style: TextStyle(color: p.textSecondary, fontSize: 11.5),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              OutlinedButton(
                onPressed: selectedFiles.length != widget.files.length ? null : () => Navigator.of(context).pop(
                  const GitCommitInput(message: '', paths: [], stageAll: true, delegateToAi: true),
                ),
                child: Text(S.t('交由 AI 提交', 'Ask AI')),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton.icon(
                  onPressed: canCommit
                      ? () => Navigator.of(context).pop(
                            GitCommitInput(
                              message: _msgCtrl.text.trim(),
                              paths: selectedFiles.map((f) => f.path).toList(),
                              stageAll: selectedFiles.length == widget.files.length,
                            ),
                          )
                      : null,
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
