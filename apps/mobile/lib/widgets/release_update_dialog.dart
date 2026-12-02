import 'package:material_ui/material_ui.dart';
import '../app_theme.dart';
import '../services/app_updater.dart';

class ReleaseUpdateDialog extends StatefulWidget {
  const ReleaseUpdateDialog({
    super.key,
    required this.info,
    required this.hasCached,
  });

  final AppReleaseInfo info;
  final bool hasCached;

  @override
  State<ReleaseUpdateDialog> createState() => _ReleaseUpdateDialogState();
}

class _ReleaseUpdateDialogState extends State<ReleaseUpdateDialog> {
  final _scrollCtrl = ScrollController();
  bool _isEnglish = false;

  @override
  void dispose() {
    _scrollCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final items = _isEnglish ? widget.info.notesEn : widget.info.notesZh;
    final sizeMb = widget.info.expectedSize > 0
        ? '${(widget.info.expectedSize / 1048576).toStringAsFixed(1)} MB'
        : '';

    return Dialog(
      backgroundColor: p.surface,
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: p.border),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 16, 16, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          _isEnglish
                              ? 'New Version v${widget.info.mobileVersion}'
                              : '发现新版本 v${widget.info.mobileVersion}',
                          style: TextStyle(
                            color: p.textPrimary,
                            fontSize: 16.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      _langToggle(p),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      _verChip(p, 'App', 'v${widget.info.mobileVersion}', highlight: true),
                      _verChip(p, 'Desk', 'v${widget.info.bridgeVersion}'),
                      _verChip(p, 'Relay', 'v${widget.info.relayVersion}'),
                      if (sizeMb.isNotEmpty) _verChip(p, 'APK', sizeMb),
                    ],
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: p.border),
            SizedBox(
              height: 260,
              child: Scrollbar(
                controller: _scrollCtrl,
                thumbVisibility: true,
                child: ListView.separated(
                  controller: _scrollCtrl,
                  padding: const EdgeInsets.fromLTRB(18, 14, 18, 14),
                  itemCount: items.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 12),
                  itemBuilder: (_, i) => _noteItem(p, items[i]),
                ),
              ),
            ),
            Divider(height: 1, color: p.border),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(false),
                    child: Text(_isEnglish ? 'Later' : '稍后'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: () => Navigator.of(context).pop(true),
                    child: Text(
                      widget.hasCached
                          ? (_isEnglish ? 'Install (Cached)' : '直接安装（已下载）')
                          : (_isEnglish ? 'Download & Install' : '立即下载并安装'),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
  Widget _langToggle(AppPalette p) {
    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: p.surfaceElevated,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: p.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _langBtn(p, '中', false),
          _langBtn(p, 'EN', true),
        ],
      ),
    );
  }

  Widget _langBtn(AppPalette p, String label, bool eng) {
    final active = _isEnglish == eng;
    return GestureDetector(
      onTap: () => setState(() => _isEnglish = eng),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: active ? p.surface : Colors.transparent,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: active ? p.textPrimary : p.textSecondary,
            fontSize: 11,
            fontWeight: active ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
      ),
    );
  }

  Widget _verChip(AppPalette p, String label, String val, {bool highlight = false}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: highlight ? p.brandStart.withValues(alpha: 0.12) : p.surfaceElevated,
        borderRadius: BorderRadius.circular(7),
        border: Border.all(
          color: highlight ? p.brandStart.withValues(alpha: 0.35) : p.border,
        ),
      ),
      child: Text(
        '$label $val',
        style: TextStyle(
          color: highlight ? p.brandStart : p.textSecondary,
          fontSize: 11,
          fontWeight: highlight ? FontWeight.w600 : FontWeight.w500,
        ),
      ),
    );
  }

  Widget _noteItem(AppPalette p, ReleaseNoteItem item) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              margin: const EdgeInsets.only(top: 1.5),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
              decoration: BoxDecoration(
                color: p.surfaceElevated,
                borderRadius: BorderRadius.circular(5),
                border: Border.all(color: p.border),
              ),
              child: Text(
                item.tag,
                style: TextStyle(
                  color: p.textSecondary,
                  fontSize: 10.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                item.title,
                style: TextStyle(
                  color: p.textPrimary,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  height: 1.35,
                ),
              ),
            ),
          ],
        ),
        if (item.desc.isNotEmpty) ...[
          const SizedBox(height: 4),
          Padding(
            padding: const EdgeInsets.only(left: 2),
            child: Text(
              item.desc,
              style: TextStyle(
                color: p.textSecondary,
                fontSize: 12.5,
                height: 1.5,
              ),
            ),
          ),
        ],
      ],
    );
  }
}
