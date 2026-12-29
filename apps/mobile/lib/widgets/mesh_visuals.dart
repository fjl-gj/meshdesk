import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../app_theme.dart';

/// Small, reusable identity marks; no network assets or platform-specific fonts.
class TintIcon extends StatelessWidget {
  const TintIcon(this.icon, {super.key, this.accent, this.size = 36});
  final IconData icon;
  final Color? accent;
  final double size;

  @override
  Widget build(BuildContext context) {
    final tone = accent ?? context.palette.brandStart;
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: tone.withValues(alpha: context.palette.isDark ? .16 : .11),
        borderRadius: BorderRadius.circular(size * .32),
      ),
      child: Icon(icon, color: tone, size: size * .55),
    );
  }
}

/// A directory name does not identify its app or provider.
class ProjectFolderIcon extends StatelessWidget {
  const ProjectFolderIcon({super.key});

  @override
  Widget build(BuildContext context) {
    return CustomPaint(size: const Size.square(24), painter: _FolderPainter(context.palette.isDark));
  }
}

class _FolderPainter extends CustomPainter {
  const _FolderPainter(this.dark);
  final bool dark;

  static final _back = Path()
    ..moveTo(1, 6)
    ..quadraticBezierTo(1, 3, 4, 3)
    ..lineTo(9, 3)
    ..cubicTo(11, 3, 11, 5.2, 13, 5.2)
    ..lineTo(20, 5.2)
    ..quadraticBezierTo(23, 5.2, 23, 8.2)
    ..lineTo(23, 17)
    ..lineTo(1, 17)
    ..close();
  static final _paper = RRect.fromLTRBR(2.5, 6.9, 21.5, 15, const Radius.circular(1.5));
  static final _front = RRect.fromLTRBR(1, 8.5, 23, 21, const Radius.circular(2.7));

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint();
    canvas.drawPath(_back, paint..color = dark ? const Color(0xff7379ea) : const Color(0xff585ed6));
    canvas.drawRRect(_paper, paint..color = const Color(0xfff3f4ff));
    canvas.drawRRect(_front, paint..color = dark ? const Color(0xffa3a8ff) : const Color(0xff8086ff));
  }

  @override
  bool shouldRepaint(_FolderPainter oldDelegate) => oldDelegate.dark != dark;
}

class ActivityBars extends StatelessWidget {
  const ActivityBars(this.color, {super.key, this.label});
  final Color color;
  final String? label;
  @override
  Widget build(BuildContext context) => Semantics(
    label: label,
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final h in const [6.0, 15.0, 11.0, 6.0])
          Container(
            width: 2.3,
            height: h,
            margin: const EdgeInsets.symmetric(horizontal: 1),
            decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(2)),
          ),
      ],
    ),
  );
}

/// Static, raster-cacheable artwork. Draw back-to-front along the tilted ring.
class OrbitArt extends StatelessWidget {
  const OrbitArt({super.key, this.mint = false});
  final bool mint;
  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: CustomPaint(size: const Size.square(208), isComplex: true, painter: _OrbitPainter(mint)),
  );
}

class _OrbitPainter extends CustomPainter {
  const _OrbitPainter(this.mint);
  final bool mint;
  static const _slices = 102;
  static final _angles = List.generate(_slices, (i) => 2 * math.pi * i / _slices)
    ..sort((a, b) => _depth(a).compareTo(_depth(b)));
  static double _depth(double t) => 46 * math.sin(t) - 7 * math.cos(2 * t + .4);
  static const _stops = [0.0, .14, .4, .66, .87, 1.0];
  @override
  void paint(Canvas canvas, Size size) {
    final colors = mint
        ? const [
            Color(0xffcbfcff),
            Color(0xff6febce),
            Color(0xff126772),
            Color(0xff3dcfc2),
            Color(0xffa5f9f2),
            Color(0xffaffaff),
          ]
        : const [
            Color(0xffefeaff),
            Color(0xffac92fc),
            Color(0xff4438ba),
            Color(0xff817bfc),
            Color(0xffcbc0ff),
            Color(0xffa8fcff),
          ];
    const unit = Rect.fromLTWH(-1, -1, 2, 2);
    final fill = Paint()
      ..shader = LinearGradient(
        colors: colors,
        stops: _stops,
        begin: const Alignment(-1, -.2),
        end: const Alignment(1, .2),
      ).createShader(unit);
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = .042
      ..shader = LinearGradient(colors: [Colors.white, colors[2], colors[2], colors[4], Colors.white])
          .createShader(unit);
    canvas.save();
    canvas.scale(size.width / 192);
    canvas.translate(96, 96);
    canvas.rotate((mint ? 29 : -43) * math.pi / 180);
    for (final t in _angles) {
      final c = math.cos(t), s = math.sin(t);
      final r = 24 + 6 * math.sin(2 * t - .24);
      canvas.save();
      canvas.translate(
        (mint ? 61 : 58) * c,
        (mint ? 45 : 41) * s + (mint ? 12 : 7) * math.sin((mint ? 3 : 2) * t - .6),
      );
      canvas.rotate(t + .227 * math.sin(3 * t));
      canvas.scale(r * 1.08, r * math.sqrt(s * s * .0064 + c * c * .865));
      canvas.drawOval(unit, fill);
      canvas.drawOval(unit, line);
      canvas.restore();
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_OrbitPainter old) => old.mint != mint;
}

class SourceFolder extends StatelessWidget {
  const SourceFolder({super.key, required this.origin});
  final String origin;
  @override
  Widget build(BuildContext context) {
    final mint = origin == 'desktop';
    return Transform.rotate(
      angle: -.16,
      child: SizedBox(
        width: 80,
        height: 64,
        child: Stack(
          children: [
            Positioned(
              top: 3,
              left: 0,
              width: 35,
              height: 17,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: mint ? const Color(0xff49bfab) : const Color(0xff9983fc),
                  borderRadius: BorderRadius.circular(7),
                ),
              ),
            ),
            Positioned(
              top: 10,
              left: 0,
              right: 4,
              bottom: 2,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: mint ? const Color(0xff26b79a) : const Color(0xff7053ec),
                  borderRadius: BorderRadius.circular(9),
                ),
              ),
            ),
            for (var i = 0; i < 2; i++)
              Positioned(
                left: 12 - i * 3,
                top: 4 + i * 7,
                width: 52 + i * 9,
                height: 39,
                child: Transform.rotate(
                  angle: .13 - i * .08,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(5),
                      color: i == 0 ? const Color(0xffe8e7fc) : Colors.white,
                    ),
                    child: Align(
                      alignment: Alignment.topLeft,
                      child: Container(
                        width: 23,
                        height: 2,
                        margin: const EdgeInsets.all(5),
                        color: mint ? const Color(0xffb5f6e8) : const Color(0xffded5ff),
                      ),
                    ),
                  ),
                ),
              ),
            Positioned(
              left: 9,
              right: 0,
              bottom: 0,
              height: 42,
              child: Transform(
                transform: Matrix4.skewX(-.18),
                child: Container(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: mint
                          ? const [Color(0xffb0fff0), Color(0xff43d1b6), Color(0xff107d76)]
                          : const [Color(0xffeeeaff), Color(0xff9984ff), Color(0xff6042d9)],
                    ),
                    borderRadius: BorderRadius.circular(7),
                    border: Border.all(color: Colors.white54, width: .8),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: .12),
                        blurRadius: 8,
                        offset: const Offset(1, 5),
                      ),
                    ],
                  ),
                  child: Icon(
                    mint
                        ? Icons.desktop_windows_outlined
                        : origin == 'cli'
                        ? Icons.terminal
                        : Icons.folder_open_rounded,
                    color: Colors.white,
                    size: 24,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
