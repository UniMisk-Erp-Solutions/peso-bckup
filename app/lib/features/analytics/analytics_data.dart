/// Port of lib/analytics/expenseAnalytics.ts and the fetch in useExpenseAnalytics.ts,
/// employee view only. Quirks of the website are deliberately kept.
library;

import 'dart:convert';

import '../../core/db.dart';
import '../../core/format.dart';
import '../../core/session.dart';

class AnalyticsFilters {
  AnalyticsFilters({
    required this.preset,
    required this.dateFrom,
    required this.dateTo,
    this.dateBasis = 'expense_date',
    this.granularity = 'auto',
    this.compareEnabled = false,
    this.statuses = const [],
    this.categories = const [],
    this.destination,
  });

  final String preset; // 7d 30d 90d 6m 12m custom
  final String dateFrom, dateTo; // yyyy-MM-dd
  final String dateBasis; // expense_date | submitted_date
  final String granularity; // auto daily weekly monthly
  final bool compareEnabled;
  final List<String> statuses, categories;
  final String? destination;

  static const _keep = Object();

  AnalyticsFilters copyWith({
    String? preset,
    String? dateFrom,
    String? dateTo,
    String? dateBasis,
    String? granularity,
    bool? compareEnabled,
    List<String>? statuses,
    List<String>? categories,
    Object? destination = _keep,
  }) =>
      AnalyticsFilters(
        preset: preset ?? this.preset,
        dateFrom: dateFrom ?? this.dateFrom,
        dateTo: dateTo ?? this.dateTo,
        dateBasis: dateBasis ?? this.dateBasis,
        granularity: granularity ?? this.granularity,
        compareEnabled: compareEnabled ?? this.compareEnabled,
        statuses: statuses ?? this.statuses,
        categories: categories ?? this.categories,
        destination: identical(destination, _keep) ? this.destination : destination as String?,
      );

  int get activeCount =>
      (statuses.isNotEmpty ? 1 : 0) +
      (categories.isNotEmpty ? 1 : 0) +
      (destination != null ? 1 : 0) +
      (dateBasis != 'expense_date' ? 1 : 0) +
      (granularity != 'auto' ? 1 : 0);

  static AnalyticsFilters defaults() {
    final r = presetRange('30d');
    return AnalyticsFilters(preset: '30d', dateFrom: r.$1, dateTo: r.$2);
  }
}

/// date-fns subMonths: the day is clamped to the end of the target month.
DateTime _subMonths(DateTime d, int months) {
  final last = DateTime(d.year, d.month - months + 1, 0).day;
  return DateTime(d.year, d.month - months, d.day > last ? last : d.day);
}

(String, String) presetRange(String preset) {
  final now = DateTime.now();
  DateTime days(int n) => DateTime(now.year, now.month, now.day - n);
  final from = switch (preset) {
    '7d' => days(6),
    '90d' => days(89),
    '6m' => _subMonths(now, 6),
    '12m' => _subMonths(now, 12),
    _ => days(29),
  };
  return (ymd(from), ymd(now));
}

typedef Totals = ({double amount, int count});

class Kpis {
  double totalAmount = 0, avgAmount = 0, pendingAmount = 0, approvedAmount = 0, rejectedAmount = 0;
  int totalCount = 0, pendingCount = 0, approvedCount = 0, rejectedCount = 0, activeSubmitters = 0;
  double? finalizedApprovalRate;
}

class TimeBucket {
  TimeBucket(this.label, this.amount, this.count, [this.prevAmount]);
  final String label;
  final double amount;
  final int count;
  final double? prevAmount;
}

class Share {
  Share(this.name, this.amount, this.count, this.pct, [this.statusClass]);
  final String name;
  final double amount;
  final int count;
  final double pct;
  final String? statusClass;
}

class Range {
  Range(this.label, this.min, this.max);
  final String label;
  final double min;
  final double? max;
  int count = 0;
  double amount = 0;
  double pct = 0;
}

class AnalyticsResult {
  late Kpis kpis;
  Kpis? prev;
  late List<TimeBucket> trend;
  late List<Share> categories, statuses, destinations;
  late List<({String label, Map<String, double> values})> categoryTrend;
  late List<Range> aging, histogram;
  late List<TimeBucket> weekdays;
  late List<({String label, double value})> cumulative;
  late List<Map<String, dynamic>> topExpenses;
  late List<String> insights;
}

double safeAmount(Object? v) {
  final n = v is num ? v.toDouble() : double.tryParse('${v ?? ''}') ?? 0;
  return n.isFinite ? n : 0;
}

String _classify(String status) => switch (status) {
      'draft' => 'draft',
      'submitted' || 'under_review' || 'level_1_verified' || 'level_2_verified' || 'verified' || 'edited' => 'pending',
      'approved' || 'paid' => 'approved',
      'rejected' => 'rejected',
      _ => 'other',
    };

const _statusOrder = ['submitted', 'under_review', 'level_1_verified', 'level_2_verified', 'verified', 'edited', 'approved', 'paid', 'rejected', 'draft'];

/// Stable sort, as JavaScript's.
List<T> _sorted<T>(Iterable<T> items, num Function(T, T) compare) {
  final indexed = items.toList().asMap().entries.toList()
    ..sort((a, b) {
      final c = compare(a.value, b.value);
      return c != 0 ? c.sign.toInt() : a.key.compareTo(b.key);
    });
  return [for (final e in indexed) e.value];
}

/// JavaScript's `new Date(raw)`: a date-only string is UTC midnight.
DateTime? _jsDate(Object? raw) {
  if (raw == null) return null;
  var s = '$raw';
  if (s.isEmpty) return null;
  if (s.length == 10) s = '${s}T00:00:00Z';
  return DateTime.tryParse(s)?.toLocal();
}

DateTime? _expenseDate(Map<String, dynamic> r, String basis) => _jsDate(basis == 'expense_date' ? r['trip_start'] : r['created_at']);

String _two(int n) => n.toString().padLeft(2, '0');

String _dateToKey(DateTime d, String g) {
  if (g == 'daily') return '${d.year}-${_two(d.month)}-${_two(d.day)}';
  if (g == 'weekly') {
    final thu = DateTime(d.year, d.month, d.day + 3 - (d.weekday - 1));
    final week1 = DateTime(thu.year, 1, 4);
    final week = 1 + ((thu.difference(week1).inMilliseconds / 86400000 - 3 + (week1.weekday - 1)) / 7).round();
    return '${thu.year}-W${_two(week)}';
  }
  return '${d.year}-${_two(d.month)}';
}

List<String> _bucketKeys(DateTime from, DateTime to, String g) {
  final keys = <String>[];
  var cursor = DateTime(from.year, from.month, from.day);
  final end = DateTime(to.year, to.month, to.day, 23, 59, 59, 999);
  while (!cursor.isAfter(end)) {
    final key = _dateToKey(cursor, g);
    if (keys.isEmpty || keys.last != key) keys.add(key);
    cursor = switch (g) {
      'daily' => DateTime(cursor.year, cursor.month, cursor.day + 1),
      'weekly' => DateTime(cursor.year, cursor.month, cursor.day + 7),
      _ => DateTime(cursor.year, cursor.month + 1, cursor.day),
    };
  }
  return keys;
}

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

String _keyLabel(String key) {
  if (key.contains('-W')) {
    final p = key.split('-W');
    return 'W${p[1]} ${p[0]}';
  }
  final p = key.split('-');
  if (p.length == 2) return '${_months[int.parse(p[1]) - 1]} ${p[0]}';
  return '${p[1]}/${p[2]}';
}

(DateTime, DateTime) _previousPeriod(DateTime from, DateTime to) {
  final duration = to.difference(from);
  final prevTo = from.subtract(const Duration(milliseconds: 1));
  return (prevTo.subtract(duration), prevTo);
}

Kpis _kpis(List<Map<String, dynamic>> rows) {
  final k = Kpis()..totalCount = rows.length;
  for (final e in rows) {
    final amount = safeAmount(e['total_amount']);
    k.totalAmount += amount;
    switch (_classify('${e['status']}')) {
      case 'pending' || 'other':
        k.pendingAmount += amount;
        k.pendingCount++;
      case 'approved':
        k.approvedAmount += amount;
        k.approvedCount++;
      case 'rejected':
        k.rejectedAmount += amount;
        k.rejectedCount++;
    }
  }
  k.avgAmount = k.totalCount > 0 ? k.totalAmount / k.totalCount : 0;
  final finalized = k.approvedCount + k.rejectedCount;
  // Already a percentage; the screen multiplies by 100 again, as the website does.
  k.finalizedApprovalRate = finalized > 0 ? (k.approvedCount / finalized) * 100 : null;
  k.activeSubmitters = rows.map((e) => e['user_id']).toSet().length;
  return k;
}

Map<String, Totals> _group(List<Map<String, dynamic>> rows, String Function(Map<String, dynamic>) key) {
  final map = <String, Totals>{};
  for (final e in rows) {
    final k = key(e);
    final cur = map[k] ?? (amount: 0.0, count: 0);
    map[k] = (amount: cur.amount + safeAmount(e['total_amount']), count: cur.count + 1);
  }
  return map;
}

const _otherCategory = 'Other categories';

String _category(Map<String, dynamic> e) {
  final c = (e['category'] as String?)?.trim();
  return c == null || c.isEmpty ? 'Uncategorized' : c;
}

/// A number as JavaScript prints it.
num _js(double v) => v == v.roundToDouble() ? v.toInt() : v;

AnalyticsResult _compute(List<Map<String, dynamic>> rows, List<Map<String, dynamic>>? prevRows, DateTime from, DateTime to, String granularity, String basis) {
  final r = AnalyticsResult()
    ..kpis = _kpis(rows)
    ..prev = prevRows == null ? null : _kpis(prevRows);
  final keys = _bucketKeys(from, to, granularity);

  // Trend.
  Map<String, Totals> byKey(List<Map<String, dynamic>> list, List<String> within) {
    final map = <String, Totals>{for (final k in within) k: (amount: 0.0, count: 0)};
    for (final e in list) {
      final d = _expenseDate(e, basis);
      if (d == null) continue;
      final k = _dateToKey(d, granularity);
      final b = map[k];
      if (b != null) map[k] = (amount: b.amount + safeAmount(e['total_amount']), count: b.count + 1);
    }
    return map;
  }

  final current = byKey(rows, keys);
  var prevSorted = <Totals>[];
  if (prevRows != null) {
    final (pf, pt) = _previousPeriod(from, to);
    final map = byKey(prevRows, _bucketKeys(pf, pt, granularity));
    prevSorted = [for (final k in map.keys.toList()..sort()) map[k]!];
  }
  r.trend = [
    for (var i = 0; i < keys.length; i++)
      TimeBucket(_keyLabel(keys[i]), current[keys[i]]!.amount, current[keys[i]]!.count, i < prevSorted.length ? prevSorted[i].amount : null),
  ];

  // Categories.
  final sorted = _sorted(_group(rows, _category).entries, (a, b) => b.value.amount - a.value.amount);
  final total = sorted.fold(0.0, (s, e) => s + e.value.amount);
  double pct(double a) => total > 0 ? a / total * 100 : 0;
  r.categories = [for (final e in sorted.take(10)) Share(e.key, e.value.amount, e.value.count, pct(e.value.amount))];
  final restAmount = sorted.skip(10).fold(0.0, (s, e) => s + e.value.amount);
  if (restAmount > 0) {
    r.categories.add(Share(_otherCategory, restAmount, sorted.skip(10).fold(0, (s, e) => s + e.value.count), pct(restAmount)));
  }

  final top = r.categories.where((c) => c.name != _otherCategory).take(5).map((c) => c.name).toSet();
  final trendMap = {for (final k in keys) k: <String, double>{}};
  for (final e in rows) {
    final d = _expenseDate(e, basis);
    if (d == null) continue;
    final b = trendMap[_dateToKey(d, granularity)];
    if (b == null) continue;
    final name = top.contains(_category(e)) ? _category(e) : _otherCategory;
    b[name] = (b[name] ?? 0) + safeAmount(e['total_amount']);
  }
  r.categoryTrend = [for (final k in keys) (label: _keyLabel(k), values: trendMap[k]!)];

  // Statuses.
  int order(String s) {
    final i = _statusOrder.indexOf(s);
    return i < 0 ? 100 : i;
  }

  r.statuses = _sorted(
    _group(rows, (e) => '${e['status']}').entries.map((e) =>
        Share(e.key, e.value.amount, e.value.count, rows.isEmpty ? 0 : e.value.count / rows.length * 100, _classify(e.key))),
    (a, b) => order(a.name) - order(b.name),
  );

  // Destinations.
  r.destinations = _sorted(
    _group(rows, (e) {
      final d = (e['destination'] as String?)?.trim();
      return d == null || d.isEmpty ? 'Unspecified' : d;
    }).entries.map((e) => Share(e.key, e.value.amount, e.value.count, pct(e.value.amount))),
    (a, b) => b.amount - a.amount,
  ).take(10).toList();

  // Pending aging.
  r.aging = [
    Range('0–2 days', 0, 2),
    Range('3–7 days', 3, 7),
    Range('8–14 days', 8, 14),
    Range('15–30 days', 15, 30),
    Range('Over 30 days', 31, null),
  ];
  final now = DateTime.now();
  var pendingTotal = 0.0;
  for (final e in rows.where((e) => _classify('${e['status']}') == 'pending')) {
    pendingTotal += safeAmount(e['total_amount']);
    final submitted = _jsDate(e['created_at']);
    if (submitted == null) continue;
    final age = (now.difference(submitted).inMilliseconds / 86400000).floor();
    for (final b in r.aging) {
      if (age >= b.min && (b.max == null || age <= b.max!)) {
        b.count++;
        b.amount += safeAmount(e['total_amount']);
        break;
      }
    }
  }
  for (final b in r.aging) {
    b.pct = pendingTotal > 0 ? b.amount / pendingTotal * 100 : 0;
  }

  // Histogram.
  r.histogram = [
    Range('Under ₹500', 0, 499.99),
    Range('₹500–₹999', 500, 999.99),
    Range('₹1,000–₹4,999', 1000, 4999.99),
    Range('₹5,000–₹9,999', 5000, 9999.99),
    Range('₹10,000–₹24,999', 10000, 24999.99),
    Range('₹25,000+', 25000, null),
  ];
  for (final e in rows) {
    final amount = safeAmount(e['total_amount']);
    for (final b in r.histogram) {
      if (amount >= b.min && (b.max == null || amount <= b.max!)) {
        b.count++;
        b.amount += amount;
        break;
      }
    }
  }

  // Weekdays, Monday first.
  const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  final dayAmount = List.filled(7, 0.0);
  final dayCount = List.filled(7, 0);
  for (final e in rows) {
    final d = _expenseDate(e, basis);
    if (d == null) continue;
    dayCount[d.weekday - 1]++;
    dayAmount[d.weekday - 1] += safeAmount(e['total_amount']);
  }
  r.weekdays = [for (var i = 0; i < 7; i++) TimeBucket(days[i], dayAmount[i], dayCount[i])];

  var cum = 0.0;
  r.cumulative = [for (final b in r.trend) (label: b.label, value: cum += b.amount)];

  r.topExpenses = _sorted<Map<String, dynamic>>(rows, (a, b) => safeAmount(b['total_amount']) - safeAmount(a['total_amount'])).take(10).toList();

  // Quick insights: the website lists these raw "key:{json}" strings.
  final insights = <String>[];
  void add(String key, Map<String, Object> data) => insights.add('$key:${jsonEncode(data)}');
  if (r.categories.isNotEmpty && r.categories.first.pct >= 10) {
    add('topCategory', {'category': r.categories.first.name, 'pct': r.categories.first.pct.round()});
  }
  final prev = r.prev;
  if (prev != null && prev.totalAmount > 0 && r.kpis.totalAmount > 0) {
    final change = (r.kpis.totalAmount - prev.totalAmount) / prev.totalAmount * 100;
    add(change >= 0 ? 'spendIncreased' : 'spendDecreased', {'pct': (change + 0.5).floor().abs()});
  }
  if (r.kpis.totalCount > 0) {
    final p = r.kpis.pendingCount / r.kpis.totalCount * 100;
    if (p >= 20) add('pendingShare', {'pct': p.round()});
  }
  final topDay = _sorted<TimeBucket>(r.weekdays, (a, b) => b.amount - a.amount).first;
  if (topDay.count > 0) add('topWeekday', {'day': topDay.label});
  if (r.categories.length >= 3) {
    final top3 = r.categories.take(3).fold(0.0, (s, c) => s + c.pct);
    if (top3 >= 60) add('categoryConcentration', {'pct': top3.round()});
  }
  if (r.topExpenses.isNotEmpty) {
    final largest = r.topExpenses.first['total_amount'];
    if (largest != null && largest != 0 && largest != '') add('largestExpense', {'amount': _js(safeAmount(largest))});
  }
  r.insights = insights.take(6).toList();
  return r;
}

Future<AnalyticsResult?> fetchAnalytics(AnalyticsFilters f) async {
  final org = session.organizationId;
  if (org == null) return null;
  final from = DateTime.parse('${f.dateFrom}T00:00:00');
  final to = DateTime.parse('${f.dateTo}T23:59:59');
  final field = f.dateBasis == 'expense_date' ? 'trip_start' : 'created_at';
  final userId = session.userId;

  Future<List<Map<String, dynamic>>> page(DateTime a, DateTime b) async {
    final rows = <Map<String, dynamic>>[];
    for (var offset = 0;; offset += 1000) {
      var q = db
          .from('expenses')
          .select('id,organization_id,user_id,title,transaction_number,status,total_amount,category,destination,trip_start,trip_end,created_at,updated_at,batch_id,approval_tier,assigned_engineer_id,assigned_reviewer_id')
          .eq('organization_id', org)
          .neq('status', 'draft')
          .gte(field, a.toUtc().toIso8601String())
          .lte(field, b.toUtc().toIso8601String())
          .eq('user_id', userId);
      if (f.statuses.isNotEmpty) q = q.inFilter('status', f.statuses);
      if (f.categories.isNotEmpty) q = q.inFilter('category', f.categories);
      if (f.destination != null) q = q.eq('destination', f.destination!);
      final chunk = await q.range(offset, offset + 999);
      rows.addAll(chunk);
      if (chunk.length < 1000) break;
    }
    return rows;
  }

  final rows = await page(from, to);
  List<Map<String, dynamic>>? prev;
  if (f.compareEnabled) {
    final (pf, pt) = _previousPeriod(from, to);
    prev = await page(pf, pt);
  }
  var g = f.granularity;
  if (g == 'auto') {
    final days = (to.difference(from).inMilliseconds / 86400000).ceil();
    g = days <= 45 ? 'daily' : (days <= 180 ? 'weekly' : 'monthly');
  }
  return _compute(rows, prev, from, to, g, f.dateBasis);
}
