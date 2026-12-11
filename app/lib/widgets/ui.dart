import 'package:flutter/material.dart';

import '../core/i18n.dart';
import '../core/theme.dart';

export '../core/format.dart';
export '../core/i18n.dart';

/// Narrow screen or large text, where one-line controls and side-by-side tiles run out of room.
bool isTight(BuildContext context) =>
    MediaQuery.sizeOf(context).width < 340 || MediaQuery.textScalerOf(context).scale(10) > 13;

/// A value beside other content: at most [fraction] of the screen wide, shrinking rather than overflowing.
class CappedValue extends StatelessWidget {
  const CappedValue({super.key, required this.child, this.fraction = 0.35});
  final Widget child;
  final double fraction;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
        constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * fraction),
        child: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerRight, child: child),
      );
}

/// Scrollable page body: pull to refresh, centred and width-limited on tablets.
class AppPage extends StatelessWidget {
  const AppPage({super.key, required this.children, this.onRefresh, this.controller});
  final List<Widget> children;
  final Future<void> Function()? onRefresh;
  final ScrollController? controller;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final side = width > 752 ? (width - 720) / 2 : (width < 360 ? 10.0 : 16.0);
    final list = ListView(
      controller: controller,
      physics: const AlwaysScrollableScrollPhysics(),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      // The bottom inset is the floating menu: the last item must scroll clear of it.
      padding: EdgeInsets.fromLTRB(side, 16, side, 24 + MediaQuery.paddingOf(context).bottom),
      children: children,
    );
    return onRefresh == null ? list : RefreshIndicator(onRefresh: onRefresh!, child: list);
  }
}

class PageTitle extends StatelessWidget {
  const PageTitle(this.title, {super.key, this.subtitle, this.trailing});
  final String title;
  final String? subtitle;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
              if (subtitle != null)
                Text(subtitle!, style: TextStyle(color: AppColors.mutedForeground, fontSize: 13)),
            ]),
          ),
          if (trailing != null) trailing!,
        ]),
      );
}

/// White bordered card with an optional title, like the website's Card.
class AppCard extends StatelessWidget {
  const AppCard({super.key, this.title, this.subtitle, this.trailing, required this.child, this.onTap, this.color, this.gap = 12});
  final String? title;
  final String? subtitle;
  final Widget? trailing;
  final Widget child;
  final VoidCallback? onTap;
  final Color? color;
  final double gap;

  @override
  Widget build(BuildContext context) => Padding(
        padding: EdgeInsets.only(bottom: gap),
        child: Card(
          color: color,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                if (title != null) ...[
                  Row(children: [
                    Expanded(child: Text(title!, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600))),
                    if (trailing != null) trailing!,
                  ]),
                  if (subtitle != null)
                    Text(subtitle!, style: TextStyle(color: AppColors.mutedForeground, fontSize: 13)),
                  const SizedBox(height: 10),
                ],
                child,
              ]),
            ),
          ),
        ),
      );
}

/// Label on the left, value on the right; wraps instead of overflowing.
class InfoRow extends StatelessWidget {
  const InfoRow(this.label, this.value, {super.key, this.bold = false});
  final String label;
  final String value;
  final bool bold;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(flex: 2, child: Text(label, style: TextStyle(color: AppColors.mutedForeground))),
          const SizedBox(width: 12),
          Expanded(
            flex: 3,
            child: Text(value, textAlign: TextAlign.right, style: TextStyle(fontWeight: bold ? FontWeight.w700 : FontWeight.w500)),
          ),
        ]),
      );
}

Color statusColor(String? status) => switch (status) {
      'approved' || 'paid' => AppColors.success,
      'verified' || 'level_1_verified' || 'level_2_verified' => AppColors.primary,
      'submitted' || 'under_review' || 'edited' => AppColors.warning,
      'rejected' => AppColors.destructive,
      _ => AppColors.mutedForeground,
    };

String statusLabel(String? status) {
  final s = status ?? 'draft';
  final words = s.split('_').map((w) => w.isEmpty ? w : '${w[0].toUpperCase()}${w.substring(1)}').join(' ');
  return t('common:status.$s', null, words);
}

class StatusBadge extends StatelessWidget {
  const StatusBadge(this.status, {super.key});
  final String? status;

  @override
  Widget build(BuildContext context) {
    final c = statusColor(status);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
      decoration: BoxDecoration(color: c.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(99), border: Border.all(color: c.withValues(alpha: 0.35))),
      child: Text(statusLabel(status), style: TextStyle(color: c, fontSize: 12, fontWeight: FontWeight.w600)),
    );
  }
}

class LoadingView extends StatelessWidget {
  const LoadingView({super.key, this.label});
  final String? label;

  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const CircularProgressIndicator(),
            if (label != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(label!)),
          ]),
        ),
      );
}

class EmptyState extends StatelessWidget {
  const EmptyState(this.message, {super.key, this.icon = Icons.inbox_outlined, this.action});
  final String message;
  final IconData icon;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 16),
        child: Column(children: [
          Icon(icon, size: 40, color: AppColors.mutedForeground),
          const SizedBox(height: 8),
          Text(message, textAlign: TextAlign.center, style: TextStyle(color: AppColors.mutedForeground)),
          if (action != null) Padding(padding: const EdgeInsets.only(top: 12), child: action),
        ]),
      );
}

class ErrorState extends StatelessWidget {
  const ErrorState(this.message, {super.key, this.onRetry});
  final String message;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) => EmptyState(
        message,
        icon: Icons.error_outline,
        action: onRetry == null ? null : OutlinedButton(onPressed: onRetry, child: Text(t('auth:retry', null, 'Retry'))),
      );
}

/// The website's toast, as a snack bar.
void showToast(BuildContext context, String title, {String? message, bool error = false}) {
  ScaffoldMessenger.maybeOf(context)
    ?..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      behavior: SnackBarBehavior.floating,
      backgroundColor: error ? AppColors.destructive : AppColors.sidebar,
      // A long message at a large text size must not push the bar off a short screen.
      content: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.35),
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: const TextStyle(fontWeight: FontWeight.w700, color: Colors.white)),
            if (message != null) Text(message, style: const TextStyle(color: Colors.white)),
          ]),
        ),
      ),
    ));
}

Future<bool> confirmDialog(BuildContext context, {required String title, String? message, String? confirmLabel, bool destructive = false}) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      scrollable: true,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
      title: Text(title),
      content: message == null ? null : Text(message),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(t('common:cancel', null, 'Cancel'))),
        FilledButton(
          style: destructive ? FilledButton.styleFrom(backgroundColor: AppColors.destructive) : null,
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(confirmLabel ?? t('common:confirm', null, 'Confirm')),
        ),
      ],
    ),
  );
  return ok == true;
}

/// Message text of a PostgREST / Auth / function error.
String errorText(Object e) {
  try {
    final m = (e as dynamic).message;
    if (m is String && m.isNotEmpty) return m;
  } catch (_) {}
  return '$e'.replaceFirst('Exception: ', '');
}
