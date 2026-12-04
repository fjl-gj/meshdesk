import 'package:material_ui/material_ui.dart';
import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../models/bridge_models.dart';
import 'gradient_button.dart';

class CreateSessionInput {
  const CreateSessionInput({
    required this.providerId,
    required this.title,
    required this.workdir,
  });

  final String providerId;
  final String title;
  final String workdir;
}

class CreateSessionSheet extends StatefulWidget {
  const CreateSessionSheet({
    super.key,
    required this.providers,
    this.defaultWorkdir = '',
    this.lockedProjectName,
    this.initialProviderId,
  });

  final List<AgentProviderInfo> providers;
  final String defaultWorkdir;
  final String? lockedProjectName;
  final String? initialProviderId;

  @override
  State<CreateSessionSheet> createState() => _CreateSessionSheetState();
}

class _CreateSessionSheetState extends State<CreateSessionSheet> {
  late String _selectedId;
  final _titleCtrl = TextEditingController();
  late final TextEditingController _workdirCtrl;

  @override
  void initState() {
    super.initState();
    final preferred = widget.initialProviderId;
    final hasPreferred = preferred != null &&
        widget.providers.any((p) => p.id == preferred && p.available);
    final firstAvailable = widget.providers.where((p) => p.available).firstOrNull;
    _selectedId = hasPreferred
        ? preferred
        : (firstAvailable?.id ??
            (widget.providers.isNotEmpty ? widget.providers.first.id : 'codex'));
    _workdirCtrl = TextEditingController(text: widget.defaultWorkdir);
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _workdirCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final bottom = MediaQuery.of(context).viewInsets.bottom;

    final locked = (widget.lockedProjectName ?? '').trim().isNotEmpty;
    return Container(
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      padding: EdgeInsets.fromLTRB(20, 18, 20, bottom + 22),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            locked
                ? S.t('在 ${widget.lockedProjectName} 新建对话', 'New Chat in ${widget.lockedProjectName}')
                : S.t('新建会话', 'New Session'),
            style: TextStyle(
              color: p.textPrimary,
              fontSize: 17,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final prov in widget.providers) _providerChip(p, prov),
            ],
          ),
          if (!locked) ...[
            const SizedBox(height: 14),
            TextField(
              controller: _workdirCtrl,
              decoration: InputDecoration(
                labelText: S.t('电脑项目目录', 'Project Directory on Host'),
                hintText: S.t(r'如：E:\apps\my-project', r'e.g. /home/user/my-project'),
              ),
            ),
          ],
          const SizedBox(height: 12),
          TextField(
            controller: _titleCtrl,
            decoration: InputDecoration(
              labelText: S.t('会话标题（可留空）', 'Session Title (Optional)'),
              hintText: S.t('留空将自动使用首条消息作为标题', 'Leave blank to use your first message'),
            ),
          ),
          const SizedBox(height: 18),
          GradientActionButton(
            label: S.t('开始对话', 'Start Chat'),
            icon: Icons.bolt_rounded,
            height: 46,
            onTap: () => Navigator.of(context).pop(
              CreateSessionInput(
                providerId: _selectedId,
                title: _titleCtrl.text.trim(),
                workdir: _workdirCtrl.text.trim(),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _providerChip(AppPalette p, AgentProviderInfo prov) {
    final active = _selectedId == prov.id;
    final accent = prov.available ? p.brandStart : p.textSecondary;
    return GestureDetector(
      onTap: prov.available ? () => setState(() => _selectedId = prov.id) : null,
      child: Opacity(
        opacity: prov.available ? 1 : 0.45,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(
            color: active ? accent.withValues(alpha: 0.16) : p.surfaceElevated,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: active ? accent : p.border),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: prov.available ? p.onlineGreen : p.textSecondary,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 7),
              Text(
                prov.available
                    ? prov.name
                    : S.t('${prov.name} (未装)', '${prov.name} (Not Installed)'),
                style: TextStyle(
                  color: active ? accent : p.textPrimary,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
