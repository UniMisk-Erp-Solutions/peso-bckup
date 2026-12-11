import 'package:flutter/material.dart';

import '../../core/theme.dart';
import '../../widgets/ui.dart';

/// Tailwind colours used by the website's expense pages.
class Tw {
  static const white = Color(0xFFFFFFFF);
  static const blue50 = Color(0xFFEFF6FF), blue200 = Color(0xFFBFDBFE), blue300 = Color(0xFF93C5FD);
  static const blue600 = Color(0xFF2563EB), blue700 = Color(0xFF1D4ED8), blue900 = Color(0xFF1E3A8A);
  static const indigo50 = Color(0xFFEEF2FF), indigo100 = Color(0xFFE0E7FF), indigo200 = Color(0xFFC7D2FE);
  static const indigo700 = Color(0xFF4338CA), indigo900 = Color(0xFF312E81);
  static const sky100 = Color(0xFFE0F2FE), sky200 = Color(0xFFBAE6FD), sky900 = Color(0xFF0C4A6E);
  static const green50 = Color(0xFFF0FDF4), green100 = Color(0xFFDCFCE7), green200 = Color(0xFFBBF7D0);
  static const green600 = Color(0xFF16A34A), green700 = Color(0xFF15803D), green800 = Color(0xFF166534);
  static const red50 = Color(0xFFFEF2F2), red100 = Color(0xFFFEE2E2), red200 = Color(0xFFFECACA);
  static const red500 = Color(0xFFEF4444), red700 = Color(0xFFB91C1C), red800 = Color(0xFF991B1B);
  static const red950 = Color(0xFF450A0A);
  static const yellow50 = Color(0xFFFEFCE8), yellow200 = Color(0xFFFEF08A), yellow600 = Color(0xFFCA8A04);
  static const yellow700 = Color(0xFFA16207), yellow800 = Color(0xFF854D0E);
  static const amber50 = Color(0xFFFFFBEB), amber200 = Color(0xFFFDE68A), amber300 = Color(0xFFFCD34D);
  static const amber700 = Color(0xFFB45309), amber900 = Color(0xFF78350F), amber950 = Color(0xFF451A03);
  static const emerald50 = Color(0xFFECFDF5), emerald200 = Color(0xFFA7F3D0), emerald950 = Color(0xFF022C22);
}

const twXs = TextStyle(fontSize: 12, height: 1.35);
TextStyle get twXsMuted => TextStyle(fontSize: 12, height: 1.35, color: AppColors.mutedForeground);
const twSm = TextStyle(fontSize: 14, height: 1.43);
TextStyle get twSmMuted => TextStyle(fontSize: 14, height: 1.43, color: AppColors.mutedForeground);
const twSmMedium = TextStyle(fontSize: 14, height: 1.43, fontWeight: FontWeight.w500);

/// shadcn Card with CardHeader / CardTitle / CardDescription / CardContent.
class WebCard extends StatelessWidget {
  const WebCard({
    super.key,
    this.title,
    this.titleSize = 18,
    this.titleLeading,
    this.titleTrailing,
    this.description,
    this.descriptionSize = 14,
    this.headerExtra,
    this.centerHeader = false,
    this.color,
    this.borderColor,
    this.gap = 24,
    this.headerGap = 24,
    this.child,
  });
  final String? title, description;
  final double titleSize, descriptionSize, gap, headerGap;
  final Widget? titleLeading, titleTrailing, headerExtra, child;
  final bool centerHeader;
  final Color? color, borderColor;

  @override
  Widget build(BuildContext context) {
    final align = centerHeader ? TextAlign.center : TextAlign.start;
    final titleText = title == null
        ? null
        : Text(title!,
            textAlign: align,
            style: TextStyle(fontSize: titleSize, height: 1.15, fontWeight: FontWeight.w600, letterSpacing: -0.4));
    return Container(
      margin: EdgeInsets.only(bottom: gap),
      padding: EdgeInsets.all(isTight(context) ? 12 : 16),
      decoration: BoxDecoration(
        color: color ?? Tw.white,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: borderColor ?? AppColors.border),
        boxShadow: const [BoxShadow(color: Color(0x0D000000), blurRadius: 2, offset: Offset(0, 1))],
      ),
      // ListTile and InkWell need a Material above the card's colour.
      child: Material(
        type: MaterialType.transparency,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (titleText != null) ...[
            if (titleLeading == null && titleTrailing == null)
              titleText
            else
              Row(children: [
                if (titleLeading != null) ...[titleLeading!, const SizedBox(width: 8)],
                Expanded(child: titleText),
                ?titleTrailing,
              ]),
            if (description != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(description!,
                    textAlign: align,
                    style: TextStyle(fontSize: descriptionSize, height: 1.43, color: AppColors.mutedForeground)),
              ),
            ?headerExtra,
            if (child != null) SizedBox(height: headerGap),
          ],
          ?child,
        ]),
      ),
    );
  }
}

/// shadcn Badge: rounded-full, text-xs font-semibold.
class WebBadge extends StatelessWidget {
  WebBadge(this.label,
      {super.key,
      this.background = Colors.transparent,
      Color? foreground,
      Color? border,
      this.icon})
      : foreground = foreground ?? AppColors.foreground,
        border = border ?? AppColors.border;
  final String label;
  final Color background, foreground, border;
  final IconData? icon;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: background,
          borderRadius: BorderRadius.circular(99),
          border: Border.all(color: border),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (icon != null)
            Padding(padding: const EdgeInsets.only(right: 4), child: Icon(icon, size: 12, color: foreground)),
          Flexible(child: Text(label, style: TextStyle(color: foreground, fontSize: 12, fontWeight: FontWeight.w600))),
        ]),
      );
}

/// Tinted message box with a border.
class Notice extends StatelessWidget {
  const Notice({super.key, required this.background, required this.border, required this.child});
  final Color background, border;
  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
            color: background, borderRadius: BorderRadius.circular(8), border: Border.all(color: border)),
        child: child,
      );
}

/// Two columns, stacked where they would not fit.
class Pair extends StatelessWidget {
  const Pair(this.left, [this.right]) : super(key: null);
  final Widget left;
  final Widget? right;

  @override
  Widget build(BuildContext context) => isTight(context)
      ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          left,
          if (right != null) ...[const SizedBox(height: 12), right!],
        ])
      : Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(child: left),
          const SizedBox(width: 16),
          Expanded(child: right ?? const SizedBox.shrink()),
        ]);
}

/// Page with the phone website's sticky bottom action bar. On short screens or
/// large text the bar scrolls with the page instead of covering it.
class StickyBarPage extends StatelessWidget {
  const StickyBarPage({super.key, required this.children, required this.bar, this.onRefresh});
  final List<Widget> children;
  final Widget bar;
  final Future<void> Function()? onRefresh;

  // The buttons end the page: a second bar above the menu crowded the screen.
  @override
  Widget build(BuildContext context) => AppPage(onRefresh: onRefresh, children: [...children, const SizedBox(height: 4), bar]);
}
