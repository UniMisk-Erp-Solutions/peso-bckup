// The website's shadcn components, as a phone renders them.
import 'package:flutter/material.dart';

import '../../core/theme.dart';
import '../../widgets/ui.dart';

/// Tailwind colours used by the money, report and sign-in pages.
class Tw {
  static const green50 = Color(0xFFF0FDF4);
  static const emerald50 = Color(0xFFECFDF5);
  static const green200 = Color(0xFFBBF7D0);
  static const green300 = Color(0xFF86EFAC);
  static const green600 = Color(0xFF16A34A);
  static const green700 = Color(0xFF15803D);
  static const green800 = Color(0xFF166534);
  static const amber50 = Color(0xFFFFFBEB);
  static const amber200 = Color(0xFFFDE68A);
  static const amber300 = Color(0xFFFCD34D);
  static const amber600 = Color(0xFFD97706);
  static const amber800 = Color(0xFF92400E);
  static const amber950 = Color(0xFF451A03);
  static const red50 = Color(0xFFFEF2F2);
  static const red200 = Color(0xFFFECACA);
  static const red300 = Color(0xFFFCA5A5);
  static const red600 = Color(0xFFDC2626);
  static const red800 = Color(0xFF991B1B);
  static const blue200 = Color(0xFFBFDBFE);
  static const blue600 = Color(0xFF2563EB);
  static const blue700 = Color(0xFF1D4ED8);
  static const slate50 = Color(0xFFF8FAFC);
  static const slate100 = Color(0xFFF1F5F9);
  static const slate200 = Color(0xFFE2E8F0);
  static const slate300 = Color(0xFFCBD5E1);
  static const slate500 = Color(0xFF64748B);
  static const slate600 = Color(0xFF475569);
}

/// Text styles by Tailwind name.
TextStyle get textXs => TextStyle(fontSize: 12, height: 4 / 3, color: AppColors.mutedForeground);
TextStyle get textSm => TextStyle(fontSize: 14, height: 20 / 14, color: AppColors.mutedForeground);
TextStyle get labelStyle => TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: AppColors.foreground);

/// p-6, reduced where there is no room.
double cardPad(BuildContext context) => isTight(context) ? 12 : 16;

/// The shadcn Card: white, 1px border, rounded-lg, shadow-sm. No padding of its own.
class WebCard extends StatelessWidget {
  WebCard({super.key, required this.child, Color? border, this.borderWidth = 1, this.gradient}) : border = border ?? AppColors.border;
  final Widget child;
  final Color border;
  final double borderWidth;
  final Gradient? gradient;

  @override
  Widget build(BuildContext context) => Container(
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: gradient == null ? Colors.white : null,
          gradient: gradient,
          border: Border.all(color: border, width: borderWidth),
          borderRadius: BorderRadius.circular(8),
          boxShadow: const [BoxShadow(color: Color(0x0D000000), blurRadius: 2, offset: Offset(0, 1))],
        ),
        child: Material(type: MaterialType.transparency, child: child),
      );
}

/// The shadcn Badge: a pill with text-xs.
class WebBadge extends StatelessWidget {
  WebBadge(this.text,
      {super.key,
      Color? background,
      Color? foreground,
      this.border,
      this.weight = FontWeight.w600,
      this.fontSize = 12})
      : background = background ?? AppColors.secondary,
        foreground = foreground ?? AppColors.foreground;
  final String text;
  final Color background, foreground;
  final Color? border;
  final FontWeight weight;
  final double fontSize;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: background,
          borderRadius: BorderRadius.circular(99),
          border: Border.all(color: border ?? Colors.transparent),
        ),
        child: Text(text, style: TextStyle(color: foreground, fontSize: fontSize, fontWeight: weight)),
      );
}

const _small = Size(36, 36);
const _smallPad = EdgeInsets.symmetric(horizontal: 12, vertical: 8);

/// Button variant="default": disabled is the same blue at half strength.
ButtonStyle primaryStyle({bool small = false, Color? color}) {
  final c = color ?? AppColors.primary;
  return FilledButton.styleFrom(
      backgroundColor: c,
      foregroundColor: Colors.white,
      disabledBackgroundColor: c.withValues(alpha: 0.5),
      disabledForegroundColor: Colors.white,
      iconSize: 16,
    ).copyWith(
      minimumSize: small ? const WidgetStatePropertyAll(_small) : null,
      padding: small ? const WidgetStatePropertyAll(_smallPad) : null,
    );
}

ButtonStyle destructiveStyle({bool small = false}) => primaryStyle(small: small, color: AppColors.destructive);

/// Button variant="outline".
ButtonStyle outlineStyle({bool small = false, Color? foreground, Color? border}) =>
    OutlinedButton.styleFrom(
      backgroundColor: Colors.white,
      foregroundColor: foreground ?? AppColors.foreground,
      disabledForegroundColor: (foreground ?? AppColors.foreground).withValues(alpha: 0.5),
      side: BorderSide(color: border ?? AppColors.border),
      iconSize: 16,
    ).copyWith(
      minimumSize: small ? const WidgetStatePropertyAll(_small) : null,
      padding: small ? const WidgetStatePropertyAll(_smallPad) : null,
    );

/// Button variant="ghost".
ButtonStyle ghostStyle({Color? foreground}) => TextButton.styleFrom(
      foregroundColor: foreground ?? AppColors.foreground,
      disabledForegroundColor: (foreground ?? AppColors.foreground).withValues(alpha: 0.5),
      iconSize: 16,
    ).copyWith(
      minimumSize: const WidgetStatePropertyAll(_small),
      padding: const WidgetStatePropertyAll(_smallPad),
    );

/// The spinning ring (Loader2 / border-primary).
class WebSpinner extends StatelessWidget {
  const WebSpinner({super.key, this.size = 16, this.color});
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) =>
      SizedBox.square(dimension: size, child: CircularProgressIndicator(strokeWidth: 2, color: color));
}

/// Label above its control, space-y-2.
class WebField extends StatelessWidget {
  WebField(this.label, {super.key, required this.child, TextStyle? style}) : style = style ?? labelStyle;
  final String label;
  final Widget child;
  final TextStyle style;

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [Text(label, style: style), const SizedBox(height: 8), child],
      );
}

const dialogBarrier = Color(0xCC000000); // bg-black/80

/// The shadcn Dialog on a phone: full width, square corners, close cross.
class WebDialog extends StatelessWidget {
  const WebDialog({super.key, required this.children, this.onClose, this.margin = 0, this.maxWidth = 512});
  final List<Widget> children;

  /// Null closes the dialog.
  final VoidCallback? onClose;
  final double margin, maxWidth;

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 640;
    return Dialog(
      insetPadding: EdgeInsets.symmetric(horizontal: wide ? 24 : margin, vertical: 16),
      constraints: BoxConstraints(minWidth: 280, maxWidth: maxWidth),
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(wide ? 8 : 0), side: BorderSide(color: AppColors.border)),
      child: Stack(children: [
        SingleChildScrollView(
          padding: EdgeInsets.all(cardPad(context)),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
        ),
        Positioned(
          top: 4,
          right: 4,
          child: IconButton(
            tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
            visualDensity: VisualDensity.compact,
            onPressed: onClose ?? () => Navigator.of(context).pop(),
            icon: Icon(Icons.close, size: 16, color: AppColors.mutedForeground),
          ),
        ),
      ]),
    );
  }
}

/// DialogHeader: centred title and description, clear of the cross.
class WebDialogHeader extends StatelessWidget {
  const WebDialogHeader(this.title, this.description, {super.key});
  final String title, description;

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Text(title,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: AppColors.foreground)),
        ),
        const SizedBox(height: 6),
        Text(description, textAlign: TextAlign.center, style: textSm),
      ]);
}
