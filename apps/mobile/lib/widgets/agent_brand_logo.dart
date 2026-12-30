import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart' show LucideIcons;

import '../app_theme.dart';

/// Local brand artwork keeps provider pickers usable before a connection is made.
/// Provenance and the distinction between Codex and ChatGPT are in assets/BRANDS.md.
class AgentBrandLogo extends StatelessWidget {
  const AgentBrandLogo({super.key, required this.providerId, this.size = 28, this.withBadge = true});

  /// Pass null for the "All Apps" grid mark.
  final String? providerId;
  final double size;
  final bool withBadge;

  static String? assetFor(String? providerId, {required bool dark}) {
    final variant = dark ? 'dark' : 'light';
    return switch (providerId?.trim().toLowerCase()) {
      'codex' => 'assets/brands/codex.png',
      'chatgpt' || 'openai' => 'assets/brands/openai-$variant.svg',
      'claude' || 'anthropic' => 'assets/brands/claude.svg',
      'antigravity' => 'assets/brands/antigravity.png',
      'deepseek' || 'dsh' => 'assets/brands/deepseek.svg',
      'gemini' => 'assets/brands/gemini.png',
      'opencode' => 'assets/brands/opencode-$variant.svg',
      'workbuddy' => 'assets/brands/workbuddy.png',
      _ => null,
    };
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final asset = assetFor(providerId, dark: p.isDark);
    // Preserve clear space around standalone marks. Never tint a vendor's artwork.
    final edge = withBadge && size > 22 ? size * .88 : size;
    final Widget mark;
    if (asset == null) {
      mark = Icon(
        providerId == null ? LucideIcons.layoutGrid : LucideIcons.bot,
        size: edge * .85,
        color: providerId == null ? p.brandStart : p.textSecondary,
      );
    } else if (asset.endsWith('.svg')) {
      mark = SvgPicture.asset(asset, width: edge, height: edge, excludeFromSemantics: true);
    } else {
      mark = Image.asset(
        asset,
        width: edge,
        height: edge,
        fit: BoxFit.contain,
        cacheWidth: 192,
        excludeFromSemantics: true,
      );
    }
    return SizedBox.square(
      dimension: size,
      // The OpenAI asset has extra built-in whitespace. Keep its proportions
      // and align the visible mark optically with the other providers.
      child: Center(
        child: asset?.contains('/openai-') == true
            ? Transform.scale(scale: 1.42, child: mark)
            : mark,
      ),
    );
  }
}
