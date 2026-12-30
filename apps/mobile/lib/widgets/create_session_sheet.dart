import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../models/bridge_models.dart';
import 'agent_brand_logo.dart';
import 'agent_portrait.dart';
import 'gradient_button.dart';
import 'session_row_tile.dart';

class CreateSessionInput {
  const CreateSessionInput({
    required this.providerId,
    required this.title,
    required this.workdir,
    this.model = '',
    this.reasoningEffort = '',
    this.originForm,
  });

  final String providerId;
  final String title;
  final String workdir;
  final String model;
  final String reasoningEffort;
  final String? originForm;
}

class CreateProjectOption {
  const CreateProjectOption({required this.name, required this.workdir});

  final String name;
  final String workdir;
}

class CreateSessionSheet extends StatefulWidget {
  const CreateSessionSheet({
    super.key,
    required this.providers,
    this.defaultWorkdir = '',
    this.lockedProjectName,
    this.initialProviderId,
    this.lockedOriginForm,
    this.recentProjects = const [],
  });

  final List<AgentProviderInfo> providers;
  final String defaultWorkdir;
  final String? lockedProjectName;
  final String? initialProviderId;
  final String? lockedOriginForm;
  final List<CreateProjectOption> recentProjects;

  @override
  State<CreateSessionSheet> createState() => _CreateSessionSheetState();
}

class _CreateSessionSheetState extends State<CreateSessionSheet> {
  late String _selectedId;
  String _selectedModel = '';
  String _selectedEffort = '';
  final _titleCtrl = TextEditingController();
  final _titleFocus = FocusNode();
  late final TextEditingController _workdirCtrl;
  bool _showUnavailable = false;
  bool _showTitleInput = false;
  bool _editFolder = false;
  String? _originChoice;
  String? get _lockedOrigin =>
      widget.lockedOriginForm?.trim().isNotEmpty == true ? widget.lockedOriginForm!.trim() : null;
  bool get _fixedProvider =>
      widget.initialProviderId != null &&
      (_lockedOrigin != null || widget.lockedProjectName != null);

  @override
  void initState() {
    super.initState();
    final preferred = widget.initialProviderId;
    final hasPreferred =
        preferred != null && widget.providers.any((p) => p.id == preferred && p.available);
    final firstAvailable = widget.providers.where((p) => p.available).firstOrNull;
    _selectedId = _fixedProvider || hasPreferred
        ? preferred!
        : (firstAvailable?.id ??
              (widget.providers.isNotEmpty ? widget.providers.first.id : 'codex'));
    _syncDefaultModelFor(_selectedId);
    _workdirCtrl = TextEditingController(text: widget.defaultWorkdir);
  }

  AgentProviderInfo? _providerById(String id) {
    for (final p in widget.providers) {
      if (p.id == id) return p;
    }
    return null;
  }

  List<ModelOption> get _activeModels => _providerById(_selectedId)?.models ?? const [];

  ModelOption? get _activeModelOption {
    for (final m in _activeModels) {
      if (m.id == _selectedModel) return m;
    }
    return _activeModels.isNotEmpty ? _activeModels.first : null;
  }

  void _syncDefaultModelFor(String providerId) {
    _originChoice = null;
    final models = _providerById(providerId)?.models ?? const [];
    final first = models.isNotEmpty ? models.first : null;
    _selectedModel = first?.id ?? '';
    _syncDefaultEffortFor(first);
  }

  void _syncDefaultEffortFor(ModelOption? opt) {
    if (opt == null || opt.reasoningLevels.isEmpty) {
      _selectedEffort = '';
      return;
    }
    _selectedEffort =
        opt.defaultReasoning.isNotEmpty && opt.reasoningLevels.contains(opt.defaultReasoning)
        ? opt.defaultReasoning
        : opt.reasoningLevels.first;
  }

  void _selectProvider(String id) {
    if (_selectedId == id) return;
    setState(() {
      _selectedId = id;
      _syncDefaultModelFor(id);
    });
  }

  @override
  void dispose() {
    _titleFocus.dispose();
    _titleCtrl.dispose();
    _workdirCtrl.dispose();
    super.dispose();
  }

  List<AgentProviderInfo> get _availableProviders =>
      widget.providers.where((p) => p.available).toList();

  List<AgentProviderInfo> get _unavailableProviders =>
      widget.providers.where((p) => !p.available).toList();

  String get _selectedShortName => providerShortLabel(_selectedId);

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final viewInsets = MediaQuery.viewInsetsOf(context).bottom;
    final safeBottom = MediaQuery.paddingOf(context).bottom;
    final locked = (widget.lockedProjectName ?? '').trim().isNotEmpty;
    final avail = _availableProviders;
    final unavail = _unavailableProviders;
    final selected = _providerById(_selectedId);
    final origin = _lockedOrigin ?? _originChoice;
    final ready = selected?.supports(origin) == true;
    final origins = [
      if (selected?.hasCli == true) 'cli',
      if (selected?.hasDesktop == true) 'desktop',
    ];
    final effectiveOrigin = origin ?? (origins.length == 1 ? origins.single : null);
    final canStart = ready && _workdirCtrl.text.trim().isNotEmpty;
    final guide = canStart && !_showTitleInput && viewInsets == 0;
    String originLabel(String? id) => switch (id) {
      'cli' => 'CLI',
      'desktop' => S.t('桌面端', 'Desktop'),
      _ => S.t('跟随电脑设置', 'Computer default'),
    };

    final keyboard = viewInsets > 0;
    final writingTitle = keyboard && _showTitleInput && _titleFocus.hasFocus;
    final folderText = _workdirCtrl.text.trim().replaceAll('\\', '/');
    final tail = folderText.split('/').where((part) => part.isNotEmpty).toList();
    final summary = [
      _selectedShortName,
      if (effectiveOrigin != null) originLabel(effectiveOrigin),
      if (_activeModelOption != null) _activeModelOption!.name,
    ].where((part) => part.isNotEmpty).join(' · ');
    final shortFolder = tail.length > 2 ? '…/${tail[tail.length - 2]}/${tail.last}' : folderText;
    final titleContext = Row(
      children: [
        AgentBrandLogo(providerId: _selectedId, size: 25),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                summary,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: p.textPrimary),
              ),
              if (shortFolder.isNotEmpty)
                Text(
                  shortFolder,
                  style: TextStyle(fontSize: 12, color: p.textSecondary),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
            ],
          ),
        ),
        TextButton(onPressed: () => _titleFocus.unfocus(), child: Text(S.t('更改', 'Change'))),
      ],
    );
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final width = MediaQuery.sizeOf(context).width;
    final screenHeight = MediaQuery.sizeOf(context).height;
    final compact = width < 370 || screenHeight < 710;
    final smallPhone = screenHeight < 600 && width < 350;
    final gutter = width < 350 ? 12.0 : 16.0;
    final roomForArt = guide && scale <= 1.2 && width >= 310;
    final persona = AgentPersona.forAgent(_selectedId, model: _selectedModel);
    final art = smallPhone ? 52.0 : compact ? 62.0 : 78.0;

    final titleRow = !guide
        ? Padding(padding: const EdgeInsets.only(bottom: 8), child: _buildTitleSection(p))
        : ConstrainedBox(
            constraints: BoxConstraints(minHeight: roomForArt ? art : 48),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.only(bottom: smallPhone ? 4 : 7),
                    child: _buildTitleSection(p),
                  ),
                ),
                if (roomForArt && persona != null)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: AgentPortrait(persona: persona, size: art),
                  ),
              ],
            ),
          );

    final form = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_fixedProvider)
          Row(
            children: [
              AgentBrandLogo(providerId: _selectedId, size: 22),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '$_selectedShortName · ${originLabel(effectiveOrigin)}',
                  style: TextStyle(color: p.textPrimary, fontWeight: FontWeight.w600),
                ),
              ),
            ],
          )
        else ...[
          _sectionHeader(
            p,
            S.t('选择智能体', 'Agent'),
            trailing: S.t('${avail.length} 个可用', '${avail.length} ready'),
          ),
          const SizedBox(height: 6),
          _buildProviderGrid(p, avail),
          if (unavail.isNotEmpty) _buildUnavailableToggle(p, unavail),
        ],
        if (_lockedOrigin == null && origins.length > 1)
          Wrap(
            spacing: 8,
            children: [
              for (final id in <String?>[null, ...origins])
                ChoiceChip(
                  label: Text(originLabel(id)),
                  selected: _originChoice == id,
                  onSelected: (_) => setState(() => _originChoice = id),
                ),
            ],
          ),
        if (!ready)
          Text(
            S.t('所选智能体或来源当前不可用，请在电脑端检查。', 'Check the selected agent or runtime on the computer.'),
            style: TextStyle(color: p.danger),
          ),
        if (_activeModels.isNotEmpty) ...[
          SizedBox(height: compact ? 8 : 12),
          _buildModelDropdown(p),
          if ((_activeModelOption?.reasoningLevels.isNotEmpty ?? false)) ...[
            const SizedBox(height: 10),
            _buildEffortRow(p, _activeModelOption!.reasoningLevels),
          ],
        ],
        if (!locked) ...[SizedBox(height: compact ? 8 : 12), _buildWorkdirSection(p)],
      ],
    );
    final startButton = GradientActionButton(
      label: S.t('使用 $_selectedShortName 开始对话', 'Start with $_selectedShortName'),
      icon: scale > 1.5 ? null : LucideIcons.sparkles,
      height: 48,
      onTap: !canStart
          ? null
          : () => Navigator.of(context).pop(
              CreateSessionInput(
                providerId: _selectedId,
                originForm: effectiveOrigin,
                title: _titleCtrl.text.trim(),
                workdir: _workdirCtrl.text.trim(),
                model: _selectedModel,
                reasoningEffort: _selectedEffort,
              ),
            ),
    );
    // Reserve keyboard space for the whole sheet. Keep the action above
    // the IME; scrolling the provider list never moves it off screen.
    return Padding(
      padding: EdgeInsets.only(bottom: viewInsets),
      child: Material(
        color: p.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
        clipBehavior: Clip.antiAlias,
        child: LayoutBuilder(
          builder: (ctx, constraints) {
            final height = constraints.maxHeight;
            final short = height < 290 || keyboard;
            final buttonOnly = height < 155 + (scale - 1).clamp(0, 1) * 80;
            final showEditor = !keyboard || writingTitle;
            final padding = EdgeInsets.symmetric(horizontal: gutter);
            final header = Padding(
              padding: const EdgeInsets.only(top: 6, bottom: 6),
              child: _buildHeader(p, locked),
            );
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!short) Padding(padding: padding, child: header),
                Flexible(
                  child: SingleChildScrollView(
                    keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.manual,
                    physics: const ClampingScrollPhysics(),
                    padding: padding,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (short) header,
                        if (writingTitle) titleContext else form,
                        if (buttonOnly && showEditor) titleRow,
                      ],
                    ),
                  ),
                ),
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    gutter,
                    6,
                    gutter,
                    (keyboard ? 0 : safeBottom) + (short ? 6 : smallPhone ? 8 : 12),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [if (showEditor && !buttonOnly) titleRow, startButton],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildHeader(AppPalette p, bool locked) {
    return Row(
      children: [
        Container(
          width: 34,
          height: 34,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: p.brandStart.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(
            locked ? LucideIcons.folderPlus : LucideIcons.messageSquarePlus,
            size: 17,
            color: p.brandStart,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                locked
                    ? S.t('在 ${widget.lockedProjectName} 新建', 'New in ${widget.lockedProjectName}')
                    : S.t('新建会话', 'New Session'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: p.textPrimary, fontSize: 16.5, fontWeight: FontWeight.w700),
              ),
              if (locked && widget.defaultWorkdir.isNotEmpty)
                Text(
                  widget.defaultWorkdir,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: p.textSecondary,
                    fontSize: 11,
                    fontFamily: AppTheme.monoFamily,
                  ),
                ),
            ],
          ),
        ),
        Material(
          color: p.surfaceElevated,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: () => Navigator.of(context).pop(),
            child: SizedBox(
              width: 48,
              height: 48,
              child: Icon(LucideIcons.x, size: 15, color: p.textSecondary),
            ),
          ),
        ),
      ],
    );
  }

  Widget _sectionHeader(AppPalette p, String label, {String? trailing}) {
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      spacing: 8,
      children: [
        Text(
          label,
          style: TextStyle(color: p.textSecondary, fontSize: 12, fontWeight: FontWeight.w600),
        ),
        if (trailing != null)
          Text(
            trailing,
            style: TextStyle(color: p.textSecondary.withValues(alpha: 0.78), fontSize: 11.5),
          ),
      ],
    );
  }

  Widget _buildProviderGrid(AppPalette p, List<AgentProviderInfo> avail) {
    final list = avail.isNotEmpty ? avail : widget.providers;
    // <= 3 agents: crisp single even row (no orphan card); > 3: balanced 2-col grid.
    if (list.length <= 3 && MediaQuery.textScalerOf(context).scale(14) <= 17) {
      return Row(
        children: [
          for (var i = 0; i < list.length; i++) ...[
            if (i > 0) const SizedBox(width: 8),
            Expanded(child: _providerTileVertical(p, list[i])),
          ],
        ],
      );
    }
    // Keep two columns while the brand labels still fit. Respect the user's
    // text scaling and switch to a single list on very narrow screens.
    final width = MediaQuery.sizeOf(context).width;
    final label = MediaQuery.textScalerOf(context).scale(13.5);
    if (width < 300 || label * 5.9 + 44 > (width - 40) / 2) {
      return Column(
        children: [
          for (final item in list)
            Padding(padding: const EdgeInsets.only(bottom: 5), child: _providerCard(p, item)),
        ],
      );
    }
    final rows = <Widget>[];
    for (var i = 0; i < list.length; i += 2) {
      final first = list[i];
      final second = i + 1 < list.length ? list[i + 1] : null;
      if (i > 0) rows.add(const SizedBox(height: 5));
      rows.add(
        Row(
          children: [
            Expanded(child: _providerCard(p, first)),
            const SizedBox(width: 8),
            Expanded(child: second != null ? _providerCard(p, second) : const SizedBox.shrink()),
          ],
        ),
      );
    }
    return Column(children: rows);
  }

  Widget _providerTileVertical(AppPalette p, AgentProviderInfo prov) {
    final active = _selectedId == prov.id;
    final accent = providerAccentColor(prov.id, p);
    final shortName = providerShortLabel(prov.id);

    return Material(
      color: active ? accent.withValues(alpha: 0.11) : p.surfaceElevated.withValues(alpha: 0.65),
      borderRadius: BorderRadius.circular(13),
      child: InkWell(
        borderRadius: BorderRadius.circular(13),
        onTap: prov.available ? () => _selectProvider(prov.id) : null,
        child: Opacity(
          opacity: prov.available ? 1 : 0.45,
          child: Container(
            constraints: const BoxConstraints(minHeight: 70),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(13),
              border: Border.all(
                color: active ? accent : p.border.withValues(alpha: 0.72),
                width: active ? 1.5 : 1,
              ),
            ),
            child: Stack(
              children: [
                if (active)
                  Positioned(
                    right: 0,
                    top: 0,
                    child: Icon(LucideIcons.circleCheck, size: 13.5, color: accent),
                  ),
                Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      AgentBrandLogo(providerId: prov.id, size: 30),
                      const SizedBox(height: 5),
                      Text(
                        shortName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: p.textPrimary,
                          fontSize: 12.5,
                          fontWeight: active ? FontWeight.w700 : FontWeight.w600,
                          height: 1.15,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _providerCard(AppPalette p, AgentProviderInfo prov) {
    final active = _selectedId == prov.id;
    final accent = providerAccentColor(prov.id, p);
    final shortName = providerShortLabel(prov.id);

    return Material(
      color: active ? accent.withValues(alpha: 0.11) : p.surfaceElevated.withValues(alpha: 0.65),
      borderRadius: BorderRadius.circular(13),
      child: InkWell(
        borderRadius: BorderRadius.circular(13),
        onTap: prov.available ? () => _selectProvider(prov.id) : null,
        child: Opacity(
          opacity: prov.available ? 1 : 0.45,
          child: Container(
            constraints: const BoxConstraints(minHeight: 48),
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 6),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(13),
              border: Border.all(
                color: active ? accent : p.border.withValues(alpha: 0.72),
                width: active ? 1.5 : 1,
              ),
            ),
            child: Row(
              children: [
                AgentBrandLogo(providerId: prov.id, size: 23),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    shortName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: p.textPrimary,
                      fontSize: 13.5,
                      fontWeight: active ? FontWeight.w700 : FontWeight.w600,
                    ),
                  ),
                ),
                if (active &&
                    MediaQuery.sizeOf(context).width >= 360 &&
                    shortName.length < 10 &&
                    MediaQuery.textScalerOf(context).scale(14) <= 17)
                  Icon(LucideIcons.circleCheck, size: 15, color: accent),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildModelDropdown(AppPalette p) {
    final models = _activeModels;
    final cur = models.firstWhere((m) => m.id == _selectedModel, orElse: () => models.first);
    final accent = providerAccentColor(_selectedId, p);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (models.length > 1) ...[
          _sectionHeader(
            p,
            S.t('选择模型', 'Model'),
            trailing: S.t('${models.length} 个可选', '${models.length} available'),
          ),
          const SizedBox(height: 8),
        ],
        Material(
          color: p.surfaceElevated.withValues(alpha: 0.65),
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => _openModelPicker(p, models, accent),
            child: Container(
              constraints: const BoxConstraints(minHeight: 48),
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: p.border.withValues(alpha: 0.8)),
              ),
              child: Row(
                children: [
                  Container(
                    width: 26,
                    height: 26,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.13),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Icon(LucideIcons.cpu, size: 14, color: accent),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      cur.name.isNotEmpty ? cur.name : cur.id,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: p.textPrimary,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Icon(LucideIcons.chevronDown, size: 17, color: p.textSecondary),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _openModelPicker(AppPalette p, List<ModelOption> models, Color accent) async {
    final picked = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: p.surface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.65),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 12),
                    decoration: BoxDecoration(
                      color: p.border,
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(left: 4, bottom: 10),
                  child: Row(
                    children: [
                      AgentBrandLogo(providerId: _selectedId, size: 22),
                      const SizedBox(width: 8),
                      Text(
                        S.t('选择 $_selectedShortName 模型', 'Select $_selectedShortName Model'),
                        style: TextStyle(
                          color: p.textPrimary,
                          fontSize: 15.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
                Flexible(
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: models.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 6),
                    itemBuilder: (_, i) {
                      final m = models[i];
                      final active = m.id == _selectedModel;
                      return Material(
                        color: active
                            ? accent.withValues(alpha: 0.11)
                            : p.surfaceElevated.withValues(alpha: 0.55),
                        borderRadius: BorderRadius.circular(12),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: () => Navigator.of(ctx).pop(m.id),
                          child: Container(
                            height: 48,
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: active ? accent.withValues(alpha: 0.45) : Colors.transparent,
                              ),
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    m.name.isNotEmpty ? m.name : m.id,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: p.textPrimary,
                                      fontSize: 13.5,
                                      fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                                    ),
                                  ),
                                ),
                                if (i == 0)
                                  Container(
                                    margin: const EdgeInsets.only(right: 8),
                                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: p.surface,
                                      borderRadius: BorderRadius.circular(999),
                                      border: Border.all(color: p.border),
                                    ),
                                    child: Text(
                                      S.t('默认', 'Default'),
                                      style: TextStyle(color: p.textSecondary, fontSize: 10),
                                    ),
                                  ),
                                SizedBox(
                                  width: 18,
                                  child: active
                                      ? Icon(LucideIcons.check, size: 16, color: accent)
                                      : null,
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (picked != null && mounted) {
      setState(() {
        _selectedModel = picked;
        _syncDefaultEffortFor(_activeModelOption);
      });
    }
  }

  String _effortLabel(String level) => switch (level.toLowerCase()) {
    'low' => S.t('快速', 'Low'),
    'medium' => S.t('均衡', 'Med'),
    'high' => S.t('深度', 'High'),
    'xhigh' => S.t('极致', 'XHigh'),
    'max' => S.t('最大', 'Max'),
    _ => level,
  };

  Widget _buildEffortRow(AppPalette p, List<String> levels) {
    final accent = providerAccentColor(_selectedId, p);
    return Row(
      children: [
        Text(
          S.t('推理深度', 'Effort'),
          style: TextStyle(color: p.textSecondary, fontSize: 12, fontWeight: FontWeight.w600),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Row(
            children: [
              for (var i = 0; i < levels.length; i++) ...[
                if (i > 0) const SizedBox(width: 6),
                Expanded(
                  child: Material(
                    color: _selectedEffort == levels[i]
                        ? accent.withValues(alpha: 0.14)
                        : p.surfaceElevated.withValues(alpha: 0.6),
                    borderRadius: BorderRadius.circular(9),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(9),
                      onTap: () => setState(() => _selectedEffort = levels[i]),
                      child: Container(
                        constraints: const BoxConstraints(minHeight: 48),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(9),
                          border: Border.all(
                            color: _selectedEffort == levels[i]
                                ? accent.withValues(alpha: 0.65)
                                : p.border.withValues(alpha: 0.65),
                          ),
                        ),
                        child: Text(
                          _effortLabel(levels[i]),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: _selectedEffort == levels[i] ? accent : p.textSecondary,
                            fontSize: 12,
                            fontWeight: _selectedEffort == levels[i]
                                ? FontWeight.w700
                                : FontWeight.w500,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildUnavailableToggle(AppPalette p, List<AgentProviderInfo> unavail) {
    final names = unavail.map((e) => providerShortLabel(e.id)).join(S.t('、', ', '));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 8),
        InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => setState(() => _showUnavailable = !_showUnavailable),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
            child: Row(
              children: [
                Icon(
                  _showUnavailable ? LucideIcons.chevronDown : LucideIcons.chevronRight,
                  size: 14,
                  color: p.textSecondary,
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    S.t(
                      '另有 ${unavail.length} 个未安装（$names）',
                      '${unavail.length} not installed ($names)',
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: p.textSecondary, fontSize: 11.5),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (_showUnavailable) ...[
          const SizedBox(height: 4),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final prov in unavail)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                  decoration: BoxDecoration(
                    color: p.surfaceElevated.withValues(alpha: 0.45),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: p.border.withValues(alpha: 0.6)),
                  ),
                  child: Text(
                    '${providerShortLabel(prov.id)} · ${S.t('电脑端未安装', 'Not installed')}',
                    style: TextStyle(color: p.textSecondary, fontSize: 11),
                  ),
                ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildWorkdirSection(AppPalette p) {
    final cur = _workdirCtrl.text.trim();
    if (!_editFolder &&
        cur.isNotEmpty &&
        widget.recentProjects.length == 1 &&
        widget.recentProjects.single.workdir.trim() == cur) {
      final parts = cur.replaceAll('\\', '/').split('/').where((s) => s.isNotEmpty).toList();
      final tail = parts.length > 2 ? '…/${parts[parts.length - 2]}/${parts.last}' : cur;
      return Semantics(
        button: true,
        label: cur,
        child: Material(
          color: p.surfaceElevated.withValues(alpha: .65),
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => setState(() => _editFolder = true),
            child: Container(
              constraints: const BoxConstraints(minHeight: 48),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: p.border.withValues(alpha: .8)),
              ),
              child: Row(
                children: [
                  SizedBox(
                    width: 26,
                    child: Icon(LucideIcons.folder, size: 18, color: p.brandStart),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      tail,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: FontWeight.w500,
                        color: p.textPrimary,
                        fontSize: 13,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Icon(LucideIcons.pencil, size: 15, color: p.textSecondary),
                ],
              ),
            ),
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionHeader(
          p,
          S.t('电脑项目目录', 'Project Directory'),
          trailing: widget.recentProjects.isNotEmpty ? S.t('点选常用项目', 'Tap a recent project') : null,
        ),
        if (widget.recentProjects.isNotEmpty) ...[
          const SizedBox(height: 8),
          SizedBox(
            height: 48,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: widget.recentProjects.length,
              separatorBuilder: (_, _) => const SizedBox(width: 6),
              itemBuilder: (_, i) {
                final item = widget.recentProjects[i];
                final selected = cur.isNotEmpty && cur == item.workdir.trim();
                return InkWell(
                  borderRadius: BorderRadius.circular(9),
                  onTap: () => setState(() => _workdirCtrl.text = item.workdir),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: selected ? p.brandStart.withValues(alpha: 0.13) : p.surfaceElevated,
                      borderRadius: BorderRadius.circular(9),
                      border: Border.all(
                        color: selected
                            ? p.brandStart.withValues(alpha: 0.55)
                            : p.border.withValues(alpha: 0.7),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          LucideIcons.folder,
                          size: 12.5,
                          color: selected ? p.brandStart : p.textSecondary,
                        ),
                        const SizedBox(width: 5),
                        Text(
                          item.name,
                          style: TextStyle(
                            color: selected ? p.brandStart : p.textPrimary,
                            fontSize: 12,
                            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
        const SizedBox(height: 8),
        TextField(
          controller: _workdirCtrl,
          onChanged: (_) => setState(() {}),
          style: TextStyle(color: p.textPrimary, fontSize: 12.5, fontFamily: AppTheme.monoFamily),
          decoration: InputDecoration(
            hintText: S.t('请选择项目或输入完整路径', 'Choose a project or enter its full path'),
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            prefixIcon: Icon(LucideIcons.folderOpen, size: 16, color: p.textSecondary),
            prefixIconConstraints: const BoxConstraints(minWidth: 38, minHeight: 38),
            suffixIcon: cur.isEmpty
                ? null
                : IconButton(
                    icon: Icon(LucideIcons.x, size: 15, color: p.textSecondary),
                    onPressed: () => setState(() => _workdirCtrl.clear()),
                  ),
          ),
        ),
      ],
    );
  }

  Widget _buildTitleSection(AppPalette p) {
    if (!_showTitleInput) {
      return InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () => setState(() => _showTitleInput = true),
        child: Container(
          constraints: const BoxConstraints(minHeight: 48),
          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
          child: Row(
            children: [
              Icon(LucideIcons.plus, size: 14, color: p.brandStart),
              const SizedBox(width: 5),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      S.t('自定义会话标题', 'Add custom title'),
                      style: TextStyle(
                        color: p.textPrimary,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      S.t('默认使用首条消息', 'Defaults to your first message'),
                      style: TextStyle(color: p.textSecondary, fontSize: 12),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (MediaQuery.sizeOf(context).height - MediaQuery.viewInsetsOf(context).bottom >= 300)
          _sectionHeader(p, S.t('会话标题（可选）', 'Session Title (Optional)')),
        const SizedBox(height: 6),
        TextField(
          controller: _titleCtrl,
          focusNode: _titleFocus,
          autofocus: true,
          style: TextStyle(color: p.textPrimary, fontSize: 13.5),
          decoration: InputDecoration(
            hintText: S.t('留空则自动使用首条消息作为标题', 'Leave blank to use first message'),
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          ),
        ),
      ],
    );
  }
}
