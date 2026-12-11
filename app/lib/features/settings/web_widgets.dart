/// Local copies of the website's shadcn pieces, for the Settings and Notifications pages.
library;

import 'package:flutter/material.dart';

import '../../core/theme.dart';

TextStyle get mutedXs => TextStyle(fontSize: 12, height: 1.35, color: AppColors.mutedForeground);
TextStyle get mutedSm => TextStyle(fontSize: 14, height: 1.4, color: AppColors.mutedForeground);

/// shadcn Card with CardHeader (p-6) and CardContent (p-6 pt-0).
class WebCard extends StatelessWidget {
  WebCard({super.key, required this.title, this.icon, this.iconSize = 16, this.iconColor, this.titleSize = 16, this.description, TextStyle? descriptionStyle, this.headerBottom = 12, this.child}) : descriptionStyle = descriptionStyle ?? mutedXs;
  final String title;
  final IconData? icon;
  final double iconSize;
  final Color? iconColor;
  final double titleSize;
  final String? description;
  final TextStyle descriptionStyle;
  final double headerBottom;
  final Widget? child;

  @override
  Widget build(BuildContext context) => Card(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: EdgeInsets.fromLTRB(16, 16, 16, child == null ? 16 : headerBottom),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                if (icon != null) Padding(padding: const EdgeInsets.only(right: 8), child: Icon(icon, size: iconSize, color: iconColor)),
                Expanded(child: Text(title, style: TextStyle(fontSize: titleSize, height: 1.2, fontWeight: FontWeight.w600, letterSpacing: -titleSize * 0.025))),
              ]),
              if (description != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text(description!, style: descriptionStyle)),
            ]),
          ),
          if (child != null) Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 16), child: child),
        ]),
      );
}

/// shadcn Switch: 44 x 24 track with a 20 px white thumb.
class WebSwitch extends StatelessWidget {
  const WebSwitch({super.key, required this.value, required this.onChanged, required this.label});
  final bool value;
  final ValueChanged<bool> onChanged;
  final String label;

  @override
  Widget build(BuildContext context) => Semantics(
        toggled: value,
        label: label,
        child: InkWell(
          onTap: () => onChanged(!value),
          borderRadius: BorderRadius.circular(99),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              width: 44,
              height: 24,
              padding: const EdgeInsets.all(2),
              alignment: value ? Alignment.centerRight : Alignment.centerLeft,
              decoration: BoxDecoration(color: value ? AppColors.primary : AppColors.border, borderRadius: BorderRadius.circular(99)),
              child: const DecoratedBox(
                decoration: BoxDecoration(color: Colors.white, shape: BoxShape.circle, boxShadow: [BoxShadow(color: Color(0x33000000), blurRadius: 4, offset: Offset(0, 1))]),
                child: SizedBox(width: 20, height: 20),
              ),
            ),
          ),
        ),
      );
}

/// Label and hint on the left, switch on the right.
class SwitchRow extends StatelessWidget {
  SwitchRow({super.key, required this.title, required this.hint, required this.value, required this.onChanged, this.icon, this.iconSize = 14, this.titleSize = 14, TextStyle? hintStyle}) : hintStyle = hintStyle ?? mutedXs;
  final String title;
  final String hint;
  final bool value;
  final ValueChanged<bool> onChanged;
  final IconData? icon;
  final double iconSize;
  final double titleSize;
  final TextStyle hintStyle;

  @override
  Widget build(BuildContext context) => Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              if (icon != null) Padding(padding: const EdgeInsets.only(right: 6), child: Icon(icon, size: iconSize)),
              Expanded(child: Text(title, style: TextStyle(fontSize: titleSize, fontWeight: FontWeight.w500))),
            ]),
            const SizedBox(height: 2),
            Text(hint, style: hintStyle),
          ]),
        ),
        const SizedBox(width: 16),
        WebSwitch(value: value, onChanged: onChanged, label: title),
      ]);
}
