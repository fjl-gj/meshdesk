import 'dart:math' as math;
import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../app_theme.dart';
import 'session_row_tile.dart';

/// Unified brand mark for every supported AI coding agent.
/// Renders crisp vector geometry inside a softly tinted rounded badge.
class AgentBrandLogo extends StatelessWidget {
  const AgentBrandLogo({
    super.key,
    required this.providerId,
    this.size = 28,
    this.withBadge = true,
  });

  /// Pass `null` for the "All Apps" grid mark.
  final String? providerId;
  final double size;
  final bool withBadge;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final id = providerId;
    final accent = id == null ? p.brandStart : providerAccentColor(id, p);
    final glyphSize = withBadge ? size * 0.56 : size;

    final Widget glyph = id == null
        ? Icon(LucideIcons.layoutGrid, size: glyphSize, color: accent)
        : CustomPaint(
            size: Size.square(glyphSize),
            painter: _AgentGlyphPainter(providerId: id, color: accent),
          );

    if (!withBadge) {
      return SizedBox.square(dimension: size, child: Center(child: glyph));
    }
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.13),
        borderRadius: BorderRadius.circular(size * 0.29),
        border: Border.all(color: accent.withValues(alpha: 0.16), width: 0.8),
      ),
      child: glyph,
    );
  }
}

class _AgentGlyphPainter extends CustomPainter {
  const _AgentGlyphPainter({required this.providerId, required this.color});

  final String providerId;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final cx = size.width / 2;
    final cy = size.height / 2;
    final r = math.min(cx, cy);

    switch (providerId) {
      case 'antigravity':
        _paintAntigravity(canvas, cx, cy, r);
      case 'codex':
        _paintCodex(canvas, cx, cy, r);
      case 'dsh':
        _paintDeepSeek(canvas, cx, cy, r);
      case 'workbuddy':
        _paintWorkBuddy(canvas, cx, cy, r);
      case 'claude':
        _paintClaude(canvas, cx, cy, r);
      case 'opencode':
        _paintOpenCode(canvas, cx, cy, r);
      default:
        _paintGeneric(canvas, cx, cy, r);
    }
  }

  // Four-point sparkling star with crisp concave curves (Antigravity).
  void _paintAntigravity(Canvas canvas, double cx, double cy, double r) {
    final fill = Paint()
      ..color = color
      ..style = PaintingStyle.fill;
    final path = Path()
      ..moveTo(cx, cy - r * 0.96)
      ..quadraticBezierTo(cx + r * 0.14, cy - r * 0.14, cx + r * 0.96, cy)
      ..quadraticBezierTo(cx + r * 0.14, cy + r * 0.14, cx, cy + r * 0.96)
      ..quadraticBezierTo(cx - r * 0.14, cy + r * 0.14, cx - r * 0.96, cy)
      ..quadraticBezierTo(cx - r * 0.14, cy - r * 0.14, cx, cy - r * 0.96)
      ..close();
    canvas.drawPath(path, fill);
  }

  // Six-petal geometric knot ring (Codex / OpenAI style).
  void _paintCodex(Canvas canvas, double cx, double cy, double r) {
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = (r * 0.24).clamp(1.3, 2.2)
      ..strokeCap = StrokeCap.round;
    final petalR = r * 0.44;
    final orbit = r * 0.38;
    for (var i = 0; i < 6; i++) {
      final a = (i * math.pi / 3) - math.pi / 6;
      final px = cx + orbit * math.cos(a);
      final py = cy + orbit * math.sin(a);
      canvas.drawCircle(Offset(px, py), petalR, stroke);
    }
  }

  // Minimal whale body & rising tail fin (DeepSeek).
  void _paintDeepSeek(Canvas canvas, double cx, double cy, double r) {
    final fill = Paint()
      ..color = color
      ..style = PaintingStyle.fill;
    final body = Path()
      ..moveTo(cx - r * 0.85, cy + r * 0.08)
      ..quadraticBezierTo(cx - r * 0.72, cy - r * 0.74, cx + r * 0.08, cy - r * 0.66)
      ..quadraticBezierTo(cx + r * 0.56, cy - r * 0.60, cx + r * 0.60, cy - r * 0.12)
      ..quadraticBezierTo(cx + r * 0.74, cy - r * 0.42, cx + r * 0.94, cy - r * 0.48)
      ..quadraticBezierTo(cx + r * 0.88, cy - r * 0.04, cx + r * 0.66, cy + r * 0.14)
      ..quadraticBezierTo(cx + r * 0.42, cy + r * 0.72, cx - r * 0.26, cy + r * 0.68)
      ..quadraticBezierTo(cx - r * 0.82, cy + r * 0.64, cx - r * 0.85, cy + r * 0.08)
      ..close();
    canvas.drawPath(body, fill);
    final eye = Paint()
      ..color = Colors.white.withValues(alpha: 0.92)
      ..style = PaintingStyle.fill;
    canvas.drawCircle(Offset(cx - r * 0.34, cy - r * 0.08), (r * 0.13).clamp(1.0, 2.0), eye);
  }

  // Dual overlapping rounded badges (WorkBuddy collaboration).
  void _paintWorkBuddy(Canvas canvas, double cx, double cy, double r) {
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = (r * 0.26).clamp(1.4, 2.3)
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final fill = Paint()
      ..color = color
      ..style = PaintingStyle.fill;
    final w = Path()
      ..moveTo(cx - r * 0.80, cy - r * 0.54)
      ..lineTo(cx - r * 0.42, cy + r * 0.56)
      ..lineTo(cx, cy - r * 0.16)
      ..lineTo(cx + r * 0.42, cy + r * 0.56)
      ..lineTo(cx + r * 0.80, cy - r * 0.54);
    canvas.drawPath(w, stroke);
    canvas.drawCircle(Offset(cx, cy - r * 0.66), (r * 0.16).clamp(1.1, 2.2), fill);
  }

  // Ten-ray sunburst spark (Claude).
  void _paintClaude(Canvas canvas, double cx, double cy, double r) {
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = (r * 0.24).clamp(1.3, 2.2)
      ..strokeCap = StrokeCap.round;
    const rays = 10;
    for (var i = 0; i < rays; i++) {
      final a = (i * 2 * math.pi / rays);
      final inner = r * 0.22;
      final outer = i.isEven ? r * 0.92 : r * 0.70;
      canvas.drawLine(
        Offset(cx + inner * math.cos(a), cy + inner * math.sin(a)),
        Offset(cx + outer * math.cos(a), cy + outer * math.sin(a)),
        stroke,
      );
    }
  }

  // Crisp double-frame geometric square mark (OpenCode).
  void _paintOpenCode(Canvas canvas, double cx, double cy, double r) {
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = (r * 0.25).clamp(1.3, 2.2)
      ..strokeJoin = StrokeJoin.round;
    final outer = Rect.fromCenter(center: Offset(cx, cy), width: r * 1.56, height: r * 1.56);
    canvas.drawRRect(RRect.fromRectAndRadius(outer, Radius.circular(r * 0.28)), stroke);
    final inner = Rect.fromCenter(center: Offset(cx, cy), width: r * 0.68, height: r * 0.68);
    canvas.drawRRect(
      RRect.fromRectAndRadius(inner, Radius.circular(r * 0.14)),
      Paint()..color = color,
    );
  }

  // Clean terminal/ACP hex spark for custom agents.
  void _paintGeneric(Canvas canvas, double cx, double cy, double r) {
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = (r * 0.25).clamp(1.3, 2.2)
      ..strokeJoin = StrokeJoin.round;
    final hex = Path();
    for (var i = 0; i < 6; i++) {
      final a = (i * math.pi / 3) - math.pi / 2;
      final pt = Offset(cx + r * 0.84 * math.cos(a), cy + r * 0.84 * math.sin(a));
      if (i == 0) {
        hex.moveTo(pt.dx, pt.dy);
      } else {
        hex.lineTo(pt.dx, pt.dy);
      }
    }
    hex.close();
    canvas.drawPath(hex, stroke);
    canvas.drawCircle(
      Offset(cx, cy),
      (r * 0.22).clamp(1.4, 2.5),
      Paint()..color = color,
    );
  }

  @override
  bool shouldRepaint(covariant _AgentGlyphPainter oldDelegate) =>
      oldDelegate.providerId != providerId || oldDelegate.color != color;
}
