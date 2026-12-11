import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../../core/session.dart' show session;

String newUuid() => const Uuid().v4();

/// JSON numbers as JavaScript would send them (100, not 100.0).
num jsNum(num v) => v.isFinite && v == v.truncateToDouble() ? v.toInt() : v;

/// JavaScript `String(number)`.
String jsNumStr(num v) => '${jsNum(v)}';

/// JavaScript `parseFloat`: reads the leading number, null when there is none.
double? jsParseFloat(String s) {
  final m = RegExp(r'^[+-]?(\d+(\.\d*)?|\.\d+)([eE][+-]?\d+)?').firstMatch(s.trimLeft());
  return m == null ? null : double.tryParse(m.group(0)!);
}

/// supabase-js reports a failed read as `data: null`; this does the same.
Future<T?> soft<T>(Future<T> f) async {
  try {
    return await f;
  } catch (_) {
    return null;
  }
}

/// A `throw new Error(message)`.
class AppError implements Exception {
  AppError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// The message of a thrown value (JavaScript `error.message`).
String messageOf(Object? e) {
  if (e == null) return '';
  if (e is String) return e;
  if (e is AppError) return e.message;
  if (e is PostgrestException) return e.message;
  try {
    final m = (e as dynamic).message;
    if (m is String) return m;
  } catch (_) {}
  return '$e'.replaceFirst('Exception: ', '');
}

String codeOf(Object? e) => e is PostgrestException ? (e.code ?? '') : '';

bool flag(String key) => session.hasFlag(key);

const _months = [
  'January', 'February', 'March', 'April', 'May', 'June',
  'July', 'August', 'September', 'October', 'November', 'December',
];

/// date-fns `PPP`, e.g. "December 10th, 2026".
String longDate(DateTime d) {
  final n = d.day;
  final suffix = (n % 100 >= 11 && n % 100 <= 13) ? 'th' : switch (n % 10) { 1 => 'st', 2 => 'nd', 3 => 'rd', _ => 'th' };
  return '${_months[n - 1]} $n$suffix, ${d.year}';
}
