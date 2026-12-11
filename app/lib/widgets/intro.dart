import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/session.dart';
import 'logo.dart';

/// Opening animation: the logo's outline draws, the colours fill in, the name rises.
/// It covers the app until it has played and the sign-in check is done.
class IntroOverlay extends StatefulWidget {
  const IntroOverlay({super.key, required this.child});
  final Widget child;

  @override
  State<IntroOverlay> createState() => _IntroOverlayState();
}

class _IntroOverlayState extends State<IntroOverlay> with SingleTickerProviderStateMixin {
  late final AnimationController _play = AnimationController(vsync: this, duration: const Duration(milliseconds: 3000));
  bool _leaving = false;
  bool _gone = false;

  @override
  void initState() {
    super.initState();
    _play.addStatusListener((_) => _leaveWhenReady());
    session.addListener(_leaveWhenReady);
    WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? _play.forward() : null);
  }

  void _leaveWhenReady() {
    if (!_leaving && _play.isCompleted && !session.loading) {
      session.removeListener(_leaveWhenReady);
      setState(() => _leaving = true);
    }
  }

  @override
  void dispose() {
    session.removeListener(_leaveWhenReady);
    _play.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(children: [
        widget.child,
        if (!_gone)
          Positioned.fill(
            child: AbsorbPointer(
              child: AnimatedOpacity(
                opacity: _leaving ? 0 : 1,
                duration: const Duration(milliseconds: 300),
                onEnd: () => setState(() => _gone = true),
                child: ColoredBox(
                  color: Colors.white,
                  child: Semantics(
                    label: 'PesoWise',
                    child: CustomPaint(painter: _LogoPainter(_play), size: Size.infinite),
                  ),
                ),
              ),
            ),
          ),
      ]);
}

/// Option 2 of PesoWise-Splash-Animations.html, drawn in the same 180 x 340
/// frame with the same timings (fractions of 3 seconds).
class _LogoPainter extends CustomPainter {
  _LogoPainter(this.play) : super(repaint: play);
  final Animation<double> play;

  static double _part(double v, double from, double to) => ((v - from) / (to - from)).clamp(0.0, 1.0);

  @override
  void paint(Canvas canvas, Size size) {
    final v = play.value;
    final draw = _part(v, 0, 0.38);
    final fill = _part(v, 0.38, 0.58);
    final name = _part(v, 0.6, 0.75);
    final scale = math.min(size.width / 180, size.height / 340);

    canvas.save();
    canvas.translate((size.width - 180 * scale) / 2, (size.height - 340 * scale) / 2);
    canvas.scale(scale);

    canvas.save();
    canvas.translate(39, 80);
    for (final (points, color) in LogoMark.faces) {
      final path = LogoMark.face(points);
      if (fill > 0) canvas.drawPath(path, Paint()..color = color.withValues(alpha: fill));
      if (draw > 0) {
        final line = Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = color;
        for (final metric in path.computeMetrics()) {
          canvas.drawPath(draw < 1 ? metric.extractPath(0, metric.length * draw) : path, line);
        }
      }
    }
    canvas.restore();

    if (name > 0) {
      final text = TextPainter(
        text: TextSpan(
          text: 'PesoWise',
          style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: const Color(0xFF0F172A).withValues(alpha: name)),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final rise = 10 * (1 - const Cubic(0.2, 0.8, 0.2, 1).transform(name));
      final baseline = text.computeDistanceToActualBaseline(TextBaseline.alphabetic);
      text.paint(canvas, Offset(90 - text.width / 2, 262 - baseline + rise));
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_LogoPainter old) => false;
}
