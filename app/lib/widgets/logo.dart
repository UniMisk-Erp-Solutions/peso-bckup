import 'package:flutter/material.dart';

/// The PesoWise mark drawn as shapes, so it stays sharp and fills its box
/// (the PNG has wide empty margins and looks tiny at icon size).
class LogoMark extends StatelessWidget {
  const LogoMark({super.key, required this.height});
  final double height;

  /// Five faces in a 102 x 157 box.
  static const faces = <(List<double>, Color)>[
    ([0, 35, 24, 50, 24, 142, 0, 157], Color(0xFF1A4FB0)),
    ([0, 35, 50, 0, 50, 32, 24, 50], Color(0xFF12A6E6)),
    ([50, 0, 102, 36, 76, 52, 50, 32], Color(0xFF1DE2B2)),
    ([102, 36, 102, 70, 76, 52], Color(0xFF16B894)),
    ([102, 70, 45, 108, 24, 95, 76, 52], Color(0xFF0F6E5A)),
  ];

  static Path face(List<double> points) {
    final path = Path()..moveTo(points[0], points[1]);
    for (var i = 2; i < points.length; i += 2) {
      path.lineTo(points[i], points[i + 1]);
    }
    return path..close();
  }

  @override
  Widget build(BuildContext context) => Semantics(
        label: 'PesoWise',
        child: CustomPaint(size: Size(height * 102 / 157, height), painter: const _Mark()),
      );
}

class _Mark extends CustomPainter {
  const _Mark();
  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.height / 157);
    for (final (points, color) in LogoMark.faces) {
      canvas.drawPath(LogoMark.face(points), Paint()..color = color);
    }
  }

  @override
  bool shouldRepaint(_Mark old) => false;
}
