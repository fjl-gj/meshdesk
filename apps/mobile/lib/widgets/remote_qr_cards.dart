import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../models/remote_qr_models.dart';
import '../services/official_connector.dart';

void showFullscreenQrDialog(BuildContext context, Uint8List pngBytes, String title, String content) {
  showDialog<void>(
    context: context,
    builder: (ctx) => Dialog(
      backgroundColor: Colors.white,
      insetPadding: const EdgeInsets.all(20),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              title,
              style: const TextStyle(color: Color(0xFF111111), fontSize: 15, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: const Color(0xFFE5E7EB)),
              ),
              child: Image.memory(pngBytes, width: 256, height: 256, fit: BoxFit.contain),
            ),
            const SizedBox(height: 10),
            Text(
              S.t('可用另一台手机 / iPad 直接对准此高亮码扫描', 'Scan this high-contrast QR using another phone or tablet'),
              textAlign: TextAlign.center,
              style: const TextStyle(color: Color(0xFF52525B), fontSize: 12),
            ),
            const SizedBox(height: 14),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: content));
                    ScaffoldMessenger.of(ctx).showSnackBar(
                      SnackBar(content: Text(S.t('已复制链接，可发微信文件传输助手点开', 'Copied link'))),
                    );
                  },
                  child: Text(S.t('复制链接', 'Copy Link')),
                ),
                TextButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  child: Text(S.t('关闭', 'Close')),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
}

class DetectedQrCard extends StatelessWidget {
  const DetectedQrCard({super.key, required this.code});
  final DetectedScreenQR code;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final title = code.label.isNotEmpty ? code.label : S.t('屏幕二维码 #${code.index}', 'Screen QR #${code.index}');
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: p.surfaceElevated,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: p.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(LucideIcons.qrCode, size: 15, color: p.brandStart),
              const SizedBox(width: 6),
              Expanded(
                child: Text(title, style: TextStyle(color: p.textPrimary, fontSize: 13.5, fontWeight: FontWeight.w600)),
              ),
              Text('#${code.index}', style: TextStyle(color: p.textSecondary, fontSize: 11.5)),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (code.pngBytes != null)
                GestureDetector(
                  onTap: () => showFullscreenQrDialog(context, code.pngBytes!, title, code.content),
                  child: Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(10)),
                    child: Image.memory(code.pngBytes!, width: 92, height: 92, fit: BoxFit.contain),
                  ),
                ),
              if (code.pngBytes != null) const SizedBox(width: 10),
              Expanded(
                child: SelectableText(
                  code.content,
                  maxLines: 4,
                  style: TextStyle(color: p.textSecondary, fontSize: 11.5, fontFamily: AppTheme.monoFamily),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              ShadButton.outline(
                size: ShadButtonSize.sm,
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: code.content));
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(S.t('已复制，可发微信文件传输助手直接点开', 'Copied to clipboard'))),
                  );
                },
                child: Text(S.t('复制链接', 'Copy'), style: const TextStyle(fontSize: 12)),
              ),
              if (code.isUrl)
                ShadButton(
                  size: ShadButtonSize.sm,
                  onPressed: () => OfficialConnector.open(context, code.content),
                  child: Text(S.t('直接打开', 'Open URL'), style: const TextStyle(fontSize: 12)),
                ),
              if (code.pngBytes != null)
                ShadButton.outline(
                  size: ShadButtonSize.sm,
                  onPressed: () => showFullscreenQrDialog(context, code.pngBytes!, title, code.content),
                  child: Text(S.t('全屏亮码', 'Fullscreen'), style: const TextStyle(fontSize: 12)),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
