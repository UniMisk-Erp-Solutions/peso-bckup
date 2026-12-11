import 'package:flutter/material.dart';

import '../../core/theme.dart';
import '../../widgets/logo.dart';
import 'badges.dart';

/// Two rows so nothing is cut off: logo, page and actions on top; the
/// employee's full name and balance below. One compact row on short screens.
class TopBar extends StatelessWidget {
  const TopBar({
    super.key,
    required this.title,
    required this.organization,
    required this.name,
    required this.role,
    required this.unread,
    required this.onNotifications,
    required this.onHelp,
    required this.onProfile,
    this.logoUrl,
    this.balance,
    this.negative = false,
    this.helpLabel,
    this.profileLabel,
  });

  final String title, organization, name, role;
  final String? logoUrl, balance, helpLabel, profileLabel;
  final bool negative;
  final int unread;
  final VoidCallback onNotifications, onHelp, onProfile;

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    final short = screen.height < 500;
    final narrow = screen.width < 360;
    final logo = Container(
      width: narrow ? 42 : 48,
      height: narrow ? 42 : 48,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.border),
        boxShadow: const [BoxShadow(color: Color(0x14000000), blurRadius: 8, offset: Offset(0, 2))],
      ),
      child: logoUrl == null
          ? LogoMark(height: narrow ? 30 : 36)
          : Padding(
              padding: const EdgeInsets.all(4),
              child: Image.network(logoUrl!, fit: BoxFit.contain, errorBuilder: (_, _, _) => const LogoMark(height: 34)),
            ),
    );

    Widget action(String tip, VoidCallback onPressed, Widget icon) => IconButton(
      tooltip: tip,
      onPressed: onPressed,
      visualDensity: narrow ? VisualDensity.compact : null,
      padding: EdgeInsets.zero,
      constraints: BoxConstraints(minWidth: narrow ? 36 : 42, minHeight: 42),
      icon: icon,
    );

    final amount = balance == null
        ? null
        : Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: (negative ? AppColors.destructive : AppColors.success).withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(99),
            ),
            child: Text(
              balance!,
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: negative ? AppColors.destructive : AppColors.success),
            ),
          );

    final small = TextStyle(fontSize: 12, color: AppColors.mutedForeground);
    return Material(
      color: Colors.white,
      elevation: 1,
      shadowColor: const Color(0x33000000),
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: EdgeInsets.fromLTRB(12, 8, narrow ? 4 : 8, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  logo,
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: narrow ? 16 : 18, fontWeight: FontWeight.w700),
                        ),
                        Text(short ? '$organization · $name' : organization, maxLines: 1, overflow: TextOverflow.ellipsis, style: small),
                      ],
                    ),
                  ),
                  if (short && amount != null)
                    Flexible(
                      child: FittedBox(fit: BoxFit.scaleDown, child: amount),
                    ),
                  action('Notifications', onNotifications, CountBadge(unread, child: const Icon(Icons.notifications_outlined))),
                  action(helpLabel ?? 'Help', onHelp, const Icon(Icons.help_outline)),
                  action(profileLabel ?? 'Profile', onProfile, const Icon(Icons.account_circle_outlined)),
                ],
              ),
              if (!short)
                Padding(
                  padding: const EdgeInsets.only(top: 6, right: 4),
                  child: SizedBox(
                    width: double.infinity,
                    // Wraps the balance under the name when both do not fit.
                    child: Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 10,
                      runSpacing: 4,
                      children: [
                        Text.rich(
                          TextSpan(
                            children: [
                              TextSpan(
                                text: name,
                                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.foreground),
                              ),
                              TextSpan(text: ' · $role', style: small.copyWith(fontSize: 11)),
                            ],
                          ),
                        ),
                        ?amount,
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
