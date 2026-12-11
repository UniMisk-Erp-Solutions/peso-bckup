import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../core/db.dart';
import '../../core/session.dart';

import '../../core/theme.dart';
import '../../widgets/ui.dart';
import 'web_widgets.dart';

typedef Json = Map<String, dynamic>;

const _defaultPageSize = 25;

const _entryLabels = <String, String>{
  'historical_opening': 'Opening Balance',
  'allocation': 'Allocation',
  'manual_adjustment': 'Adjustment',
  'cash_transfer_in': 'Cash Transfer',
  'cash_transfer_out': 'Cash Transfer',
  'bank_transfer': 'Bank Transfer',
  'expense_deduction': 'Expense Deduction',
  'reversal': 'Reversal',
  'correction': 'Correction',
  'historical_balance_update': 'Balance Update',
  'historical_anchor_recalculation': 'Balance Recalculation',
  'opening_credit': 'Opening Balance Credit',
  'balance_credit': 'Balance Credit',
  'credit_reversal': 'Reversal',
};

String _date(Object? iso) {
  final d = parseDate(iso);
  return d == null ? '-' : DateFormat('d MMM yyyy').format(d);
}

class BalanceHistoryScreen extends StatefulWidget {
  const BalanceHistoryScreen({super.key});
  @override
  State<BalanceHistoryScreen> createState() => _BalanceHistoryScreenState();
}

class _BalanceHistoryScreenState extends State<BalanceHistoryScreen> {
  int _page = 1;
  int _pageSize = _defaultPageSize;
  List<Json> _rows = [];
  int _total = 0;
  bool _loading = true, _error = false, _fetching = false;
  int _request = 0;

  int _ledgerPage = 1;
  List<Json> _ledger = [];
  int _ledgerTotal = 0;
  bool _ledgerLoading = true, _ledgerError = false;
  int _ledgerRequest = 0;
  bool _redirected = false;

  bool get _enabled => session.hasFlag('employee_transfer_history');
  bool get _canLoad => session.signedIn && session.isEmployee && _enabled && session.organizationId != null;

  @override
  void initState() {
    super.initState();
    session.addListener(_onSession);
    _onSession();
    _loadCredits();
    _loadLedger();
  }

  @override
  void dispose() {
    session.removeListener(_onSession);
    super.dispose();
  }

  void _onSession() {
    if (!session.signedIn) return;
    if (!_enabled || !session.isEmployee) {
      if (_redirected) return;
      _redirected = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) context.go('/dashboard');
      });
    } else if (mounted) {
      setState(() {});
    }
  }

  Future<void> _loadCredits({bool refresh = false}) async {
    if (!_canLoad) return;
    final request = ++_request;
    setState(() {
      _fetching = true;
      if (!refresh) {
        _loading = true;
        _error = false;
      }
    });
    try {
      final data = await db.rpc('get_my_balance_transfer_history', params: {
        'p_organization_id': session.organizationId,
        'p_limit': _pageSize,
        'p_offset': (_page - 1) * _pageSize,
      });
      if (!mounted || request != _request) return;
      _rows = List<Json>.from((data as List?) ?? const []);
      _total = _rows.isEmpty ? 0 : toNum(_rows.first['total_count']).toInt();
      _error = false;
    } catch (e) {
      debugPrint('Balance history: $e');
      if (!mounted || request != _request) return;
      _error = true;
    }
    setState(() => _loading = _fetching = false);
    // Never sit on a page that no longer exists.
    final pages = _total <= 0 ? 1 : (_total / _pageSize).ceil();
    if (_page > pages) {
      _page = pages;
      _loadCredits();
    }
  }

  Future<void> _loadLedger() async {
    if (!_canLoad) return;
    final request = ++_ledgerRequest;
    setState(() {
      _ledgerLoading = true;
      _ledgerError = false;
    });
    try {
      final data = await db.rpc('get_my_unified_balance_timeline_v3', params: {
        'p_organization_id': session.organizationId,
        'p_limit': _defaultPageSize,
        'p_offset': (_ledgerPage - 1) * _defaultPageSize,
      });
      if (!mounted || request != _ledgerRequest) return;
      _ledger = List<Json>.from((data as List?) ?? const []);
      _ledgerTotal = _ledger.isEmpty ? 0 : toNum(_ledger.first['total_count']).toInt();
    } catch (e) {
      debugPrint('Balance ledger: $e');
      if (!mounted || request != _ledgerRequest) return;
      _ledgerError = true;
    }
    setState(() => _ledgerLoading = false);
  }

  // As on the website, Refresh reloads the credits and balance, not the ledger.
  Future<void> _refresh() async {
    await Future.wait([_loadCredits(refresh: true), session.refreshBalance()]);
  }

  String _paymentMode(Object? mode) => switch (mode) {
        'bank_transfer' => t('transfers:balanceHistory.bankTransfer'),
        'cash' => t('transfers:balanceHistory.cash'),
        _ => t('transfers:balanceHistory.notRecorded'),
      };

  static Widget _spinnerRow() =>
      const Padding(padding: EdgeInsets.symmetric(vertical: 32), child: Center(child: WebSpinner(size: 24)));

  static Widget _message(String text) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 32),
        child: Text(text, textAlign: TextAlign.center, style: textSm),
      );

  Widget _summary(BuildContext context, String title, Color titleColor, IconData icon, Color iconColor, Widget child,
      {Color? border, double borderWidth = 1, Gradient? gradient}) {
    return WebCard(
      border: border ?? AppColors.border,
      borderWidth: borderWidth,
      gradient: gradient,
      child: Padding(
        padding: EdgeInsets.all(cardPad(context)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(child: Text(title, style: labelStyle.copyWith(color: titleColor))),
            Icon(icon, size: 16, color: iconColor),
          ]),
          const SizedBox(height: 8),
          Align(alignment: Alignment.centerLeft, child: child),
        ]),
      ),
    );
  }

  Widget _amount(String text, Color color) => FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerLeft,
        child: Text(text, style: TextStyle(fontSize: 20, height: 1.4, fontWeight: FontWeight.w700, color: color)),
      );

  /// A titled card whose body is narrower than its header, with the pager along the bottom.
  Widget _section(BuildContext context, String title, String description, Widget body, Widget? pager) {
    final pad = cardPad(context);
    final side = isTight(context) ? 8.0 : 12.0; // px-3
    return WebCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: EdgeInsets.all(pad),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: AppColors.foreground)),
            const SizedBox(height: 6),
            Text(description, style: textSm),
          ]),
        ),
        Padding(padding: EdgeInsets.fromLTRB(side, 0, side, pad), child: body),
        ?pager,
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_enabled || !session.isEmployee) return const SizedBox.shrink();
    final last = _page == 1 && !_error && _rows.isNotEmpty ? _rows.first : null;
    const gap = SizedBox(height: 16);

    return AppPage(onRefresh: _refresh, children: [
      Text(t('transfers:balanceHistory.pageDescription'), style: textSm),
      gap,
      Align(
        alignment: Alignment.centerLeft,
        child: OutlinedButton.icon(
          style: outlineStyle(small: true),
          onPressed: _fetching ? null : _refresh,
          icon: _fetching ? const WebSpinner() : const Icon(Icons.refresh),
          label: Text(t('common:refresh', null, 'Refresh')),
        ),
      ),
      gap,
      _summary(
        context,
        t('transfers:balanceHistory.currentBalance'),
        Tw.green700,
        Icons.account_balance_wallet_outlined,
        Tw.green600,
        _amount(formatINR(session.balance ?? 0), Tw.green800),
        border: Tw.green200,
        borderWidth: 2,
        gradient: const LinearGradient(
            begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [Tw.green50, Tw.emerald50]),
      ),
      const SizedBox(height: 12),
      _summary(
        context,
        t('transfers:balanceHistory.lastCredit'),
        AppColors.foreground,
        Icons.vertical_align_bottom,
        AppColors.mutedForeground,
        last == null
            ? Text(t('transfers:balanceHistory.noLastCredit'), style: textSm)
            : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                _amount('+${formatINR(toNum(last['amount']))}', Tw.green700),
                const SizedBox(height: 4),
                Text(_date(last['transferred_at']), style: textXs),
              ]),
      ),
      gap,
      _section(
        context,
        t('transfers:balanceHistory.recentCredits'),
        t('transfers:balanceHistory.expenseHistoryNote'),
        _credits(),
        !_loading && !_error && _total > 0
            ? _Pagination(
                page: _page,
                pageSize: _pageSize,
                total: _total,
                onPage: (p) {
                  _page = p;
                  _loadCredits();
                },
                onPageSize: (s) {
                  _pageSize = s;
                  _page = 1;
                  _loadCredits();
                },
              )
            : null,
      ),
      gap,
      _section(
        context,
        'Balance Ledger',
        'Every recorded change to your balance, in chronological order: opening balances, '
            'balance credits, allocations, cash transfers, adjustments, and expense deductions '
            "(shown on the expense's own date, not when it was approved).",
        _ledgerBody(),
        !_ledgerLoading && !_ledgerError && _ledgerTotal > 0
            ? _Pagination(
                page: _ledgerPage,
                pageSize: _defaultPageSize,
                total: _ledgerTotal,
                onPage: (p) {
                  _ledgerPage = p;
                  _loadLedger();
                },
                // The website ignores the size choice here and returns to page 1.
                onPageSize: (_) {
                  _ledgerPage = 1;
                  _loadLedger();
                },
              )
            : null,
      ),
    ]);
  }

  Widget _credits() {
    if (_loading) return _spinnerRow();
    if (_error) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 32),
        child: Column(children: [
          Text(t('transfers:balanceHistory.loadError'), textAlign: TextAlign.center, style: textSm),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            style: outlineStyle(small: true),
            onPressed: _refresh,
            icon: const Icon(Icons.refresh),
            label: Text(t('transfers:balanceHistory.retry')),
          ),
        ]),
      );
    }
    if (_rows.isEmpty) return _message(t('transfers:balanceHistory.noCredits'));
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final (i, r) in _rows.indexed)
        Container(
          padding: const EdgeInsets.symmetric(vertical: 12),
          decoration:
              BoxDecoration(border: i == 0 ? null : Border(top: BorderSide(color: AppColors.border))),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 12,
                children: [
                  Text('+${formatINR(toNum(r['amount']))}',
                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: Tw.green700)),
                  Text(_date(r['transferred_at']), style: textXs),
                ]),
            const SizedBox(height: 4),
            Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
              WebBadge(_paymentMode(r['payment_mode'])),
              Text(
                '${r['credited_by_name'] ?? ''}'.trim().isNotEmpty
                    ? '${r['credited_by_name']}'
                    : t('transfers:balanceHistory.systemCredit'),
                style: textXs,
              ),
            ]),
          ]),
        ),
    ]);
  }

  /// The ledger is a table on a phone too; it scrolls sideways.
  Widget _ledgerBody() {
    if (_ledgerLoading) return _spinnerRow();
    if (_ledgerError) return _message('Could not load your balance ledger.');
    if (_ledger.isEmpty) return _message('No ledger entries yet.');

    Widget cell(Widget child) => TableCell(
          verticalAlignment: TableCellVerticalAlignment.middle,
          child: Padding(padding: const EdgeInsets.all(16), child: child),
        );
    Widget text(String value, [TextStyle? style]) =>
        Text(value, softWrap: false, style: const TextStyle(fontSize: 14).merge(style));
    final line = BorderSide(color: AppColors.border);

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Table(
        defaultColumnWidth: const IntrinsicColumnWidth(),
        children: [
          TableRow(
            decoration: BoxDecoration(border: Border(bottom: line)),
            children: [
              for (final h in const ['Date', 'Type', 'Transaction', 'Amount', 'Balance After', 'Note'])
                cell(text(h, TextStyle(fontWeight: FontWeight.w500, color: AppColors.mutedForeground))),
            ],
          ),
          for (final (i, e) in _ledger.indexed)
            TableRow(
              decoration: BoxDecoration(border: i == _ledger.length - 1 ? null : Border(bottom: line)),
              children: [
                cell(text(_date(e['effective_at']))),
                cell(Align(
                  alignment: Alignment.centerLeft,
                  child: WebBadge(_entryLabels[e['event_type']] ?? '${e['event_type']}'),
                )),
                cell(text('${e['transaction_number'] ?? '—'}',
                    const TextStyle(fontFamily: 'monospace', color: Tw.blue600))),
                cell(text(
                    '${toNum(e['amount_delta']) >= 0 ? '+' : ''}${formatINR(toNum(e['amount_delta']))}',
                    TextStyle(
                        fontWeight: FontWeight.w600,
                        color: toNum(e['amount_delta']) >= 0 ? Tw.green700 : Tw.red600))),
                cell(text(formatINR(toNum(e['calculated_balance_after'])))),
                cell(ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 240),
                  child: Text('${e['note'] ?? ''}'.isEmpty ? '—' : '${e['note']}',
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: textSm),
                )),
              ],
            ),
        ],
      ),
    );
  }
}

/// ListPagination as a phone shows it: rows per page and range, then the page buttons.
class _Pagination extends StatelessWidget {
  const _Pagination(
      {required this.page, required this.pageSize, required this.total, required this.onPage, required this.onPageSize});
  final int page, pageSize, total;
  final ValueChanged<int> onPage;
  final ValueChanged<int> onPageSize;

  /// getVisiblePageNumbers; -1 is an ellipsis.
  static List<int> visible(int page, int totalPages) {
    const maxVisible = 7;
    if (totalPages <= maxVisible) return [for (var i = 1; i <= totalPages; i++) i];
    const half = (maxVisible - 2) ~/ 2;
    var start = page - half > 2 ? page - half : 2;
    var end = page + half < totalPages - 1 ? page + half : totalPages - 1;
    if (end - start + 1 < maxVisible - 2) {
      if (start == 2) {
        end = start + maxVisible - 3 < totalPages - 1 ? start + maxVisible - 3 : totalPages - 1;
      } else {
        start = end - maxVisible + 3 > 2 ? end - maxVisible + 3 : 2;
      }
    }
    return [1, if (start > 2) -1, for (var p = start; p <= end; p++) p, if (end < totalPages - 1) -1, totalPages];
  }

  @override
  Widget build(BuildContext context) {
    final pages = total <= 0 ? 1 : (total / pageSize).ceil();
    final from = (page - 1) * pageSize + 1;
    final to = page * pageSize < total ? page * pageSize : total;

    Widget button(Widget child, String? label, VoidCallback? onPressed, {bool current = false}) {
      const size = WidgetStatePropertyAll(Size(32, 32));
      const pad = WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 4, vertical: 4));
      final built = current
          ? FilledButton(
              style: primaryStyle().copyWith(minimumSize: size, padding: pad),
              onPressed: onPressed,
              child: child)
          : OutlinedButton(
              style: outlineStyle().copyWith(minimumSize: size, padding: pad),
              onPressed: onPressed,
              child: child);
      return label == null ? built : Tooltip(message: label, child: built);
    }

    Widget arrow(IconData icon, String label, int target, bool enabled) =>
        button(Icon(icon, size: 16), label, enabled ? () => onPage(target) : null);

    return Container(
      padding: EdgeInsets.symmetric(horizontal: isTight(context) ? 8 : 16, vertical: 12),
      decoration: BoxDecoration(border: Border(top: BorderSide(color: AppColors.border))),
      child: Column(children: [
        Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 12,
            runSpacing: 8,
            children: [
              Container(
                constraints: const BoxConstraints(minWidth: 72, minHeight: 32),
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration:
                    BoxDecoration(border: Border.all(color: AppColors.border), borderRadius: BorderRadius.circular(6)),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<int>(
                    value: pageSize,
                    isDense: !isTight(context),
                    itemHeight: null,
                    icon: Padding(
                        padding: EdgeInsets.only(left: 8),
                        child: Icon(Icons.keyboard_arrow_down, size: 16, color: AppColors.mutedForeground)),
                    items: [for (final s in const [10, 25, 50, 100]) DropdownMenuItem(value: s, child: Text('$s'))],
                    onChanged: (v) {
                      if (v != null && v != pageSize) onPageSize(v);
                    },
                  ),
                ),
              ),
              Text(t('common:pagination.showing', {'from': from, 'to': to, 'total': total}, '$from–$to of $total'),
                  style: textSm),
            ]),
        const SizedBox(height: 8),
        Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 4,
            children: [
              arrow(Icons.first_page, t('common:pagination.firstPage', null, 'First page'), 1, page > 1),
              arrow(Icons.chevron_left, t('common:pagination.previousPage', null, 'Previous page'), page - 1, page > 1),
              for (final p in visible(page, pages))
                p < 0
                    ? Padding(padding: EdgeInsets.symmetric(horizontal: 4), child: Text('…', style: textSm))
                    : button(Text('$p'), null, () => onPage(p), current: p == page),
              arrow(Icons.chevron_right, t('common:pagination.nextPage', null, 'Next page'), page + 1, page < pages),
              arrow(Icons.last_page, t('common:pagination.lastPage', null, 'Last page'), pages, page < pages),
            ]),
      ]),
    );
  }
}
