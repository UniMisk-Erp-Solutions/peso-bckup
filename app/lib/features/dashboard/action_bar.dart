import 'package:flutter/material.dart';

import '../../core/theme.dart';

/// The dashboard's actions: the main one across the full width, the others
/// side by side as equal tiles.
class DashboardActions extends StatelessWidget {
  const DashboardActions({super.key, required this.primary, required this.secondary});
  final (IconData, String, VoidCallback) primary;
  final List<(IconData, String, VoidCallback)> secondary;

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _primary(),
        const SizedBox(height: 10),
        IntrinsicHeight(
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            for (final (i, a) in secondary.indexed) ...[
              if (i > 0) const SizedBox(width: 10),
              Expanded(child: _tile(a)),
            ],
          ]),
        ),
      ]);

  Widget _primary() {
    final (icon, label, onTap) = primary;
    final radius = BorderRadius.circular(16);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: radius,
        gradient: LinearGradient(colors: [AppColors.primary, Color.lerp(AppColors.primary, Colors.black, 0.18)!]),
        boxShadow: [BoxShadow(color: AppColors.primary.withValues(alpha: 0.28), blurRadius: 16, offset: const Offset(0, 6))],
      ),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: radius,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              Icon(icon, size: 20, color: Colors.white),
              const SizedBox(width: 8),
              Flexible(child: Text(label, textAlign: TextAlign.center, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: Colors.white))),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _tile((IconData, String, VoidCallback) action) {
    final (icon, label, onTap) = action;
    final radius = BorderRadius.circular(16);
    return Material(
      color: Colors.white,
      shape: RoundedRectangleBorder(borderRadius: radius, side: BorderSide(color: AppColors.border)),
      child: InkWell(
        borderRadius: radius,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(color: AppColors.primary.withValues(alpha: 0.10), shape: BoxShape.circle),
              child: Icon(icon, size: 20, color: AppColors.primary),
            ),
            const SizedBox(height: 6),
            Text(label, textAlign: TextAlign.center, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.foreground)),
          ]),
        ),
      ),
    );
  }
}
