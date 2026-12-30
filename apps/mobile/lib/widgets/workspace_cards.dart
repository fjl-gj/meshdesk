import 'package:material_ui/material_ui.dart';

import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../services/workspace_catalog.dart';
import 'agent_brand_logo.dart';
import 'agent_portrait.dart';
import 'mesh_visuals.dart';
import 'session_row_tile.dart';

/// Keep the visible task stable as new events change the catalog sort order.
class RunningDeck extends StatefulWidget {
  const RunningDeck({
    super.key,
    required this.rows,
    required this.onOpen,
    required this.onActions,
    required this.multiHost,
    this.mint = false,
    this.failure,
    this.activity,
  });
  final List<CatalogRow> rows;
  final ValueChanged<HostedSession> onOpen, onActions;
  final bool multiHost, mint;
  final String? Function(String)? failure;
  final String? Function(CatalogRow)? activity;
  @override
  State<RunningDeck> createState() => _RunningDeckState();
}

class _RunningDeckState extends State<RunningDeck> {
  Object? _selected;
  double _distance = 0;
  @override
  void initState() {
    super.initState();
    _selected = widget.rows.firstOrNull?.id;
  }

  @override
  void didUpdateWidget(RunningDeck oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.rows.any((r) => r.id == _selected)) _selected = widget.rows.firstOrNull?.id;
  }

  @override
  Widget build(BuildContext context) {
    final rows = widget.rows;
    if (rows.isEmpty) return const SizedBox.shrink();
    final found = rows.indexWhere((e) => e.id == _selected);
    final index = found < 0 ? 0 : found;
    final row = rows[index], s = row.session;
    final n = rows.length;
    void step(int by) => setState(() => _selected = rows[(index + by) % n].id);
    final p = context.palette;
    final mint = widget.mint || index.isOdd;
    final colors = mint
        ? const [Color(0xff114c54), Color(0xff13635f), Color(0xff419693)]
        : p.isDark
        ? const [Color(0xff4735a2), Color(0xff36267f), Color(0xff7358d4)]
        : const [Color(0xff6035df), Color(0xff4630bd), Color(0xff8372f1)];
    final description = [
      if (widget.multiHost) row.host.name,
      ?widget.failure?.call(row.host.id),
      row.projectLabel ?? s.displayProjectName,
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.fromLTRB(17, 2, 17, 12),
      child: LayoutBuilder(
        builder: (context, box) {
          final useArt = box.maxWidth >= 310 && MediaQuery.textScalerOf(context).scale(15) < 19;
          // Both the drawing and the text use the same boundary, even at 360 dp.
          final artWidth = (box.maxWidth * .34).clamp(104.0, 160.0);
          final persona = useArt ? AgentPersona.forAgent(s.providerId, model: s.model) : null;
          return DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(24),
              gradient: LinearGradient(
                colors: colors,
                stops: const [0, .53, 1],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(24),
              child: Stack(
                alignment: Alignment.centerRight,
                children: [
                  if (persona != null)
                    Positioned(
                      right: 0,
                      bottom: 0,
                      child: AgentPortrait(persona: persona, size: artWidth),
                    )
                  else if (useArt)
                    Positioned(
                      right: 0,
                      width: artWidth,
                      child: ClipRect(
                        child: SizedBox.square(
                          dimension: artWidth,
                          child: OrbitArt(mint: mint),
                        ),
                      ),
                    ),
                  Material(
                    color: Colors.transparent,
                    child: GestureDetector(
                      onHorizontalDragStart: n < 2 ? null : (_) => _distance = 0,
                      onHorizontalDragUpdate: n < 2 ? null : (e) => _distance += e.delta.dx,
                      onHorizontalDragEnd: n < 2
                          ? null
                          : (e) {
                              final speed = e.primaryVelocity ?? 0;
                              if (speed.abs() > 150) {
                                step(speed < 0 ? 1 : -1);
                              } else if (_distance.abs() > 36) {
                                step(_distance < 0 ? 1 : -1);
                              }
                            },
                      child: InkWell(
                        onTap: () => widget.onOpen(row.item),
                        onLongPress: () => widget.onActions(row.item),
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(18, 17, useArt ? artWidth + 6 : 16, 14),
                          child: DefaultTextStyle(
                            style: const TextStyle(
                              fontFamily: 'Inter',
                              fontFamilyFallback: AppTheme.fontFallback,
                              color: Colors.white,
                              fontSize: 12,
                              height: 1.45,
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 3,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    const ActivityBars(Color(0xffa0ffdb)),
                                    Text(widget.activity?.call(row) ?? S.t('运行中', 'Running')),
                                    Text('· ${formatRelativeTime(s.updatedAt)}'),
                                    if (row.pinned)
                                      Icon(
                                        Icons.push_pin_rounded,
                                        size: 14,
                                        color: Colors.white,
                                        semanticLabel: S.t('已置顶', 'Pinned'),
                                      ),
                                    if (row.watched)
                                      Icon(
                                        Icons.notifications_active_rounded,
                                        size: 14,
                                        color: Colors.white,
                                        semanticLabel: S.t('重点提醒', 'Watched'),
                                      ),
                                    if (s.artifactCount > 0) ...[
                                      const Icon(Icons.attach_file, size: 14, color: Colors.white),
                                      Text('${s.artifactCount}'),
                                    ],
                                  ],
                                ),
                                const SizedBox(height: 13),
                                Text(
                                  s.title,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 17.5,
                                    letterSpacing: -.42,
                                  ),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                const SizedBox(height: 4),
                                Row(
                                  children: [
                                    const Icon(Icons.folder_outlined, color: Colors.white, size: 15),
                                    const SizedBox(width: 5),
                                    Expanded(
                                      child: Text(
                                        description,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  [
                                    scopeLabel(row.scope),
                                    if (s.accessLabel.isNotEmpty) s.accessLabel,
                                  ].join(' · '),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(color: Color(0xfff6f2ff), fontSize: 11),
                                ),
                                const SizedBox(height: 5),
                                Wrap(
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  spacing: 5,
                                  children: [
                                    Container(
                                      margin: const EdgeInsets.symmetric(vertical: 7),
                                      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
                                      decoration: BoxDecoration(
                                        color: Colors.white,
                                        borderRadius: BorderRadius.circular(22),
                                      ),
                                      child: Wrap(
                                        crossAxisAlignment: WrapCrossAlignment.center,
                                        spacing: 4,
                                        children: [
                                          Text(
                                            S.t('查看会话', 'Open chat'),
                                            style: const TextStyle(
                                              color: Color(0xff191920),
                                              fontSize: 12.5,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                          const Icon(
                                            Icons.north_east_rounded,
                                            size: 15,
                                            color: Color(0xff191920),
                                          ),
                                        ],
                                      ),
                                    ),
                                    if (n > 1)
                                      TextButton(
                                        key: const ValueKey('next_running'),
                                        style: TextButton.styleFrom(
                                          foregroundColor: Colors.white,
                                          padding: const EdgeInsets.symmetric(horizontal: 7),
                                          minimumSize: const Size(48, 48),
                                        ),
                                        onPressed: () => step(1),
                                        child: Wrap(
                                          crossAxisAlignment: WrapCrossAlignment.center,
                                          children: [
                                            Text(
                                              '${index + 1} / $n',
                                              semanticsLabel: S.t(
                                                '切换运行中会话 ${index + 1}/$n',
                                                'Next running session ${index + 1}/$n',
                                              ),
                                              style: const TextStyle(fontSize: 12),
                                            ),
                                            const Icon(Icons.chevron_right, size: 16),
                                          ],
                                        ),
                                      ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class CatalogLabel extends StatelessWidget {
  const CatalogLabel({super.key, required this.label, required this.count, this.provider});
  final String label;
  final int count;
  final String? provider;
  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Padding(
      padding: const EdgeInsets.fromLTRB(19, 14, 19, 13),
      child: Row(
        children: [
          if (provider != null) ...[
            AgentBrandLogo(providerId: provider, size: 20, withBadge: false),
            const SizedBox(width: 7),
          ],
          Expanded(
            child: Text(
              label,
              style: AppLayout.item.copyWith(color: p.textPrimary, fontWeight: FontWeight.w600),
            ),
          ),
          const SizedBox(width: 8),
          Text('$count', style: TextStyle(color: p.textSecondary, fontSize: 13)),
        ],
      ),
    );
  }
}
