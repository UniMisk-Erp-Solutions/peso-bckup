import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/db.dart';
import '../../core/prefs.dart';
import '../../core/return_money.dart';
import '../../core/session.dart';
import '../../core/theme.dart';
import '../../widgets/ui.dart';
import '../money/pending_offers_card.dart';
import '../notifications/notification_store.dart' show translateNotification;
import 'old_money.dart';
import '../../core/debounce.dart';
import 'action_bar.dart';

class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key});
  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _Stats {
  num count = 0, pending = 0, balance = 0;
  bool monthEnd = false;
  String? asOf;
}

class _DashboardScreenState extends State<DashboardScreen> {
  final _later = Debouncer();
  _Stats _stats = _Stats();
  String _month = 'all';
  String _shownMonth = 'all'; // the month the figures on screen belong to
  List<String> _months = ['all'];
  List<Map<String, dynamic>> _notifications = [];
  bool _loading = true;
  bool _updating = false;
  int _request = 0;
  RealtimeChannel? _channel;
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    _refresh();
    _loadMonths();
    _poll = Timer.periodic(const Duration(seconds: 60), (_) => _loadNotifications());
    _channel = db.channel('dashboard-notifications-${session.userId}')
      ..onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: 'public',
        table: 'notifications',
        filter: PostgresChangeFilter(type: PostgresChangeFilterType.eq, column: 'user_id', value: session.userId),
        callback: (_) => _later.run(_refresh),
      )
      ..subscribe();
  }

  @override
  void dispose() {
    _later.cancel();
    _poll?.cancel();
    if (_channel != null) db.removeChannel(_channel!);
    super.dispose();
  }

  Future<void> _refresh() async {
    await Future.wait([_loadStats(), _loadNotifications(), session.refreshBalance()]);
  }

  Future<void> _loadMonths() async {
    final org = session.organizationId;
    if (org == null) return;
    try {
      final first = await db
          .from('expenses')
          .select('trip_start')
          .eq('organization_id', org)
          .eq('user_id', session.userId)
          .isFilter('deleted_at', null)
          .order('trip_start', ascending: true)
          .limit(1)
          .maybeSingle();
      final start = parseDate(first?['trip_start']);
      if (start == null) return;
      final now = DateTime.now();
      final months = <String>[];
      for (var d = DateTime(now.year, now.month); !d.isBefore(DateTime(start.year, start.month)); d = DateTime(d.year, d.month - 1)) {
        months.add(ymd(d).substring(0, 7));
      }
      if (mounted) setState(() => _months = ['all', ...months]);
    } catch (e) {
      debugPrint('Month range: $e');
    }
  }

  Future<void> _loadStats() async {
    final request = ++_request;
    final month = _month;
    try {
      final next = _Stats();
      final org = session.organizationId;
      String? from, to;
      if (month != 'all') {
        final p = month.split('-').map(int.parse).toList();
        from = ymd(DateTime(p[0], p[1]));
        to = ymd(DateTime(p[0], p[1] + 1));
      }
      try {
        if (org == null) throw Exception('no organization');
        final d = await db.rpc('get_dashboard_stats_v2', params: {'p_organization_id': org, 'p_month_from': from, 'p_month_to_exclusive': to}) as Map;
        next.count = toNum(d['expense_count']);
        next.pending = toNum(d['pending_amount']);
        next.balance = toNum(d['current_balance']);
        final scope = (d['scope'] as Map?) ?? const {};
        next.monthEnd = scope['balance_basis'] == 'month_end';
        next.asOf = scope['balance_as_of'] as String?;
      } catch (e) {
        if (month != 'all') rethrow;
        final rows = await db.from('expenses').select('status, total_amount').eq('user_id', session.userId).isFilter('deleted_at', null);
        next.count = rows.length;
        next.pending = rows
            .where((r) => r['status'] == 'submitted' || r['status'] == 'verified')
            .fold<num>(0, (sum, r) => sum + toNum(r['total_amount']));
        next.balance = session.balance ?? 0;
      }
      if (!mounted || request != _request) return;
      setState(() {
        _stats = next;
        _shownMonth = month;
        _loading = false;
        _updating = false;
      });
    } catch (e) {
      if (!mounted || request != _request) return;
      setState(() {
        _loading = false;
        _updating = false;
        _month = _shownMonth;
      });
      showToast(context, t('dashboard:monthFilter.loadFailedTitle', null, 'Could not load that month'),
          message: t('dashboard:monthFilter.loadFailedBody', null, 'Showing the previous period instead.'), error: true);
    }
  }

  Future<void> _loadNotifications() async {
    try {
      final rows = await db
          .from('notifications')
          .select('*, expenses(title)')
          .eq('user_id', session.userId)
          .order('created_at', ascending: false)
          .limit(2);
      if (mounted) setState(() => _notifications = rows);
    } catch (e) {
      debugPrint('Dashboard notifications: $e');
    }
  }

  String _monthLabel(String m) => m == 'all' ? t('dashboard:monthFilter.allTime', null, 'All time') : formatDate('$m-01', 'MMMM yyyy');

  Widget _header() => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text.rich(TextSpan(text: t('dashboard:subtitle'), children: [
          if (_updating) const TextSpan(text: '  Updating…'),
        ]), style: _xsMuted),
      ]);

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([session, dashboardTheme]),
      builder: (context, _) {
        if (dashboardTheme.value == 'old-money') return const OldMoneyDashboard();
        if (_loading) {
          return AppPage(children: [
            _header(),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 48),
              child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                const SizedBox(width: 32, height: 32, child: CircularProgressIndicator(strokeWidth: 2, color: _blue600)),
                const SizedBox(width: 8),
                Flexible(child: Text(t('dashboard:loading', null, 'Loading dashboard…'), style: const TextStyle(color: _gray600))),
              ]),
            ),
          ]);
        }
        final scoped = _shownMonth != 'all';
        final history = session.hasFlag('employee_transfer_history');
        final balance = _stats.monthEnd ? _stats.balance : (session.balance ?? _stats.balance);
        final month = _monthLabel(_shownMonth);
        return AppPage(onRefresh: _refresh, children: [
          _header(),
          const SizedBox(height: 12),
          DashboardActions(
            primary: (Icons.add, t('dashboard:addExpense', null, 'Add Expense'), () => context.go('/expenses/new')),
            secondary: [
              if (session.hasFlag('allow_batch_expense_entry'))
                (Icons.library_add_outlined, t('dashboard:submitMultiple', null, 'Submit multiple'), () => context.go('/expenses/batch/new')),
              (Icons.undo, t('dashboard:returnMoney', null, 'Return Money'), () => showReturnMoneyDialog(context, fromDashboard: true)),
            ],
          ),
          const SizedBox(height: 16),
          ..._monthFilter(scoped, month),
          const SizedBox(height: 16),
          Opacity(
            opacity: _updating && _month != _shownMonth ? 0.6 : 1,
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              _stat(
                t('dashboard:currentBalance'),
                formatINR(balance),
                _stats.monthEnd
                    ? t('dashboard:monthCards.balanceAsOf', {'date': formatDate(_stats.asOf)}, 'Balance as of {{date}}')
                    : scoped
                        ? t('dashboard:monthCards.balanceToday', null, 'Balance as of today')
                        : history
                            ? t('transfers:balanceHistory.viewBalanceHistory')
                            : t('dashboard:availableBalance'),
                Icons.account_balance_wallet_outlined,
                highlight: true,
                onTap: history && !scoped ? () => context.go('/balance-history') : null,
              ),
              const SizedBox(height: 12),
              _stat(
                t('dashboard:totalExpenses'),
                '${_stats.count.toInt()}',
                scoped ? t('dashboard:monthCards.expensesIn', {'month': month}, 'Expenses · {{month}}') : t('dashboard:allTimeExpenses'),
                Icons.toll_outlined,
              ),
              const SizedBox(height: 12),
              _stat(
                t('dashboard:pendingAmount'),
                formatINR(_stats.pending),
                scoped ? t('dashboard:monthCards.pendingIn', {'month': month}, 'Pending in {{month}}') : t('dashboard:awaitingApproval'),
                Icons.schedule,
              ),
            ]),
          ),
          const SizedBox(height: 16),
          _notificationsCard(),
          const SizedBox(height: 16),
          _recentActivity(),
          const SizedBox(height: 16),
          if (session.hasFlag('transfer_recipient_acceptance')) const PendingTransferOffersCard(),
        ]);
      },
    );
  }

  List<Widget> _monthFilter(bool scoped, String month) {
    final label = Text('${t('dashboard:monthFilter.label', null, 'Month')}:', style: TextStyle(fontSize: 14, color: AppColors.mutedForeground));
    final select = DropdownButtonFormField<String>(
      key: ValueKey('$_month${_months.length}'),
      initialValue: _month,
      isExpanded: true,
      isDense: !isTight(context),
      itemHeight: null,
      menuMaxHeight: 320,
      icon: Icon(Icons.keyboard_arrow_down, size: 16, color: AppColors.mutedForeground),
      style: TextStyle(fontSize: 14, color: AppColors.foreground),
      items: [for (final m in _months) DropdownMenuItem(value: m, child: Text(_monthLabel(m)))],
      onChanged: (v) {
        setState(() {
          _month = v ?? 'all';
          _updating = true;
        });
        _loadStats();
      },
    );
    return [
      Text(t('dashboard:monthFilter.period', null, 'Dashboard period'), style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
      Text(
        '${scoped ? t('dashboard:monthFilter.showing', {'month': month}, 'Showing {{month}}') : t('dashboard:monthFilter.showingAll', null, 'Showing all time')}'
        '${_updating ? ' · ${t('dashboard:monthFilter.updating', null, 'Updating…')}' : ''}',
        style: _xsMuted,
      ),
      if (scoped)
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Text(
            t('dashboard:monthFilter.scopeNote', null,
                'Expense cards use the expense date. Pending items show their status right now. Balances are as of month end.'),
            style: TextStyle(fontSize: 12, color: AppColors.mutedForeground.withValues(alpha: 0.8)),
          ),
        ),
      const SizedBox(height: 8),
      if (isTight(context)) ...[label, const SizedBox(height: 6), select] else Row(children: [label, const SizedBox(width: 8), Expanded(child: select)]),
    ];
  }

  Widget _stat(String title, String value, String description, IconData icon, {bool highlight = false, VoidCallback? onTap}) => _Surface(
        onTap: onTap,
        border: highlight ? Border.all(color: _green200, width: 2) : null,
        gradient: highlight
            ? const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [_green50, _emerald50])
            : null,
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(
              child: Text(title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: highlight ? _green700 : AppColors.foreground)),
            ),
            const SizedBox(width: 8),
            Icon(icon, size: 16, color: highlight ? _green600 : AppColors.mutedForeground),
          ]),
          const SizedBox(height: 8),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(value, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: highlight ? _green800 : AppColors.foreground)),
          ),
          const SizedBox(height: 4),
          Text(description,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: highlight ? _green600 : AppColors.mutedForeground)),
        ]),
      );

  Widget _notificationsCard() => _Surface(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                const Icon(Icons.notifications_none, size: 16),
                const SizedBox(width: 8),
                Expanded(child: Text(t('dashboard:liveNotifications'), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600))),
              ]),
              const SizedBox(height: 6),
              Text(t('dashboard:recentNotificationsDesc'), style: _xsMuted),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (_notifications.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  child: Text(t('dashboard:noNotificationsYet'), textAlign: TextAlign.center, style: _xsMuted),
                ),
              for (final (i, n) in _notifications.indexed) ...[if (i > 0) const SizedBox(height: 8), _notificationTile(n)],
              if (_notifications.isNotEmpty) ...[
                const SizedBox(height: 16),
                const Divider(height: 1),
                const SizedBox(height: 16),
                TextButton(
                  onPressed: () => context.go('/notifications'),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Flexible(child: Text(t('dashboard:viewAllNotifications'))),
                    const SizedBox(width: 8),
                    const Icon(Icons.arrow_forward, size: 16),
                  ]),
                ),
              ],
            ]),
          ),
        ]),
      );

  Widget _recentActivity() => _Surface(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(t('dashboard:recentActivity', null, 'Recent Activity'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          // Hardcoded English on the website.
          Text('Your latest expense submissions', style: TextStyle(fontSize: 14, color: AppColors.mutedForeground)),
          const SizedBox(height: 24),
          Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
            Text('View your recent expenses in the ', style: TextStyle(fontSize: 14, color: AppColors.mutedForeground)),
            InkWell(
              onTap: () => context.go('/expenses'),
              child: Text('My Expenses', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: AppColors.primary)),
            ),
            Text(' section.', style: TextStyle(fontSize: 14, color: AppColors.mutedForeground)),
          ]),
        ]),
      );

  Widget _notificationTile(Map<String, dynamic> n) {
    final display = translateNotification('${n['type']}', '${n['title'] ?? ''}', '${n['message'] ?? ''}');
    final unread = n['read'] != true;
    final (IconData icon, Color iconColor, Color bg, Color edge) = switch (n['type']) {
      'expense_approved' || 'balance_added' => (Icons.check_circle_outline, _green600, _green50, _green200),
      'expense_rejected' => (Icons.cancel_outlined, const Color(0xFFDC2626), const Color(0xFFFEF2F2), const Color(0xFFFECACA)),
      'expense_submitted' || 'expense_assigned' => (Icons.schedule, _blue600, const Color(0xFFEFF6FF), const Color(0xFFBFDBFE)),
      'expense_verified' => (Icons.error_outline, const Color(0xFFCA8A04), const Color(0xFFFEFCE8), const Color(0xFFFEF08A)),
      _ => (Icons.notifications_none, _gray600, Colors.white, const Color(0xFFE5E7EB)),
    };
    return _Surface(
      color: bg,
      border: Border.all(color: unread ? const Color(0xFF60A5FA) : edge, width: unread ? 2 : 1),
      // As on the website: opens the expense, writes nothing.
      onTap: n['expense_id'] == null ? null : () => context.go('/expenses/${n['expense_id']}'),
      padding: const EdgeInsets.all(12),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(padding: const EdgeInsets.only(top: 2), child: Icon(icon, size: 20, color: iconColor)),
        const SizedBox(width: 8),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Flexible(
                child: Text(display.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Color(0xFF111827))),
              ),
              if (unread) ...[
                const SizedBox(width: 8),
                Container(width: 8, height: 8, decoration: const BoxDecoration(color: _blue600, shape: BoxShape.circle)),
              ],
            ]),
            const SizedBox(height: 4),
            Text(display.message, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, color: _gray600)),
            const SizedBox(height: 4),
            Text(formatDate(n['created_at'], 'MMM d, h:mm a'), style: const TextStyle(fontSize: 12, color: Color(0xFF9CA3AF))),
          ]),
        ),
        if (n['expense_id'] != null) const Padding(padding: EdgeInsets.only(left: 8, top: 4), child: Icon(Icons.arrow_forward, size: 16, color: Color(0xFF9CA3AF))),
      ]),
    );
  }
}

TextStyle get _xsMuted => TextStyle(fontSize: 12, color: AppColors.mutedForeground);
const _blue600 = Color(0xFF2563EB);
const _gray600 = Color(0xFF4B5563);
const _green50 = Color(0xFFF0FDF4);
const _green200 = Color(0xFFBBF7D0);
const _green600 = Color(0xFF16A34A);
const _green700 = Color(0xFF15803D);
const _green800 = Color(0xFF166534);
const _emerald50 = Color(0xFFECFDF5);

/// The website's Card: 8px corners, hairline border, small shadow.
class _Surface extends StatelessWidget {
  const _Surface({required this.child, this.onTap, this.color = Colors.white, this.gradient, this.border, this.padding = EdgeInsets.zero});
  final Widget child;
  final VoidCallback? onTap;
  final Color color;
  final Gradient? gradient;
  final Border? border;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) => DecoratedBox(
        decoration: BoxDecoration(
          color: color,
          gradient: gradient,
          border: border ?? Border.all(color: AppColors.border),
          borderRadius: BorderRadius.circular(8),
          boxShadow: const [BoxShadow(color: Color(0x0D000000), blurRadius: 2, offset: Offset(0, 1))],
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(borderRadius: BorderRadius.circular(8), onTap: onTap, child: Padding(padding: padding, child: child)),
        ),
      );
}
