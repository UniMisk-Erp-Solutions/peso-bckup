import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:go_router/go_router.dart';

import '../../core/db.dart';
import '../../core/session.dart';
import '../../core/theme.dart';
import '../../widgets/ui.dart';
import '../money/offer_prompt.dart';
import '../notifications/notification_listener_host.dart';
import '../settings/profile_sheet.dart';
import 'activity.dart';
import 'badges.dart';
import 'glass_nav.dart';
import 'top_bar.dart';

/// The website's phone shell: top bar, five bottom tabs with a New button, More sheet.
class AppShell extends StatefulWidget {
  const AppShell({super.key, required this.location, required this.child});
  final String location;
  final Widget child;

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  final _badges = Badges();
  bool _moreOpen = false;
  bool _navHidden = false;

  bool _onScroll(UserScrollNotification n) {
    if (n.metrics.axis != Axis.vertical) return false;
    // A page too short to scroll keeps its menu.
    final hide = switch (n.direction) {
      ScrollDirection.reverse => n.metrics.maxScrollExtent > 80,
      ScrollDirection.forward => false,
      _ => _navHidden,
    };
    if (hide != _navHidden) setState(() => _navHidden = hide);
    return false;
  }

  @override
  void didUpdateWidget(AppShell old) {
    super.didUpdateWidget(old);
    // Counts change when notifications are read or offers answered.
    if (old.location != widget.location) {
      _badges.refresh();
      _navHidden = false;
    }
  }

  @override
  void dispose() {
    _badges.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _badges.start();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      await ensureActivityNotice(context);
      if (mounted) await maybeShowTransferOfferPrompt(context);
    });
  }

  int get _index {
    final l = widget.location;
    if (l == '/dashboard') return 0;
    if (l == '/expenses/new') return 2;
    if (l.startsWith('/expenses')) return 1;
    if (l.startsWith('/settings')) return 3;
    return 4;
  }

  /// lib/pageTitle.ts
  String get _title {
    final l = widget.location;
    const titles = {
      '/dashboard': 'Dashboard',
      '/expenses': 'My Expenses',
      '/expenses/new': 'New Expense',
      '/expenses/batch/new': 'New Batch',
      '/my-reports': 'My Reports',
      '/balance-history': 'Balance History',
      '/settings': 'Settings',
      '/analytics': 'Analytics',
      '/transfer-offers': 'Transfer Offers',
      '/notifications': 'Notifications',
      '/help': 'Help & Tutorial',
      '/notification-settings': 'Notification Settings',
    };
    final exact = titles[l];
    if (exact != null) return exact;
    if (RegExp(r'^/expenses/[^/]+/edit$').hasMatch(l)) return 'Edit Expense';
    if (RegExp(r'^/expenses/batch/[^/]+/review$').hasMatch(l)) return 'Review Batch';
    if (RegExp(r'^/expenses/[^/]+$').hasMatch(l)) return 'Expense Details';
    return 'PesoWise';
  }

  void _tap(int i) {
    switch (i) {
      case 0:
        context.go('/dashboard');
      case 1:
        context.go('/expenses');
      case 2:
        context.go('/expenses/new');
      case 3:
        context.go('/settings');
      default:
        _more();
    }
  }

  void _more() {
    setState(() => _moreOpen = true);
    final items = <(String, IconData, String)>[
      if (session.hasFlag('employee_transfer_history')) ('/balance-history', Icons.account_balance_wallet_outlined, 'balanceHistory'),
      if (session.hasFlag('teams_enabled')) ('/my-reports', Icons.description_outlined, 'myReports'),
      if (session.hasFlag('transfer_recipient_acceptance')) ('/transfer-offers', Icons.swap_horiz, 'transferOffers'),
      ('/analytics', Icons.bar_chart, 'analytics'),
      ('/notifications', Icons.notifications_outlined, 'notifications'),
      ('/help', Icons.help_outline, 'help'),
    ];
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheet) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (path, icon, key) in items)
                ListTile(
                  leading: Icon(icon),
                  trailing: switch (key) {
                    'notifications' => _count(_badges.unread),
                    'transferOffers' => _count(_badges.offers),
                    _ => null,
                  },
                  title: Text(t('nav:$key')),
                  selected: widget.location == path,
                  onTap: () {
                    Navigator.pop(sheet);
                    context.go(path);
                  },
                ),
              const Divider(),
              ListTile(
                leading: Icon(Icons.logout, color: AppColors.destructive),
                title: Text(t('nav:signOut'), style: TextStyle(color: AppColors.destructive)),
                onTap: () {
                  Navigator.pop(sheet);
                  session.signOut();
                },
              ),
            ],
          ),
        ),
      ),
    ).whenComplete(() {
      if (mounted) setState(() => _moreOpen = false);
    });
  }

  Widget? _count(int n) => n == 0 ? null : CountBadge(n, child: const SizedBox(width: 8, height: 8));

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: widget.location == '/dashboard',
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        context.go(widget.location.startsWith('/expenses/') ? '/expenses' : '/dashboard');
      },
      child: ListenableBuilder(
        listenable: Listenable.merge([session, _badges]),
        builder: (context, _) {
          final logo = session.organization?['logo_url'] as String?;
          final logoUrl = logo == null || logo.isEmpty ? null : (logo.startsWith('http') ? logo : db.storage.from('organization-logos').getPublicUrl(logo));
          return Scaffold(
            // Pages run the full height behind the clear menu.
            extendBody: true,
            body: Column(
              children: [
                TopBar(
                  title: _title,
                  organization: session.organization?['name'] as String? ?? 'PesoWise',
                  name: session.userName,
                  role: session.roleLabel,
                  logoUrl: logoUrl,
                  balance: session.balance == null ? null : formatINR(session.balance),
                  negative: (session.balance ?? 0) < 0,
                  unread: _badges.unread,
                  helpLabel: t('nav:help'),
                  profileLabel: t('nav:editProfile'),
                  onNotifications: () => context.go('/notifications'),
                  onHelp: () => context.go('/help'),
                  onProfile: () => showProfileSheet(context),
                ),
                Expanded(
                  // Built inside the body so the padding it reads includes the menu's height.
                  child: Builder(
                    builder: (context) => MediaQuery.removePadding(
                      context: context,
                      removeTop: true,
                      child: NotificationListener<UserScrollNotification>(
                        onNotification: _onScroll,
                        child: NotificationListenerHost(
                          child: ActivityTracker(child: RepaintBoundary(child: widget.child)),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            // Slides out of the way while reading down a page, back on scrolling up.
            bottomNavigationBar: AnimatedSlide(
              offset: _navHidden ? const Offset(0, 1.4) : Offset.zero,
              duration: const Duration(milliseconds: 260),
              curve: Curves.easeOutCubic,
              child: GlassNavBar(
                index: _moreOpen ? 4 : _index,
                onTap: _tap,
                items: [
                  const NavItem(Icons.home_outlined, 'Home'),
                  const NavItem(Icons.receipt_long_outlined, 'Expenses'),
                  const NavItem(Icons.add, 'New'),
                  const NavItem(Icons.settings_outlined, 'Settings'),
                  NavItem(Icons.more_horiz, 'More', count: _badges.unread + _badges.offers),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
