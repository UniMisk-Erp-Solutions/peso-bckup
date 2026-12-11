import 'dart:ui';

import 'package:flutter/material.dart';

import '../../core/theme.dart';
import 'badges.dart';

class NavItem {
  const NavItem(this.icon, this.label, {this.count = 0});
  final IconData icon;
  final String label;
  final int count;
}

/// Floating "liquid glass" bar: a clear capsule that blurs and brightens what
/// scrolls behind it, with a glass lens that glides to the selected item and
/// stretches while it moves.
class GlassNavBar extends StatelessWidget {
  const GlassNavBar({super.key, required this.items, required this.index, required this.onTap});
  final List<NavItem> items;
  final int index;
  final ValueChanged<int> onTap;

  static const _height = 66.0;
  static const _pad = 5.0;

  /// Blur, then raise saturation so colours behind glow through the glass.
  static final _frost = ImageFilter.compose(
    outer: const ColorFilter.matrix(<double>[
      1.57, -0.52, -0.05, 0, 0, //
      -0.16, 1.21, -0.05, 0, 0,
      -0.16, -0.52, 1.68, 0, 0,
      0, 0, 0, 1, 0,
    ]),
    inner: ImageFilter.blur(sigmaX: 18, sigmaY: 18, tileMode: TileMode.mirror),
  );

  @override
  Widget build(BuildContext context) => RepaintBoundary(
        child: SafeArea(
          top: false,
          minimum: const EdgeInsets.only(bottom: 10),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Align(
              alignment: Alignment.bottomCenter,
              heightFactor: 1,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 520),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(_height / 2),
                    // Outside only, so the shadow does not grey the glass.
                    boxShadow: const [BoxShadow(color: Color(0x1F0F1729), blurRadius: 12, blurStyle: BlurStyle.outer)],
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(_height / 2),
                    child: BackdropFilter(
                      filter: _frost,
                      child: CustomPaint(
                        foregroundPainter: const _Rim(_height / 2),
                        child: Container(
                          height: _height,
                          padding: const EdgeInsets.all(_pad),
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [Colors.white.withValues(alpha: 0.22), Colors.white.withValues(alpha: 0.08)],
                            ),
                          ),
                          child: LayoutBuilder(builder: (context, box) {
                            final slot = box.maxWidth / items.length;
                            return Stack(children: [
                              _lens(slot),
                              Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                                for (var i = 0; i < items.length; i++) Expanded(child: _button(i)),
                              ]),
                            ]);
                          }),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

  Widget _lens(double slot) => TweenAnimationBuilder<double>(
        tween: Tween(end: index.toDouble()),
        duration: const Duration(milliseconds: 460),
        curve: Curves.easeOutBack,
        builder: (context, at, _) {
          final travel = (at - index).abs().clamp(0.0, 1.0);
          final width = slot * (1 + 0.35 * travel);
          const radius = (_height - 2 * _pad) / 2;
          return Positioned(
            left: slot * at - (width - slot) / 2,
            top: 0,
            bottom: 0,
            width: width,
            child: CustomPaint(
              foregroundPainter: const _Rim(radius),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(radius),
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Colors.white.withValues(alpha: 0.95), AppColors.primary.withValues(alpha: 0.14)],
                  ),
                  boxShadow: [BoxShadow(color: AppColors.primary.withValues(alpha: 0.20), blurRadius: 10, blurStyle: BlurStyle.outer)],
                ),
              ),
            ),
          );
        },
      );

  Widget _button(int i) {
    final item = items[i];
    final selected = i == index;
    final colour = selected ? AppColors.primary : AppColors.foreground.withValues(alpha: 0.72);
    return Semantics(
      button: true,
      selected: selected,
      label: item.count > 0 ? '${item.label}, ${item.count} new' : item.label,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => onTap(i),
        child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
          AnimatedScale(
            scale: selected ? 1.12 : 1,
            duration: const Duration(milliseconds: 300),
            curve: Curves.easeOutBack,
            child: CountBadge(item.count, child: Icon(item.icon, color: colour, size: 23)),
          ),
          const SizedBox(height: 2),
          SizedBox(
            height: 15,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 3),
                child: Text(
                  item.label,
                  textScaler: TextScaler.noScaling,
                  style: TextStyle(fontSize: 11, fontWeight: selected ? FontWeight.w700 : FontWeight.w500, color: colour),
                ),
              ),
            ),
          ),
        ]),
      ),
    );
  }
}

/// The light caught on the edge of glass: bright at the top and bottom, faint
/// at the sides.
class _Rim extends CustomPainter {
  const _Rim(this.radius);
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(0.7);
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, Radius.circular(radius)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Colors.white,
            Colors.white.withValues(alpha: 0.25),
            const Color(0x220F1729),
            Colors.white.withValues(alpha: 0.9),
          ],
          stops: const [0, 0.35, 0.7, 1],
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(_Rim old) => old.radius != radius;
}
