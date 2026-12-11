import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import 'core/session.dart';
import 'features/analytics/analytics_screen.dart';
import 'features/auth/gate_screens.dart';
import 'features/auth/login_screen.dart';
import 'features/dashboard/dashboard_screen.dart';
import 'features/expense_form/batch_form_screen.dart';
import 'features/expense_form/expense_form_screen.dart';
import 'features/expenses/batch_review_screen.dart';
import 'features/expenses/expense_detail_screen.dart';
import 'features/expenses/expenses_screen.dart';
import 'features/money/balance_history_screen.dart';
import 'features/money/transfer_offers_screen.dart';
import 'features/notifications/notification_settings_screen.dart';
import 'features/notifications/notifications_screen.dart';
import 'features/reports/my_reports_screen.dart';
import 'features/settings/help_screen.dart';
import 'features/settings/settings_screen.dart';
import 'features/shell/app_shell.dart';

NoTransitionPage<void> _page(GoRouterState state, Widget child) => NoTransitionPage(key: state.pageKey, child: child);

final rootNavigatorKey = GlobalKey<NavigatorState>();

final router = GoRouter(
  navigatorKey: rootNavigatorKey,
  initialLocation: '/dashboard',
  refreshListenable: Session.instance,
  redirect: (context, state) {
    final path = state.matchedLocation;
    if (session.loading) return path == '/loading' || path == '/auth' ? null : '/loading';
    if (!session.signedIn) return path == '/auth' ? null : '/auth';
    if (session.orgBlocked) return path == '/blocked' ? null : '/blocked';
    if (!session.isEmployee) return path == '/not-employee' ? null : '/not-employee';
    if (const ['/auth', '/loading', '/blocked', '/not-employee'].contains(path)) return '/dashboard';
    return null;
  },
  routes: [
    GoRoute(path: '/auth', builder: (_, _) => const LoginScreen()),
    GoRoute(path: '/loading', builder: (_, _) => const SplashScreen()),
    GoRoute(path: '/blocked', builder: (_, _) => const BlockedScreen()),
    GoRoute(path: '/not-employee', builder: (_, _) => const NotEmployeeScreen()),
    ShellRoute(
      builder: (_, state, child) => AppShell(location: state.uri.path, child: child),
      routes: [
        GoRoute(path: '/dashboard', pageBuilder: (_, state) => _page(state, const DashboardScreen())),
        GoRoute(path: '/expenses', pageBuilder: (_, state) => _page(state, const ExpensesScreen())),
        GoRoute(
          path: '/expenses/new',
          pageBuilder: (_, state) => _page(state, ExpenseFormScreen(key: state.pageKey, prefill: state.extra as Map<String, dynamic>?)),
        ),
        GoRoute(path: '/expenses/batch/new', pageBuilder: (_, state) => _page(state, const BatchFormScreen())),
        GoRoute(
          path: '/expenses/batch/:batchId/review',
          pageBuilder: (_, state) => _page(state, BatchReviewScreen(batchId: state.pathParameters['batchId']!)),
        ),
        GoRoute(
          path: '/expenses/:id',
          pageBuilder: (_, state) => _page(state, ExpenseDetailScreen(key: state.pageKey, expenseId: state.pathParameters['id']!)),
        ),
        GoRoute(
          path: '/expenses/:id/edit',
          pageBuilder: (_, state) => _page(state, ExpenseFormScreen(key: state.pageKey, expenseId: state.pathParameters['id']!)),
        ),
        GoRoute(path: '/balance-history', pageBuilder: (_, state) => _page(state, const BalanceHistoryScreen())),
        GoRoute(path: '/transfer-offers', pageBuilder: (_, state) => _page(state, const TransferOffersScreen())),
        GoRoute(path: '/my-reports', pageBuilder: (_, state) => _page(state, const MyReportsScreen())),
        GoRoute(path: '/analytics', pageBuilder: (_, state) => _page(state, const AnalyticsScreen())),
        GoRoute(path: '/notifications', pageBuilder: (_, state) => _page(state, const NotificationsScreen())),
        GoRoute(path: '/notification-settings', pageBuilder: (_, state) => _page(state, const NotificationSettingsScreen())),
        GoRoute(path: '/settings', pageBuilder: (_, state) => _page(state, const SettingsScreen())),
        GoRoute(path: '/help', pageBuilder: (_, state) => _page(state, const HelpScreen())),
      ],
    ),
  ],
);
