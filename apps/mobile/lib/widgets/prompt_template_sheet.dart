import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../services/app_preferences.dart';
import '../services/prompt_template_store.dart';

Future<void> showPromptTemplateSheet(
  BuildContext context, {
  ValueChanged<String>? onSend,
  ValueChanged<String>? onInsert,
}) async {
  await PromptTemplateStore.instance.ensureLoaded();
  if (!context.mounted) return;
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: context.palette.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (_) => _PromptTemplateSheet(onSend: onSend, onInsert: onInsert),
  );
}

class _PromptTemplateSheet extends StatefulWidget {
  const _PromptTemplateSheet({this.onSend, this.onInsert});

  final ValueChanged<String>? onSend;
  final ValueChanged<String>? onInsert;

  @override
  State<_PromptTemplateSheet> createState() => _PromptTemplateSheetState();
}

class _PromptTemplateSheetState extends State<_PromptTemplateSheet> {
  bool _manageMode = false;

  bool get _hasTriggers => widget.onSend != null || widget.onInsert != null;

  @override
  void initState() {
    super.initState();
    _manageMode = !_hasTriggers;
  }

  Future<void> _openEditor([PromptTemplate? existing]) async {
    final titleCtrl = TextEditingController(text: existing?.title ?? '');
    final promptCtrl = TextEditingController(text: existing?.prompt ?? '');
    var autoSend = existing?.autoSend ?? true;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text(existing == null
              ? S.t('新建快捷指令', 'New Prompt Template')
              : S.t('编辑快捷指令', 'Edit Prompt Template')),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: titleCtrl,
                  decoration: InputDecoration(
                    labelText: S.t('简称（显示在快捷栏）', 'Short Label'),
                    hintText: S.t('例如：代码审查', 'e.g. Code Review'),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: promptCtrl,
                  minLines: 3,
                  maxLines: 6,
                  decoration: InputDecoration(
                    labelText: S.t('完整指令内容', 'Prompt Content'),
                    hintText: S.t('输入可复用的指令提示词...', 'Reusable prompt text...'),
                    alignLabelWithHint: true,
                  ),
                ),
                const SizedBox(height: 8),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(S.t('点击直接发送', 'Auto-send on tap'),
                      style: const TextStyle(fontSize: 13.5)),
                  subtitle: Text(
                    autoSend
                        ? S.t('关闭后点击仅填入输入框，方便补充上下文', 'Disable to insert into input box first')
                        : S.t('点击后填入输入框，由你补充后再发', 'Inserts text into composer before sending'),
                    style: const TextStyle(fontSize: 11.5),
                  ),
                  value: autoSend,
                  onChanged: (v) => setLocal(() => autoSend = v),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(S.t('取消', 'Cancel')),
            ),
            FilledButton(
              onPressed: () {
                if (titleCtrl.text.trim().isEmpty || promptCtrl.text.trim().isEmpty) {
                  return;
                }
                Navigator.of(ctx).pop(true);
              },
              child: Text(S.t('保存', 'Save')),
            ),
          ],
        ),
      ),
    );
    if (saved == true) {
      if (existing == null) {
        await PromptTemplateStore.instance.add(
          title: titleCtrl.text,
          prompt: promptCtrl.text,
          autoSend: autoSend,
        );
      } else {
        await PromptTemplateStore.instance.update(existing.copyWith(
          title: titleCtrl.text.trim(),
          prompt: promptCtrl.text.trim(),
          autoSend: autoSend,
        ));
      }
      AppPreferences.instance.hapticLight();
    }
    titleCtrl.dispose();
    promptCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final maxH = MediaQuery.of(context).size.height * 0.72;

    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxH),
        child: ListenableBuilder(
          listenable: PromptTemplateStore.instance,
          builder: (context, _) {
            final items = PromptTemplateStore.instance.templates;
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(height: 10),
                Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: p.border,
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 10, 8),
                  child: Row(
                    children: [
                      Icon(LucideIcons.sparkles, size: 17, color: p.brandStart),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          S.t('快捷指令模板 (${items.length})', 'Prompt Templates (${items.length})'),
                          style: TextStyle(
                            color: p.textPrimary,
                            fontSize: 15.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (_hasTriggers)
                        TextButton(
                          onPressed: () => setState(() => _manageMode = !_manageMode),
                          child: Text(_manageMode
                              ? S.t('完成', 'Done')
                              : S.t('管理', 'Manage')),
                        ),
                      IconButton(
                        tooltip: S.t('新建模板', 'Add template'),
                        onPressed: () => _openEditor(),
                        icon: Icon(LucideIcons.plus, size: 19, color: p.brandStart),
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, color: p.border),
                Flexible(
                  child: items.isEmpty
                      ? Padding(
                          padding: const EdgeInsets.all(28),
                          child: Text(
                            S.t('暂无快捷指令，点右上角 + 添加或恢复默认', 'No templates yet'),
                            style: TextStyle(color: p.textSecondary, fontSize: 13),
                          ),
                        )
                      : _manageMode
                          ? ListView.separated(
                              shrinkWrap: true,
                              padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                              itemCount: items.length,
                              separatorBuilder: (_, _) => const SizedBox(height: 8),
                              itemBuilder: (_, i) =>
                                  _buildManageTile(p, items[i], i, items.length),
                            )
                          : ListView.separated(
                              shrinkWrap: true,
                              padding: const EdgeInsets.fromLTRB(12, 10, 12, 16),
                              itemCount: items.length,
                              separatorBuilder: (_, _) => const SizedBox(height: 8),
                              itemBuilder: (_, i) => _buildTriggerCard(p, items[i]),
                            ),
                ),
                if (_manageMode)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          S.t('点击箭头可调整快捷栏顺序', 'Tap arrows to reorder'),
                          style: TextStyle(color: p.textSecondary, fontSize: 11.5),
                        ),
                        TextButton.icon(
                          onPressed: () async {
                            await PromptTemplateStore.instance.resetDefaults();
                            AppPreferences.instance.hapticLight();
                          },
                          icon: const Icon(LucideIcons.rotateCcw, size: 14),
                          label: Text(S.t('恢复默认', 'Reset')),
                        ),
                      ],
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildTriggerCard(AppPalette p, PromptTemplate t) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
      decoration: BoxDecoration(
        color: p.surfaceElevated,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: p.border),
      ),
      child: Row(
        children: [
          Expanded(
            child: InkWell(
              onTap: () {
                AppPreferences.instance.hapticLight();
                Navigator.of(context).pop();
                if (t.autoSend && widget.onSend != null) {
                  widget.onSend!(t.prompt);
                } else {
                  widget.onInsert?.call(t.prompt);
                }
              },
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        t.title,
                        style: TextStyle(
                          color: p.textPrimary,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                        decoration: BoxDecoration(
                          color: (t.autoSend ? p.brandStart : p.directAccent)
                              .withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          t.autoSend ? S.t('直发', 'Send') : S.t('填入', 'Insert'),
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
                            color: t.autoSend ? p.brandStart : p.directAccent,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    t.prompt,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: p.textSecondary, fontSize: 12),
                  ),
                ],
              ),
            ),
          ),
          if (widget.onInsert != null)
            IconButton(
              tooltip: S.t('填入输入框', 'Insert'),
              visualDensity: VisualDensity.compact,
              onPressed: () {
                AppPreferences.instance.hapticLight();
                Navigator.of(context).pop();
                widget.onInsert!(t.prompt);
              },
              icon: Icon(LucideIcons.cornerDownLeft, size: 16, color: p.textSecondary),
            ),
        ],
      ),
    );
  }

  Widget _buildManageTile(AppPalette p, PromptTemplate t, int index, int total) {
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 8, 4, 8),
      decoration: BoxDecoration(
        color: p.surfaceElevated,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: p.border),
      ),
      child: Row(
        children: [
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              InkWell(
                onTap: index == 0
                    ? null
                    : () {
                        AppPreferences.instance.hapticLight();
                        PromptTemplateStore.instance.reorder(index, index - 1);
                      },
                child: Icon(
                  LucideIcons.chevronUp,
                  size: 16,
                  color: index == 0 ? p.border : p.textSecondary,
                ),
              ),
              InkWell(
                onTap: index >= total - 1
                    ? null
                    : () {
                        AppPreferences.instance.hapticLight();
                        PromptTemplateStore.instance.reorder(index, index + 2);
                      },
                child: Icon(
                  LucideIcons.chevronDown,
                  size: 16,
                  color: index >= total - 1 ? p.border : p.textSecondary,
                ),
              ),
            ],
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  t.title,
                  style: TextStyle(
                    color: p.textPrimary,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  t.prompt,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: p.textSecondary, fontSize: 11.5),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: S.t('编辑', 'Edit'),
            visualDensity: VisualDensity.compact,
            onPressed: () => _openEditor(t),
            icon: Icon(LucideIcons.pencil, size: 15, color: p.textSecondary),
          ),
          IconButton(
            tooltip: S.t('删除', 'Delete'),
            visualDensity: VisualDensity.compact,
            onPressed: () {
              AppPreferences.instance.hapticLight();
              PromptTemplateStore.instance.remove(t.id);
            },
            icon: Icon(LucideIcons.trash2, size: 15, color: p.danger),
          ),
        ],
      ),
    );
  }
}
