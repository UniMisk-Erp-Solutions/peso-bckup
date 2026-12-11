import 'package:intl/intl.dart';

import 'i18n.dart';

final _inr = NumberFormat.currency(locale: 'en_IN', symbol: '₹', decimalDigits: 2);

String formatINR(num? amount) => _inr.format(amount ?? 0);

num toNum(Object? v) => v is num ? v : num.tryParse('${v ?? ''}') ?? 0;

/// Date-only strings are parsed as local dates, avoiding the off-by-one day.
DateTime? parseDate(Object? v) {
  if (v == null) return null;
  if (v is DateTime) return v;
  final s = '$v';
  if (RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(s)) {
    final p = s.split('-').map(int.parse).toList();
    return DateTime(p[0], p[1], p[2]);
  }
  return DateTime.tryParse(s)?.toLocal();
}

String ymd(DateTime d) => DateFormat('yyyy-MM-dd').format(d);

String formatDate(Object? v, [String pattern = 'MMM d, yyyy']) {
  final d = parseDate(v);
  if (d == null) return '-';
  try {
    return DateFormat(pattern, I18n.instance.lang).format(d);
  } catch (_) {
    return DateFormat(pattern).format(d);
  }
}

String formatDateTime(Object? v) => formatDate(v, 'MMM d, yyyy h:mm a');
