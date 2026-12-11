import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show CountOption;

import '../../core/db.dart';
import '../../core/session.dart' show session;
import '../../core/theme.dart';
import '../../widgets/ui.dart';
import 'common.dart';
import 'web_ui.dart';

class ExpensesScreen extends StatefulWidget {
  const ExpensesScreen({super.key});
  @override
  State<ExpensesScreen> createState() => _ExpensesScreenState();
}

class _ListCache {
  _ListCache(this.expenses, this.total, this.allLoaded);
  final List<Json> expenses;
  final int total;
  final bool allLoaded;
}

final _cache = <String, _ListCache>{};

const _monthNames = [
  'January', 'February', 'March', 'April', 'May', 'June', //
  'July', 'August', 'September', 'October', 'November', 'December',
];

String _monthLabel(String m) {
  if (m == 'all') return 'All months';
  final p = m.split('-');
  return '${_monthNames[int.parse(p[1]) - 1]} ${p[0]}';
}

class _ExpensesScreenState extends State<ExpensesScreen> {
  static const _initialLimit = 150, _fetchPage = 1000, _monthPageSize = 25;

  List<Json> _expenses = [];
  List<Json> _filtered = [];
  bool _loading = true, _loadingAll = false, _allLoaded = false, _enriching = false;
  int _total = 0, _fetchSeq = 0;
  String? _loadedMessage;

  final _search = TextEditingController();
  String _status = 'all';

  String _month = 'all';
  List<String> _months = ['all'];
  int _page = 1, _monthTotal = 0, _totalPages = 0, _monthSeq = 0;
  bool _monthLoading = false;
  String? _monthError;
  Timer? _debounce;

  bool get _isMonth => _month != 'all';

  @override
  void initState() {
    super.initState();
    final cached = _cache[session.userId];
    if (cached != null) {
      _expenses = cached.expenses;
      _total = cached.total;
      _allLoaded = cached.allLoaded;
      _loading = false;
      _applyFilters();
    }
    _fetchExpenses();
    _loadMonths();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  // ---- data ----

  Future<void> _fetchExpenses({bool? loadAll}) async {
    final seq = ++_fetchSeq;
    bool stale() => !mounted || seq != _fetchSeq;
    final uid = session.userId;
    try {
      final shouldLoadAll = loadAll ?? _allLoaded;
      final int total =
          await db.from('expenses').count(CountOption.exact).eq('user_id', uid).isFilter('deleted_at', null);
      if (stale()) return;
      setState(() => _total = total);

      final all = <Json>[];
      final maxRows = shouldLoadAll || total < _initialLimit ? total : _initialLimit;
      var offset = 0;
      while (all.length < maxRows) {
        final end = offset + _fetchPage - 1 < maxRows - 1 ? offset + _fetchPage - 1 : maxRows - 1;
        final rows = await db
            .from('expenses')
            .select('*')
            .eq('user_id', uid)
            .isFilter('deleted_at', null)
            .order('updated_at', ascending: false)
            .range(offset, end);
        all.addAll(rows);
        if (rows.length < end - offset + 1) break;
        offset += _fetchPage;
      }
      if (stale()) return;
      final complete = shouldLoadAll && all.length >= total;
      setState(() {
        _expenses = all;
        _allLoaded = complete;
        _loading = false;
        _applyFilters();
        if (all.isEmpty && loadAll == true) _loadedMessage = _loadedText(0, total);
      });
      _cache[uid] = _ListCache(all, total, complete);
      if (all.isNotEmpty) unawaited(_enrich(all, total, complete, seq, loadAll == true));
    } catch (e) {
      debugPrint('Error fetching expenses: $e');
      if (mounted && !stale() && _expenses.isEmpty) {
        showToast(context, t('common:error'),
            message: 'Could not load expenses. Try again or use Load all expenses.', error: true);
      }
    } finally {
      if (!stale()) {
        setState(() {
          _loading = false;
          _loadingAll = false;
        });
      }
    }
  }

  String _loadedText(int loaded, int total) =>
      t('expenses:progress.loadedCount', {'loaded': loaded, 'total': total > loaded ? total : loaded});

  Future<void> _enrich(List<Json> base, int total, bool complete, int seq, bool wasLoadAll) async {
    if (mounted) setState(() => _enriching = true);
    try {
      final org = session.organizationId;
      final ids = [for (final e in base) e['id'] as String];
      var resubmitted = <String>{};
      var corrected = <String>{};
      var custom = <String, Map<String, String>>{};
      try {
        final resubmittedFuture = fetchResubmittedIds(ids, org);
        final correctedFuture = fetchCorrectedIds(ids, org);
        if (org != null) custom = await fetchCustomFieldsMap(org, ids);
        resubmitted = await resubmittedFuture;
        corrected = await correctedFuture;
      } catch (e) {
        debugPrint('Expense list enrichment failed: $e');
      }
      if (!mounted || seq != _fetchSeq) return;
      final enriched = [
        for (final e in base)
          <String, dynamic>{
            ...e,
            'isResubmitted': resubmitted.contains(e['id']),
            'wasReviewerCorrected': corrected.contains(e['id']),
            'custom_fields': custom[e['id']] ?? <String, String>{},
          }
      ];
      setState(() {
        _expenses = enriched;
        _applyFilters();
        if (wasLoadAll) _loadedMessage = _loadedText(enriched.length, total);
      });
      _cache[session.userId] = _ListCache(enriched, total, complete);
    } finally {
      if (mounted && seq == _fetchSeq) setState(() => _enriching = false);
    }
  }

  void _loadAll() {
    setState(() {
      _loadingAll = true;
      _loadedMessage = null;
    });
    _fetchExpenses(loadAll: true);
  }

  Future<void> _loadMonths() async {
    final org = session.organizationId;
    if (org == null) return;
    try {
      Future<Json?> edge(bool ascending) => db
          .from('expenses')
          .select('trip_start')
          .eq('user_id', session.userId)
          .eq('organization_id', org)
          .isFilter('deleted_at', null)
          .order('trip_start', ascending: ascending)
          .limit(1)
          .maybeSingle();
      final r = await Future.wait([edge(true), edge(false)]);
      final earliest = r[0]?['trip_start'] as String?;
      if (earliest == null) return;
      final now = DateTime.now().toUtc();
      var latest = ymd(DateTime(now.year, now.month)).substring(0, 7);
      final last = (r[1]?['trip_start'] as String?)?.substring(0, 7);
      if (last != null && last.compareTo(latest) > 0) latest = last;
      final start = earliest.substring(0, 7);
      final months = <String>['all'];
      var y = int.parse(latest.substring(0, 4)), m = int.parse(latest.substring(5, 7));
      while (months.length < 2400) {
        final value = '${'$y'.padLeft(4, '0')}-${'$m'.padLeft(2, '0')}';
        if (value.compareTo(start) < 0) break;
        months.add(value);
        if (--m == 0) {
          m = 12;
          y--;
        }
      }
      if (mounted) setState(() => _months = months);
    } catch (e) {
      debugPrint('Could not resolve the My Expenses month range: $e');
    }
  }

  Future<void> _fetchMonth() async {
    final org = session.organizationId;
    if (!mounted || org == null || !_isMonth) return;
    final seq = ++_monthSeq;
    final page = _page;
    final y = int.parse(_month.substring(0, 4)), m = int.parse(_month.substring(5, 7));
    setState(() {
      _monthLoading = true;
      _monthError = null;
    });
    try {
      final data = await db.rpc('get_my_expenses_page_v1', params: {
        'p_organization_id': org,
        'p_page': page,
        'p_page_size': _monthPageSize,
        'p_status': _status == 'all' ? null : _status,
        'p_search': _search.text.trim().isEmpty ? null : _search.text.trim(),
        'p_sort_by': 'trip_start',
        'p_sort_order': 'desc',
        'p_date_from': '$_month-01',
        'p_date_to_exclusive': ymd(DateTime(y, m + 1)),
        'p_custom_filters': [],
      });
      if (!mounted || seq != _monthSeq || !_isMonth) return;
      if (data is! Map || data['items'] is! List) {
        throw Exception('The server returned an unexpected response shape.');
      }
      setState(() {
        _filtered = [for (final r in data['items'] as List) Map<String, dynamic>.from(r as Map)];
        _monthTotal = toNum(data['filtered_total']).toInt();
        _totalPages = toNum(data['total_pages']).toInt();
        final p = toNum(data['page']).toInt();
        _page = p == 0 ? page : p;
        _monthLoading = false;
      });
    } catch (e) {
      if (!mounted || seq != _monthSeq || !_isMonth) return;
      setState(() {
        _monthError = errorText(e);
        _filtered = [];
        _monthTotal = 0;
        _totalPages = 0;
        _monthLoading = false;
      });
    }
  }

  /// All-months mode filters the loaded rows; month mode asks the server.
  void _applyFilters() {
    if (_isMonth) return;
    final query = _search.text.trim().toLowerCase();
    var list = [..._expenses];
    if (query.isNotEmpty) {
      final words = query.split(RegExp(r'\s+'));
      list = list.where((e) {
        final amount = e['total_amount'];
        final custom = (e['custom_fields'] as Map?) ?? const {};
        final tokens = [
          e['title'], e['destination'], e['purpose'], e['category'], e['status'], e['user_name'], //
          e['transaction_number'],
          amount is double && amount == amount.roundToDouble() ? amount.toInt() : amount,
          for (final c in custom.entries) ...[c.key, c.value],
        ];
        final hay = tokens.map((v) => '${v ?? ''}'.trim().toLowerCase()).where((v) => v.isNotEmpty).join(' ');
        return hay.contains(query) || words.every(hay.contains);
      }).toList();
    }
    if (_status != 'all') list = list.where((e) => e['status'] == _status).toList();
    int day(Json e) => parseDate(e['trip_start'])?.millisecondsSinceEpoch ?? 0;
    list.sort((a, b) => day(b).compareTo(day(a)));
    _filtered = list;
  }

  void _filtersChanged({bool search = false}) {
    setState(() {
      _page = 1;
      _applyFilters();
    });
    if (!_isMonth) return;
    _debounce?.cancel();
    _debounce = Timer(Duration(milliseconds: search || _search.text.isNotEmpty ? 300 : 0), _fetchMonth);
  }

  void _clearFilters() {
    _search.clear();
    _status = 'all';
    _filtersChanged();
  }

  void _setMonth(String value) {
    _monthSeq++;
    _debounce?.cancel();
    setState(() {
      _month = value;
      _page = 1;
      _monthLoading = false;
      _monthError = null;
      _filtered = [];
      _applyFilters();
    });
    if (_isMonth) _fetchMonth();
  }

  void _setPage(int page) {
    setState(() => _page = page);
    _fetchMonth();
  }

  // ---- UI: the phone website's MobileExpenseListView ----

  Widget _filters() {
    OutlineInputBorder round(Color c, [double w = 1]) =>
        OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: c, width: w));
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      TextField(
        controller: _search,
        style: twSm,
        decoration: InputDecoration(
          hintText: 'Search expenses…',
          fillColor: const Color(0xFFF8FAFC),
          border: round(AppColors.border),
          enabledBorder: round(AppColors.border),
          focusedBorder: round(AppColors.primary, 2),
          prefixIcon: Icon(Icons.search, size: 16, color: AppColors.mutedForeground),
          suffixIcon: _search.text.isEmpty
              ? null
              : IconButton(
                  tooltip: 'Clear search',
                  icon: Icon(Icons.close, size: 16, color: AppColors.mutedForeground),
                  onPressed: () {
                    _search.clear();
                    _filtersChanged(search: true);
                  },
                ),
        ),
        onChanged: (_) => _filtersChanged(search: true),
      ),
      const SizedBox(height: 12),
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.only(bottom: 4),
        child: Row(children: [
          for (final (value, label) in const [
            ('all', 'All'),
            ('submitted', 'Submitted'),
            ('verified', 'Verified'),
            ('approved', 'Approved'),
            ('rejected', 'Rejected'),
          ])
            Padding(padding: const EdgeInsets.only(right: 8), child: _chip(value, label)),
        ]),
      ),
      const SizedBox(height: 12),
      DropdownButtonFormField<String>(
        key: ValueKey('month|$_month|${_months.length}'),
        initialValue: _month,
        isExpanded: true,
        isDense: !isTight(context),
        itemHeight: null,
        icon: Icon(Icons.keyboard_arrow_down, size: 16, color: AppColors.mutedForeground),
        style: TextStyle(fontSize: 12, color: AppColors.foreground),
        items: [for (final m in _months) DropdownMenuItem(value: m, child: Text(_monthLabel(m)))],
        onChanged: (v) {
          if (v != null) _setMonth(v);
        },
      ),
    ]);
  }

  Widget _chip(String value, String label) {
    final selected = _status == value;
    return Material(
      color: selected ? AppColors.primary : AppColors.background,
      shape: StadiumBorder(side: BorderSide(color: selected ? AppColors.primary : AppColors.border)),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: () {
          _status = value;
          _filtersChanged();
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Text(label,
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  color: selected ? Colors.white : AppColors.mutedForeground)),
        ),
      ),
    );
  }

  Widget _empty(String title, {String? hint, Widget? action, Color? color}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 64),
        child: Column(children: [
          Text(title, textAlign: TextAlign.center, style: twSmMedium.copyWith(color: color ?? AppColors.foreground)),
          if (hint != null)
            Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(hint, textAlign: TextAlign.center, style: twXsMuted)),
          if (action != null) Padding(padding: const EdgeInsets.only(top: 20), child: action),
        ]),
      );

  List<Widget> _list() {
    final loaded = _expenses.length;
    final loading = _isMonth ? _monthLoading && _filtered.isEmpty : _loading;
    if (loading) {
      return [
        for (var i = 0; i < 5; i++)
          Container(
            height: 80,
            margin: const EdgeInsets.only(bottom: 12),
            decoration: BoxDecoration(color: AppColors.muted, borderRadius: BorderRadius.circular(12)),
          ),
      ];
    }
    if (_isMonth && _monthError != null) {
      return [
        _empty(_monthError!,
            color: AppColors.destructive,
            action: OutlinedButton(onPressed: _fetchMonth, child: const Text('Retry'))),
      ];
    }
    if (_isMonth && _filtered.isEmpty) return [_empty('No expenses found for ${_monthLabel(_month)}.')];
    if (_filtered.isEmpty) {
      return [
        _status != 'all' || _search.text.trim().isNotEmpty
            ? _empty('No results found',
                hint: 'Try adjusting your search or filters',
                action: OutlinedButton(onPressed: _clearFilters, child: const Text('Clear filters')))
            : _empty('No expenses yet',
                hint: 'Start by submitting your first expense',
                action: FilledButton.icon(
                    onPressed: () => context.go('/expenses/new'),
                    icon: const Icon(Icons.add, size: 16),
                    label: const Text('New Expense'))),
      ];
    }
    return [
      if (_isMonth)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Text(
              '$_monthTotal expense${_monthTotal == 1 ? '' : 's'} in ${_monthLabel(_month)}${_monthLoading ? ' (updating…)' : ''}',
              style: twXsMuted),
        ),
      for (final e in _filtered) _row(e),
      if (_isMonth && _totalPages > 1)
        Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            children: [
              OutlinedButton(
                  onPressed: _page <= 1 || _monthLoading ? null : () => _setPage(_page - 1),
                  child: const Text('Previous')),
              Text('Page $_page of $_totalPages', style: twXsMuted),
              OutlinedButton(
                  onPressed: _page >= _totalPages || _monthLoading ? null : () => _setPage(_page + 1),
                  child: const Text('Next')),
            ]),
      if (!_isMonth) ...[
        if (_loadingAll)
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 8),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text(t(_enriching ? 'expenses:progress.enriching' : 'expenses:progress.loadAll'), style: twSmMedium),
              Text(t(_enriching ? 'expenses:progress.enrichingHint' : 'expenses:progress.loadingExpensesHint'),
                  style: twXsMuted),
              const SizedBox(height: 4),
              const LinearProgressIndicator(),
            ]),
          )
        else if (_loadedMessage != null)
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 8),
            child: Text(_loadedMessage!, style: twSm.copyWith(color: Tw.green700)),
          ),
        if (!_allLoaded && _total > _filtered.length && _total > loaded)
          OutlinedButton(
            onPressed: _loadingAll ? null : _loadAll,
            child: Text(_loadingAll ? t('expenses:progress.loadAll') : 'Load all $_total expenses'),
          ),
      ],
    ];
  }

  Widget _row(Json e) {
    final status = '${e['status'] ?? ''}';
    final resubmitted = e['isResubmitted'] == true && (status == 'submitted' || status == 'edited');
    final destination = '${e['destination'] ?? ''}';
    final category = '${e['category'] ?? ''}';
    final day = e['trip_start'] ?? e['created_at'];
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: AppColors.background,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12), side: BorderSide(color: AppColors.border)),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => context.go('/expenses/${e['id']}'),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('${e['title'] ?? ''}', maxLines: 1, overflow: TextOverflow.ellipsis, style: twSmMedium),
                    if (destination.isNotEmpty)
                      Text(destination, maxLines: 1, overflow: TextOverflow.ellipsis, style: twXsMuted),
                  ]),
                ),
                const SizedBox(width: 12),
                CappedValue(
                    fraction: 0.4,
                    child: Text(formatINR(toNum(e['total_amount'])),
                        style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600))),
              ]),
              const SizedBox(height: 8),
              // The date sits at the right end, on its own line when the rest fills the row.
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 4,
                children: [
                  Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                    if (resubmitted)
                      WebBadge('Resubmitted',
                          background: Tw.blue50, foreground: Tw.blue700, border: Tw.blue200)
                    else
                      ExpenseBadge(status, corrected: e['wasReviewerCorrected'] == true),
                    if (e['batch_id'] != null) WebBadge('Batch', icon: Icons.layers_outlined),
                    if (category.isNotEmpty) Text(humanizeKey(category), style: twXsMuted),
                  ]),
                  if (day != null) Text(formatDate(day, 'dd MMM yyyy'), style: twXsMuted),
                ],
              ),
            ]),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AppPage(
        onRefresh: () async {
          await Future.wait([_fetchExpenses(), session.refreshBalance()]);
          if (_isMonth) await _fetchMonth();
        },
        children: [_filters(), const SizedBox(height: 16), ..._list()],
      );
}
