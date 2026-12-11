import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/db.dart';
import '../../core/session.dart';
import '../../core/theme.dart';
import '../../widgets/ui.dart';
import 'analytics_charts.dart';
import 'analytics_data.dart';

const _statusColors = {
  'pending': Color(0xFFF59E0B),
  'approved': Color(0xFF10B981),
  'rejected': Color(0xFFEF4444),
  'draft': Color(0xFF94A3B8),
  'other': Color(0xFF6366F1),
};

const _allStatuses = ['submitted', 'under_review', 'level_1_verified', 'level_2_verified', 'verified', 'edited', 'approved', 'paid', 'rejected'];

const _presets = {
  '7d': 'last7Days',
  '30d': 'last30Days',
  '90d': 'last90Days',
  '6m': 'last6Months',
  '12m': 'last12Months',
  'custom': 'custom',
};

String _a(String key) => t('analytics:$key');
TextStyle get _muted => TextStyle(fontSize: 12, color: AppColors.mutedForeground);
TextStyle get _mutedMedium => TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: AppColors.mutedForeground);
const _emerald600 = Color(0xFF059669);

class AnalyticsScreen extends StatefulWidget {
  const AnalyticsScreen({super.key});
  @override
  State<AnalyticsScreen> createState() => _AnalyticsScreenState();
}

class _AnalyticsScreenState extends State<AnalyticsScreen> with WidgetsBindingObserver {
  AnalyticsFilters _filters = AnalyticsFilters.defaults();
  AnalyticsResult? _result;
  AnalyticsFilters? _resultFor;
  bool _fetching = true;
  bool _error = false;
  int _request = 0;
  String _tab = 'overview';
  RealtimeChannel? _channel;
  Timer? _debounce;

  bool get _loading => _fetching && _result == null;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _fetch();
    final org = session.organizationId;
    if (org != null) {
      _channel = db.channel('analytics-expenses-$org')
        ..onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'expenses',
          filter: PostgresChangeFilter(type: PostgresChangeFilterType.eq, column: 'organization_id', value: org),
          callback: (_) {
            _debounce?.cancel();
            _debounce = Timer(const Duration(seconds: 1), _fetch);
          },
        )
        ..subscribe();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _fetch();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _debounce?.cancel();
    if (_channel != null) db.removeChannel(_channel!);
    super.dispose();
  }

  Future<void> _fetch() async {
    if (!mounted) return;
    final request = ++_request;
    final filters = _filters;
    setState(() {
      _fetching = true;
      _error = false;
    });
    // One retry, as the website.
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final result = await fetchAnalytics(filters);
        if (!mounted || request != _request) return;
        setState(() {
          _result = result;
          _resultFor = filters;
          _fetching = false;
        });
        return;
      } catch (e) {
        debugPrint('Analytics: $e');
        if (!mounted || request != _request) return;
        if (attempt == 0) await Future<void>.delayed(const Duration(seconds: 1));
        if (!mounted || request != _request) return;
      }
    }
    setState(() {
      // As on the website: a failed change of filters shows no data.
      if (!identical(_resultFor, filters)) _result = null;
      _fetching = false;
      _error = true;
    });
  }

  void _change(AnalyticsFilters f) {
    _filters = f;
    _fetch();
  }

  @override
  Widget build(BuildContext context) {
    final r = _result;
    final width = MediaQuery.sizeOf(context).width;
    // The website pads this page twice on a phone (shell and page).
    final extra = width < 340 || width > 752 ? 0.0 : 12.0;
    return AppPage(onRefresh: _fetch, children: [
      for (final w in <Widget>[
        Text(_a('page.title'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700, letterSpacing: -0.4)),
        const SizedBox(height: 2),
        Text(_a('page.description'), style: TextStyle(fontSize: 14, color: AppColors.mutedForeground)),
        const SizedBox(height: 12),
        Wrap(spacing: 8, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
          if (_fetching && !_loading) _status(Icons.refresh, _a('loading.refreshing'), AppColors.mutedForeground),
          if (_error && !_loading) _status(Icons.error_outline, _a('errors.loadFailed'), AppColors.destructive),
          _SmallButton(icon: Icons.refresh, label: _a('errors.retry'), onPressed: _loading ? null : _fetch),
        ]),
        const SizedBox(height: 16),
        _filterBar(),
        const SizedBox(height: 16),
        _tabs(),
        const SizedBox(height: 12),
        ...switch (_tab) {
          'spendAnalysis' => _spend(r),
          'workflow' => _workflow(r),
          'peopleAndPlaces' => _places(r),
          _ => _overview(r),
        },
      ])
        Padding(padding: EdgeInsets.symmetric(horizontal: extra), child: w),
    ]);
  }

  Widget _status(IconData icon, String text, Color color) => Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 12, color: color),
        const SizedBox(width: 4),
        Flexible(child: Text(text, style: TextStyle(fontSize: 12, color: color))),
      ]);

  /// The website's segmented tab list; it runs off a phone's right edge, so it scrolls.
  Widget _tabs() => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Container(
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(color: AppColors.muted, borderRadius: BorderRadius.circular(6)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            for (final tab in const ['overview', 'spendAnalysis', 'workflow', 'peopleAndPlaces'])
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => setState(() => _tab = tab),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: _tab == tab
                      ? BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(4),
                          boxShadow: const [BoxShadow(color: Color(0x14000000), blurRadius: 2, offset: Offset(0, 1))],
                        )
                      : null,
                  child: Text(_a('tabs.$tab'),
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: _tab == tab ? AppColors.foreground : AppColors.mutedForeground)),
                ),
              ),
          ]),
        ),
      );

  // ── Filters ──────────────────────────────────────────────────────────────

  Future<void> _pickDate(bool isFrom) async {
    final f = _filters;
    final from = DateTime.parse(f.dateFrom), to = DateTime.parse(f.dateTo);
    final now = DateTime.now();
    final first = isFrom ? DateTime(2000) : from;
    final last = isFrom ? to : DateTime(now.year, now.month, now.day);
    if (last.isBefore(first)) return;
    var initial = isFrom ? from : to;
    if (initial.isBefore(first)) initial = first;
    if (initial.isAfter(last)) initial = last;
    final d = await showDatePicker(context: context, initialDate: initial, firstDate: first, lastDate: last);
    if (d != null && mounted) _change(isFrom ? f.copyWith(dateFrom: ymd(d)) : f.copyWith(dateTo: ymd(d)));
  }

  List<String> _toggle(List<String> list, String v) => list.contains(v) ? ([...list]..remove(v)) : [...list, v];

  List<String> get _categoryOptions => [
        for (final c in _result?.categories ?? <Share>[])
          if (c.name.isNotEmpty) c.name,
      ];

  List<String> get _destinationOptions => [
        for (final d in _result?.destinations ?? <Share>[])
          if (d.name.isNotEmpty && d.name != _a('filters.unspecified')) d.name,
      ];

  Widget _removable(String label, AnalyticsFilters next) => InkWell(
        borderRadius: BorderRadius.circular(99),
        onTap: () => _change(next),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(color: AppColors.secondary, borderRadius: BorderRadius.circular(99)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Flexible(child: Text(label, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600))),
            const SizedBox(width: 4),
            const Icon(Icons.close, size: 10),
          ]),
        ),
      );

  Widget _dateField(String label, String value, VoidCallback? onTap) => Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 6,
        children: [
          Text(label, style: _muted),
          _SmallButton(label: formatDate(value, 'dd/MM/yyyy'), trailing: Icons.calendar_today_outlined, onPressed: onTap),
        ],
      );

  Widget _filterBar() {
    final f = _filters;
    final enabled = !_loading;
    final categories = _categoryOptions;
    final destinations = _destinationOptions;
    final basisKey = f.dateBasis == 'expense_date' ? 'expenseDate' : 'submittedDate';
    return _Surface(
      padding: const EdgeInsets.all(12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final e in _presets.entries)
            _Pill(
              label: _a('filters.${e.value}'),
              selected: f.preset == e.key,
              onTap: !enabled
                  ? null
                  : () {
                      if (e.key == 'custom') return _change(f.copyWith(preset: 'custom'));
                      final range = presetRange(e.key);
                      _change(f.copyWith(preset: e.key, dateFrom: range.$1, dateTo: range.$2));
                    },
            ),
        ]),
        const SizedBox(height: 8),
        Row(mainAxisAlignment: MainAxisAlignment.end, children: [
          Flexible(child: Text(_a('filters.compare'), style: _muted)),
          const SizedBox(width: 8),
          Switch(
            value: f.compareEnabled,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            onChanged: enabled ? (v) => _change(f.copyWith(compareEnabled: v)) : null,
          ),
        ]),
        if (f.preset == 'custom') ...[
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 6, children: [
            _dateField(_a('filters.from'), f.dateFrom, enabled ? () => _pickDate(true) : null),
            _dateField(_a('filters.to'), f.dateTo, enabled ? () => _pickDate(false) : null),
          ]),
        ],
        const SizedBox(height: 8),
        Wrap(spacing: 6, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
          _Dropdown(
            label: _a('filters.${f.granularity}'),
            title: _a('filters.granularity'),
            enabled: enabled,
            radio: true,
            options: [for (final g in const ['auto', 'daily', 'weekly', 'monthly']) (g, _a('filters.$g'))],
            selected: {f.granularity},
            onSelect: (v) => _change(f.copyWith(granularity: v)),
          ),
          _Dropdown(
            icon: Icons.calendar_today_outlined,
            label: _a('filters.$basisKey'),
            title: _a('filters.dateBasis'),
            enabled: enabled,
            radio: true,
            active: f.dateBasis != 'expense_date',
            options: [('expense_date', _a('filters.expenseDate')), ('submitted_date', _a('filters.submittedDate'))],
            selected: {f.dateBasis},
            onSelect: (v) => _change(f.copyWith(dateBasis: v)),
          ),
          Container(width: 1, height: 20, color: AppColors.border),
          _Dropdown(
            label: _a('filters.status'),
            title: _a('filters.status'),
            enabled: enabled,
            active: f.statuses.isNotEmpty,
            count: f.statuses.length,
            options: [for (final v in _allStatuses) (v, v)],
            selected: f.statuses.toSet(),
            onSelect: (v) => _change(f.copyWith(statuses: _toggle(f.statuses, v))),
            clearLabel: _a('filters.allStatuses'),
            onClear: () => _change(f.copyWith(statuses: [])),
          ),
          if (categories.isNotEmpty)
            _Dropdown(
              label: _a('filters.category'),
              title: _a('filters.category'),
              enabled: enabled,
              active: f.categories.isNotEmpty,
              count: f.categories.length,
              options: [for (final c in categories) (c, c)],
              selected: f.categories.toSet(),
              onSelect: (v) => _change(f.copyWith(categories: _toggle(f.categories, v))),
              clearLabel: _a('filters.allCategories'),
              onClear: () => _change(f.copyWith(categories: [])),
            ),
          if (destinations.isNotEmpty)
            _Dropdown(
              label: f.destination ?? _a('filters.destination'),
              enabled: enabled,
              radio: true,
              active: f.destination != null,
              maxWidth: 160,
              searchHint: _a('filters.searchDestinations'),
              options: [('', _a('filters.allDestinations')), for (final d in destinations) (d, d)],
              selected: {f.destination ?? ''},
              onSelect: (v) => _change(f.copyWith(destination: v.isEmpty ? null : v)),
            ),
          _SmallButton(
            icon: Icons.filter_alt_outlined,
            label: _a('filters.filtersTitle'),
            count: f.activeCount,
            onPressed: enabled ? _openFilters : null,
          ),
        ]),
        if (f.activeCount > 0) ...[
          const SizedBox(height: 8),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final v in f.statuses) _removable(v, f.copyWith(statuses: [...f.statuses]..remove(v))),
            for (final c in f.categories) _removable(c, f.copyWith(categories: [...f.categories]..remove(c))),
            if (f.destination != null) _removable(f.destination!, f.copyWith(destination: null)),
          ]),
        ],
      ]),
    );
  }

  void _openFilters() {
    var search = '';
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(),
      builder: (sheet) => StatefulBuilder(builder: (sheet, rebuild) {
        final f = _filters;
        final categories = _categoryOptions;
        final destinations = _destinationOptions;
        void apply(AnalyticsFilters next) {
          _change(next);
          rebuild(() {});
        }

        Widget group(String title, List<Widget> pills, {Widget? above}) => Padding(
              padding: const EdgeInsets.only(bottom: 20),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12)),
                const SizedBox(height: 8),
                if (above != null) ...[above, const SizedBox(height: 8)],
                Wrap(spacing: 6, runSpacing: 6, children: pills),
              ]),
            );
        Widget pill(String label, bool selected, VoidCallback onTap) => _Pill(label: label, selected: selected, onTap: onTap);

        return SafeArea(
          child: Padding(
            padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(sheet).bottom),
            child: SizedBox(
              height: MediaQuery.sizeOf(sheet).height * 0.8,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Row(children: [
                    Expanded(child: Text(_a('filters.filtersTitle'), style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600))),
                    IconButton(icon: const Icon(Icons.close, size: 16), onPressed: () => Navigator.pop(sheet)),
                  ]),
                  Expanded(
                    child: ListView(padding: const EdgeInsets.symmetric(vertical: 8), children: [
                      group(_a('filters.dateBasis'), [
                        pill(_a('filters.expenseDate'), f.dateBasis == 'expense_date', () => apply(f.copyWith(dateBasis: 'expense_date'))),
                        pill(_a('filters.submittedDate'), f.dateBasis == 'submitted_date', () => apply(f.copyWith(dateBasis: 'submitted_date'))),
                      ]),
                      group(_a('filters.granularity'), [
                        for (final g in const ['auto', 'daily', 'weekly', 'monthly'])
                          pill(_a('filters.$g'), f.granularity == g, () => apply(f.copyWith(granularity: g))),
                      ]),
                      Padding(
                        padding: const EdgeInsets.only(bottom: 20),
                        child: Row(children: [
                          Switch(value: f.compareEnabled, onChanged: (v) => apply(f.copyWith(compareEnabled: v))),
                          const SizedBox(width: 12),
                          Expanded(child: Text(_a('filters.compare'), style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500))),
                        ]),
                      ),
                      group(_a('filters.status'), [
                        for (final v in _allStatuses) pill(v, f.statuses.contains(v), () => apply(f.copyWith(statuses: _toggle(f.statuses, v)))),
                      ]),
                      if (categories.isNotEmpty)
                        group(_a('filters.category'), [
                          for (final c in categories) pill(c, f.categories.contains(c), () => apply(f.copyWith(categories: _toggle(f.categories, c)))),
                        ]),
                      if (destinations.isNotEmpty)
                        group(
                          _a('filters.destination'),
                          above: TextField(
                            style: const TextStyle(fontSize: 12),
                            decoration: InputDecoration(hintText: _a('filters.searchDestinations')),
                            onChanged: (v) => rebuild(() => search = v),
                          ),
                          [
                            for (final d in destinations.where((d) => d.toLowerCase().contains(search.toLowerCase())).take(30))
                              pill(d, f.destination == d, () => apply(f.copyWith(destination: f.destination == d ? null : d))),
                          ],
                        ),
                    ]),
                  ),
                  const Divider(height: 1),
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: _SmallButton(icon: Icons.restart_alt, label: _a('filters.reset'), onPressed: () => apply(AnalyticsFilters.defaults())),
                  ),
                ]),
              ),
            ),
          ),
        );
      }),
    );
  }

  // ── Tabs ─────────────────────────────────────────────────────────────────

  Widget _chart(String key, {required bool empty, String emptyKey = 'pageDesc', required Widget Function() build, List<String>? columns, List<List<String>> Function()? rows}) =>
      _ChartCard(
        key: ValueKey(key),
        title: _a('charts.$key'),
        description: _a('charts.${key}Desc'),
        loading: _loading,
        empty: empty,
        emptyLabel: _a('empty.$emptyKey'),
        columns: columns,
        rows: rows,
        builder: build,
      );

  Widget _metrics(List<Widget> cards) => LayoutBuilder(builder: (context, box) {
        final large = MediaQuery.textScalerOf(context).scale(10) > 13;
        final columns = box.maxWidth >= 640 ? 3 : (box.maxWidth < 250 || large ? 1 : 2);
        final width = (box.maxWidth - (columns - 1) * 12) / columns;
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          for (var i = 0; i < cards.length; i += columns)
            Padding(
              padding: EdgeInsets.only(top: i == 0 ? 0 : 12),
              child: IntrinsicHeight(
                child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  for (var j = i; j < i + columns && j < cards.length; j++) ...[
                    if (j > i) const SizedBox(width: 12),
                    SizedBox(width: width, child: cards[j]),
                  ],
                ]),
              ),
            ),
        ]);
      });

  List<Widget> _overview(AnalyticsResult? r) {
    final k = r?.kpis;
    final p = r?.prev;
    final rate = k?.finalizedApprovalRate;
    final trend = r?.trend ?? <TimeBucket>[];
    final workflow = [
      if (k != null) ...[
        (label: _a('tooltips.pending'), value: k.pendingAmount, count: k.pendingCount, color: _statusColors['pending']!),
        (label: _a('tooltips.approved'), value: k.approvedAmount, count: k.approvedCount, color: _statusColors['approved']!),
        (label: _a('tooltips.rejected'), value: k.rejectedAmount, count: k.rejectedCount, color: _statusColors['rejected']!),
      ],
    ];
    return [
      _metrics([
        _Metric('totalSpend', formatINR(k?.totalAmount ?? 0), large: true, loading: _loading, current: k?.totalAmount, previous: p?.totalAmount),
        _Metric('expenseCount', '${k?.totalCount ?? 0}', loading: _loading, current: k?.totalCount, previous: p?.totalCount),
        _Metric('avgExpense', formatINR(k?.avgAmount ?? 0), loading: _loading, current: k?.avgAmount, previous: p?.avgAmount),
        // The website multiplies the percentage by 100 again.
        _Metric('approvalRate', rate != null ? '${(rate * 100).toStringAsFixed(1)}%' : _a('metrics.noDecisions'), loading: _loading),
        _Metric('activeSubmitters', '${k?.activeSubmitters ?? 0}', loading: _loading, current: k?.activeSubmitters, previous: p?.activeSubmitters),
      ]),
      const SizedBox(height: 16),
      _chart(
        'activityOverTime',
        empty: !_loading && trend.isEmpty,
        // The header order does not match the cells on the website either.
        columns: [_a('tooltips.amount'), _a('tooltips.count'), 'Period'],
        rows: trend.isEmpty ? null : () => [for (final d in trend) [d.label, formatINR(d.amount), '${d.count}']],
        build: () => TrendChart(
          labels: [for (final d in trend) d.label],
          counts: [for (final d in trend) d.count],
          series: [
            ChartSeries(_a('tooltips.amount'), chartColors[0], [for (final d in trend) d.amount], fill: true),
            if (p != null) ChartSeries(_a('comparison.prevPeriodLabel'), chartColors[1], [for (final d in trend) d.prevAmount], fill: true, dashed: true),
          ],
        ),
      ),
      const SizedBox(height: 16),
      _chart(
        'workflowSnapshot',
        empty: !_loading && workflow.every((d) => d.value == 0),
        build: () => PieSummary(slices: [
          for (final d in workflow) (label: d.label, value: d.value, color: d.color, detail: '${formatINR(d.value)} · Count ${d.count}'),
        ]),
      ),
      if (r != null && r.insights.isNotEmpty) ...[
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: AppColors.muted.withValues(alpha: 0.4),
            border: Border.all(color: AppColors.border),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              const Icon(Icons.lightbulb_outline, size: 16, color: Color(0xFFF59E0B)),
              const SizedBox(width: 8),
              Expanded(child: Text(_a('insights.title'), style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600))),
            ]),
            const SizedBox(height: 12),
            for (final i in r.insights)
              Padding(padding: const EdgeInsets.only(bottom: 6), child: Text('• $i', style: _muted.copyWith(height: 1.6))),
          ]),
        ),
      ],
      if (!_loading && r == null)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 64),
          child: Column(children: [
            Icon(Icons.bar_chart, size: 48, color: AppColors.mutedForeground.withValues(alpha: 0.3)),
            const SizedBox(height: 12),
            Text(_a('empty.pageTitle'), textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            Text(_a('empty.pageDesc'), textAlign: TextAlign.center, style: TextStyle(fontSize: 14, color: AppColors.mutedForeground)),
          ]),
        ),
    ];
  }

  List<Widget> _spend(AnalyticsResult? r) {
    final categories = r?.categories ?? <Share>[];
    final histogram = r?.histogram ?? <Range>[];
    final cumulative = r?.cumulative ?? <({String label, double value})>[];
    final weekdays = r?.weekdays ?? <TimeBucket>[];
    final categoryTrend = r?.categoryTrend ?? <({String label, Map<String, double> values})>[];
    final top5 = [for (final c in categories.take(5)) c.name];
    Color color(int i) => chartColors[i % chartColors.length];
    return [
      _chart(
        'spendByCategory',
        empty: !_loading && categories.isEmpty,
        emptyKey: 'noCategories',
        columns: [_a('filters.category'), _a('tooltips.amount'), '%', _a('tooltips.count')],
        rows: categories.isEmpty ? null : () => [for (final c in categories) [c.name, formatINR(c.amount), '${c.pct.toStringAsFixed(1)}%', '${c.count}']],
        build: () => RankBars(items: [
          for (var i = 0; i < categories.length; i++)
            (
              label: categories[i].name,
              value: categories[i].amount,
              color: color(i),
              detail: '${formatINR(categories[i].amount)} · Count ${categories[i].count} · Share ${categories[i].pct.toStringAsFixed(1)}%',
            ),
        ]),
      ),
      const SizedBox(height: 16),
      _chart(
        'categoryShare',
        empty: !_loading && categories.isEmpty,
        emptyKey: 'noCategories',
        build: () => PieSummary(donut: false, outer: 80, gap: 1, legendSize: 10, slices: [
          for (var i = 0; i < categories.length; i++)
            (label: categories[i].name, value: categories[i].amount, color: color(i), detail: '${formatINR(categories[i].amount)} · Share ${categories[i].pct.toStringAsFixed(1)}%'),
        ]),
      ),
      if (top5.isNotEmpty) ...[
        const SizedBox(height: 16),
        _chart(
          'categoryTrend',
          empty: !_loading && categoryTrend.isEmpty,
          emptyKey: 'noCategories',
          build: () => Column(children: [
            TrendChart(
              height: 168,
              labels: [for (final d in categoryTrend) d.label],
              series: [
                for (var i = 0; i < top5.length; i++) ChartSeries(top5[i], color(i), [for (final d in categoryTrend) d.values[top5[i]]]),
              ],
            ),
            const SizedBox(height: 8),
            ChartLegend(items: [for (var i = 0; i < top5.length; i++) (top5[i], color(i))]),
          ]),
        ),
      ],
      const SizedBox(height: 16),
      _chart(
        'amountDistribution',
        empty: !_loading && histogram.isEmpty,
        columns: ['Range', _a('tooltips.count'), _a('tooltips.amount')],
        rows: histogram.isEmpty ? null : () => [for (final b in histogram) [b.label, '${b.count}', formatINR(b.amount)]],
        build: () => ColumnChart(
          labels: [for (final b in histogram) b.label],
          values: [for (final b in histogram) b.count.toDouble()],
          tooltips: [for (final b in histogram) '${b.label}\n${_a('tooltips.count')}: ${b.count}'],
          color: chartColors[0],
        ),
      ),
      const SizedBox(height: 16),
      _chart(
        'cumulativeSpend',
        empty: !_loading && cumulative.isEmpty,
        build: () => TrendChart(
          height: 180,
          labels: [for (final d in cumulative) d.label],
          series: [ChartSeries(_a('charts.cumulativeSpend'), chartColors[2], [for (final d in cumulative) d.value], fill: true)],
        ),
      ),
      const SizedBox(height: 16),
      _chart(
        'spendByWeekday',
        empty: !_loading && weekdays.isEmpty,
        build: () => ColumnChart(
          height: 160,
          currency: true,
          labels: [for (final d in weekdays) d.label],
          values: [for (final d in weekdays) d.amount],
          tooltips: [for (final d in weekdays) '${d.label}\n${_a('tooltips.amount')}: ${formatINR(d.amount)}\nCount: ${d.count}'],
          color: chartColors[4],
        ),
      ),
    ];
  }

  List<Widget> _workflow(AnalyticsResult? r) {
    final statuses = r?.statuses ?? <Share>[];
    final aging = r?.aging ?? <Range>[];
    final k = r?.kpis;
    final outcome = [
      if (k != null) ...[
        (label: _a('tooltips.approved'), value: k.approvedAmount, count: k.approvedCount, color: _statusColors['approved']!),
        (label: _a('tooltips.rejected'), value: k.rejectedAmount, count: k.rejectedCount, color: _statusColors['rejected']!),
      ],
    ];
    return [
      _chart(
        'statusBreakdown',
        empty: !_loading && statuses.isEmpty,
        emptyKey: 'noFinalized',
        columns: [_a('filters.status'), _a('tooltips.count'), _a('tooltips.amount'), '%'],
        rows: statuses.isEmpty ? null : () => [for (final s in statuses) [s.name, '${s.count}', formatINR(s.amount), '${s.pct.toStringAsFixed(1)}%']],
        build: () => RankBars(labelWidth: 95, items: [
          for (final s in statuses) (label: s.name, value: s.amount, color: _statusColors[s.statusClass]!, detail: '${formatINR(s.amount)} · Count ${s.count}'),
        ]),
      ),
      const SizedBox(height: 16),
      _chart(
        'approvalOutcome',
        empty: !_loading && outcome.every((d) => d.value == 0),
        emptyKey: 'noFinalized',
        build: () => PieSummary(outer: 80, gap: 3, slices: [
          for (final d in outcome) (label: d.label, value: d.value, color: d.color, detail: '${formatINR(d.value)} · Count ${d.count}'),
        ]),
      ),
      const SizedBox(height: 16),
      _chart(
        'pendingAging',
        empty: !_loading && aging.every((b) => b.count == 0),
        emptyKey: 'noPending',
        columns: ['Age (days)', _a('tooltips.count'), _a('tooltips.amount'), '%'],
        rows: aging.isEmpty ? null : () => [for (final b in aging) [b.label, '${b.count}', formatINR(b.amount), '${b.pct.toStringAsFixed(1)}%']],
        build: () => ColumnChart(
          labels: [for (final b in aging) b.label],
          values: [for (final b in aging) b.count.toDouble()],
          tooltips: [for (final b in aging) '${b.label}\n${_a('tooltips.count')}: ${b.count}'],
          color: chartColors[3],
        ),
      ),
      const SizedBox(height: 16),
      _metrics([
        _Metric('pendingAmount', formatINR(k?.pendingAmount ?? 0), subtitle: '${k?.pendingCount ?? 0} expenses', loading: _loading),
        _Metric('approvedAmount', formatINR(k?.approvedAmount ?? 0), subtitle: '${k?.approvedCount ?? 0} expenses', loading: _loading),
        _Metric('rejectedAmount', formatINR(k?.rejectedAmount ?? 0), subtitle: '${k?.rejectedCount ?? 0} expenses', loading: _loading),
      ]),
    ];
  }

  List<Widget> _places(AnalyticsResult? r) {
    final destinations = r?.destinations ?? <Share>[];
    final top = r?.topExpenses ?? <Map<String, dynamic>>[];
    return [
      _chart(
        'topDestinations',
        empty: !_loading && destinations.isEmpty,
        emptyKey: 'noDestinations',
        columns: [_a('filters.destination'), _a('tooltips.amount'), '%', _a('tooltips.count')],
        rows: destinations.isEmpty ? null : () => [for (final d in destinations) [d.name, formatINR(d.amount), '${d.pct.toStringAsFixed(1)}%', '${d.count}']],
        build: () => RankBars(labelWidth: 100, items: [
          for (final d in destinations)
            (label: d.name, value: d.amount, color: chartColors[5], detail: '${formatINR(d.amount)} · Count ${d.count} · Share ${d.pct.toStringAsFixed(1)}%'),
        ]),
      ),
      if (top.isNotEmpty) ...[
        const SizedBox(height: 16),
        _chart(
          'highestExpenses',
          empty: false,
          // A phone shows only the title and amount columns.
          build: () => Column(children: [
            for (final (i, e) in [null, ...top].indexed)
              Container(
                padding: EdgeInsets.symmetric(horizontal: 8, vertical: i == 0 ? 8 : 6),
                decoration: i == top.length ? null : BoxDecoration(border: Border(bottom: BorderSide(color: AppColors.border))),
                child: Row(children: [
                  Expanded(
                    child: Text(e == null ? 'Title' : '${e['title'] ?? ''}',
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: e == null ? _mutedMedium : const TextStyle(fontSize: 12)),
                  ),
                  const SizedBox(width: 8),
                  CappedValue(
                    fraction: 0.4,
                    child: Text(e == null ? 'Amount' : formatINR(safeAmount(e['total_amount'])),
                        style: e == null ? _mutedMedium : const TextStyle(fontSize: 12, fontWeight: FontWeight.w500)),
                  ),
                ]),
              ),
          ]),
        ),
      ],
    ];
  }
}

class _Metric extends StatelessWidget {
  const _Metric(this.id, this.value, {required this.loading, this.subtitle, this.current, this.previous, this.large = false});
  final String id;
  final bool large;
  final String value;
  final bool loading;
  final String? subtitle;
  final num? current;
  final num? previous;

  Widget? _change() {
    final c = current, p = previous;
    if (c == null || p == null) return null;
    Widget row(IconData? icon, String text, Color color) => Row(mainAxisSize: MainAxisSize.min, children: [
          if (icon != null) Padding(padding: const EdgeInsets.only(right: 3), child: Icon(icon, size: 13, color: color)),
          Text(text, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: color)),
        ]);
    final Widget indicator;
    if (p == 0 && c >= 0) {
      indicator = c == 0 ? row(Icons.remove, 'No change', AppColors.mutedForeground) : row(null, 'New', _emerald600);
    } else {
      final pct = (c - p) / p.abs() * 100;
      indicator = row(pct >= 0 ? Icons.trending_up : Icons.trending_down, '${pct.abs().toStringAsFixed(1)}%', pct >= 0 ? _emerald600 : AppColors.destructive);
    }
    return Wrap(spacing: 4, children: [indicator, Text('vs prev period', style: _muted)]);
  }

  @override
  Widget build(BuildContext context) {
    final change = _change();
    Widget bone(double w, double h) => Container(width: w, height: h, decoration: BoxDecoration(color: AppColors.muted, borderRadius: BorderRadius.circular(4)));
    return _Surface(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: Text(_a('metrics.$id'), style: TextStyle(fontSize: large ? 14 : 12, fontWeight: FontWeight.w500, color: AppColors.mutedForeground)),
          ),
          Tooltip(
            message: _a('metrics.${id}Hint'),
            triggerMode: TooltipTriggerMode.tap,
            showDuration: const Duration(seconds: 5),
            margin: const EdgeInsets.symmetric(horizontal: 24),
            decoration: BoxDecoration(color: Colors.white, border: Border.all(color: AppColors.border), borderRadius: BorderRadius.circular(6)),
            textStyle: TextStyle(fontSize: 12, color: AppColors.foreground),
            child: Icon(Icons.info_outline, size: 14, color: AppColors.mutedForeground.withValues(alpha: 0.6)),
          ),
        ]),
        const SizedBox(height: 4),
        if (loading) ...[
          bone(112, 28),
          const SizedBox(height: 6),
          bone(80, 12),
        ] else ...[
          FittedBox(fit: BoxFit.scaleDown, child: Text(value, style: TextStyle(fontSize: large ? 24 : 20, height: 1.2, fontWeight: FontWeight.w700))),
          if (subtitle != null) Text(subtitle!, style: _muted),
          if (change != null) ...[const SizedBox(height: 4), change],
        ],
      ]),
    );
  }
}

class _ChartCard extends StatefulWidget {
  const _ChartCard({super.key, required this.title, required this.description, required this.loading, required this.empty, required this.emptyLabel, required this.builder, this.columns, this.rows});
  final String title;
  final String description;
  final bool loading;
  final bool empty;
  final String emptyLabel;
  final Widget Function() builder;
  final List<String>? columns;
  final List<List<String>> Function()? rows;

  @override
  State<_ChartCard> createState() => _ChartCardState();
}

class _ChartCardState extends State<_ChartCard> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final rows = widget.rows;
    final pad = MediaQuery.sizeOf(context).width < 360 ? 12.0 : 24.0;
    return _Surface(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: EdgeInsets.fromLTRB(pad, pad, pad, 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(widget.title, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, letterSpacing: -0.35)),
            const SizedBox(height: 6),
            Text(widget.description, style: _muted),
          ]),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(pad, 0, pad, pad),
          child: widget.loading
              ? SizedBox(
                  height: 192,
                  child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                    for (final w in const [0.8, 0.6, 0.9, 0.5, 0.7])
                      FractionallySizedBox(
                        widthFactor: w,
                        child: Container(
                          height: 16,
                          margin: const EdgeInsets.symmetric(vertical: 4, horizontal: 16),
                          decoration: BoxDecoration(color: AppColors.muted, borderRadius: BorderRadius.circular(4)),
                        ),
                      ),
                  ]),
                )
              : widget.empty
                  ? ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 160),
                      child: Center(
                        child: Text(widget.emptyLabel, textAlign: TextAlign.center, style: TextStyle(fontSize: 14, color: AppColors.mutedForeground)),
                      ),
                    )
                  : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      widget.builder(),
                      if (rows != null) ...[
                        const SizedBox(height: 8),
                        const Divider(height: 1),
                        TextButton(
                          style: TextButton.styleFrom(
                            foregroundColor: AppColors.mutedForeground,
                            minimumSize: const Size.fromHeight(32),
                            shape: const RoundedRectangleBorder(),
                            textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
                          ),
                          onPressed: () => setState(() => _open = !_open),
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            Icon(_open ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down, size: 14),
                            const SizedBox(width: 4),
                            Flexible(child: Text(_open ? 'Hide data' : 'View data')),
                          ]),
                        ),
                        if (_open)
                          LayoutBuilder(
                            builder: (context, box) => SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              child: ConstrainedBox(
                                constraints: BoxConstraints(minWidth: box.maxWidth),
                                child: Table(
                                  defaultColumnWidth: const IntrinsicColumnWidth(flex: 1),
                                  children: [
                                    for (final (i, row) in [widget.columns!, ...rows()].indexed)
                                      TableRow(
                                        decoration: BoxDecoration(border: Border(bottom: BorderSide(color: AppColors.border))),
                                        children: [
                                          for (final cell in row)
                                            Padding(
                                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                                              child: Text(cell, style: i == 0 ? _mutedMedium : const TextStyle(fontSize: 12)),
                                            ),
                                        ],
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                      ],
                    ]),
        ),
      ]),
    );
  }
}

class _Surface extends StatelessWidget {
  const _Surface({required this.child, this.padding = EdgeInsets.zero});
  final Widget child;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) => Card(child: Padding(padding: padding, child: child));
}

/// The filter bar's round preset buttons.
class _Pill extends StatelessWidget {
  const _Pill({required this.label, required this.selected, required this.onTap});
  final String label;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Opacity(
        opacity: onTap == null ? 0.5 : 1,
        child: Material(
          color: selected ? AppColors.primary : Colors.white,
          shape: StadiumBorder(side: BorderSide(color: selected ? AppColors.primary : AppColors.border)),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Text(label, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: selected ? Colors.white : AppColors.mutedForeground)),
            ),
          ),
        ),
      );
}

/// The website's small (28px, 12px text) outline button; filled when [active].
class _SmallButton extends StatelessWidget {
  const _SmallButton({required this.label, required this.onPressed, this.icon, this.trailing, this.active = false, this.count = 0});
  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final IconData? trailing;
  final bool active;
  final int count;

  @override
  Widget build(BuildContext context) => OutlinedButton(
        style: OutlinedButton.styleFrom(
          backgroundColor: active ? AppColors.primary : Colors.white,
          foregroundColor: active ? Colors.white : AppColors.foreground,
          side: BorderSide(color: active ? AppColors.primary : AppColors.border),
          minimumSize: const Size(0, 28),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
        ),
        onPressed: onPressed,
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (icon != null) ...[Icon(icon, size: 12), const SizedBox(width: 4)],
          Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis)),
          if (count > 0) ...[
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              decoration: BoxDecoration(color: AppColors.secondary, borderRadius: BorderRadius.circular(99)),
              child: Text('$count', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: AppColors.foreground)),
            ),
          ],
          if (trailing != null) ...[const SizedBox(width: 4), Icon(trailing, size: 12, color: active ? Colors.white70 : AppColors.mutedForeground)],
        ]),
      );
}

/// The website's filter dropdowns.
class _Dropdown extends StatefulWidget {
  const _Dropdown({
    required this.label,
    required this.options,
    required this.selected,
    required this.onSelect,
    required this.enabled,
    this.title,
    this.icon,
    this.active = false,
    this.count = 0,
    this.radio = false,
    this.maxWidth,
    this.searchHint,
    this.clearLabel,
    this.onClear,
  });
  final String label;
  final List<(String, String)> options;
  final Set<String> selected;
  final ValueChanged<String> onSelect;
  final bool enabled;
  final String? title;
  final IconData? icon;
  final bool active;
  final int count;
  final bool radio;
  final double? maxWidth;
  final String? searchHint;
  final String? clearLabel;
  final VoidCallback? onClear;

  @override
  State<_Dropdown> createState() => _DropdownState();
}

class _DropdownState extends State<_Dropdown> {
  String _search = '';

  @override
  Widget build(BuildContext context) {
    final w = widget;
    Widget wide(Widget child) => SizedBox(width: 200, child: child);
    return MenuAnchor(
      style: const MenuStyle(
        backgroundColor: WidgetStatePropertyAll(Colors.white),
        maximumSize: WidgetStatePropertyAll(Size(220, 320)),
      ),
      onClose: () => _search = '',
      menuChildren: [
        if (w.title != null) ...[
          wide(Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Text(w.title!, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
          )),
          wide(const Divider(height: 1)),
        ],
        if (w.searchHint != null) ...[
          wide(Padding(
            padding: const EdgeInsets.all(4),
            child: TextField(
              style: const TextStyle(fontSize: 12),
              decoration: InputDecoration(hintText: w.searchHint),
              onChanged: (v) => setState(() => _search = v),
            ),
          )),
          wide(const Divider(height: 1)),
        ],
        for (final (value, label) in w.options)
          if (value.isEmpty || label.toLowerCase().contains(_search.toLowerCase()))
            wide(MenuItemButton(
              onPressed: () => w.onSelect(value),
              leadingIcon: SizedBox(
                width: 16,
                child: !w.selected.contains(value) ? null : Icon(w.radio ? Icons.circle : Icons.check, size: w.radio ? 8 : 14),
              ),
              child: SizedBox(width: 140, child: Text(label, style: const TextStyle(fontSize: 12))),
            )),
        if (w.onClear != null && w.active) ...[
          wide(const Divider(height: 1)),
          wide(MenuItemButton(
            onPressed: w.onClear,
            leadingIcon: const Icon(Icons.close, size: 12),
            child: SizedBox(width: 140, child: Text(w.clearLabel!, style: _muted)),
          )),
        ],
      ],
      builder: (context, controller, _) => ConstrainedBox(
        constraints: BoxConstraints(maxWidth: w.maxWidth ?? double.infinity),
        child: _SmallButton(
          icon: w.icon,
          label: w.label,
          active: w.active,
          count: w.count,
          trailing: Icons.keyboard_arrow_down,
          onPressed: !w.enabled ? null : () => controller.isOpen ? controller.close() : controller.open(),
        ),
      ),
    );
  }
}
