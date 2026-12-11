// Custom form field filters and date ranges of the Detailed Expense report.
import 'package:flutter/foundation.dart';

import '../../core/db.dart';

import '../../widgets/ui.dart';

typedef Json = Map<String, dynamic>;

/// Select/checkbox field name -> choice value -> label.
typedef FilterFields = Map<String, Map<String, String>>;

List<List<T>> _chunks<T>(List<T> list, int size) =>
    [for (var i = 0; i < list.length; i += size) list.sublist(i, i + size > list.length ? list.length : i + size)];

List<String> _options(Object? options) {
  if (options is! List) return [];
  return [
    for (final o in options)
      if (o is Map)
        ('${o['value'] ?? ''}'.trim().isNotEmpty
            ? '${o['value']}'.trim()
            : '${o['label'] ?? ''}'.trim().isNotEmpty
                ? '${o['label']}'.trim()
                : '$o'.trim())
      else
        '${o ?? ''}'.trim()
  ].where((s) => s.isNotEmpty).toList();
}

void _upsert(FilterFields fields, Object? name, Object? type, Object? options) {
  final label = '${name ?? ''}'.trim();
  if (label.isEmpty || (type != 'select' && type != 'checkbox')) return;
  final choices = fields.putIfAbsent(label, () => {});
  if (type == 'checkbox') {
    choices['true'] = 'Yes';
    choices['false'] = 'No';
  } else {
    for (final o in _options(options)) {
      choices.putIfAbsent(o, () => o);
    }
  }
}

Future<List<Json>> _allPages(Future<List<Json>> Function(int from, int to) page, String context) async {
  final rows = <Json>[];
  var offset = 0;
  while (true) {
    try {
      final data = await page(offset, offset + 999);
      rows.addAll(data);
      if (data.length < 1000) break;
      offset += 1000;
    } catch (e) {
      debugPrint('$context: $e');
      break;
    }
  }
  return rows;
}

Future<FilterFields> fetchFilterFields(String org) async {
  final FilterFields fields = {};
  Future<List<Json>> typed(String table) => _allPages(
      (from, to) => db
          .from(table)
          .select('id, name, field_type, options')
          .eq('organization_id', org)
          .inFilter('field_type', ['select', 'checkbox'])
          .order('id', ascending: true)
          .range(from, to),
      table);

  for (final r in await typed('expense_form_field_templates')) {
    _upsert(fields, r['name'], r['field_type'], r['options']);
  }
  final assigned = await _allPages(
      (from, to) => db
          .from('expense_category_form_fields')
          .select('id, expense_form_field_templates(name, field_type, options)')
          .eq('organization_id', org)
          .order('id', ascending: true)
          .range(from, to),
      'expense_category_form_fields');
  for (final r in assigned) {
    final tpl = r['expense_form_field_templates'];
    if (tpl is Map) _upsert(fields, tpl['name'], tpl['field_type'], tpl['options']);
  }
  for (final r in await typed('expense_form_field_option_branches')) {
    _upsert(fields, r['name'], r['field_type'], r['options']);
  }
  return fields;
}

Future<List<Json>> _valueRows(String org, List<String> ids) async {
  for (var attempt = 0;; attempt++) {
    try {
      return await db
          .from('expense_form_field_values')
          .select('expense_id, field_value, template_id, branch_field_id')
          .inFilter('expense_id', ids)
          .eq('organization_id', org);
    } catch (e) {
      if ('$e'.contains('57014') && attempt < 2) {
        await Future<void>.delayed(Duration(milliseconds: 300 * (1 << attempt)));
        continue;
      }
      debugPrint('expense_form_field_values: $e');
      return [];
    }
  }
}

Future<Map<Object?, String>> _fieldNames(String org, String table, List<Object?> ids) async {
  final names = <Object?, String>{};
  for (final batch in _chunks(ids.map((e) => '$e').toList(), 50)) {
    for (final useOrg in [true, false]) {
      try {
        var q = db.from(table).select('id, name, field_key').inFilter('id', batch);
        if (useOrg) q = q.eq('organization_id', org);
        final rows = await q;
        if (rows.isEmpty) continue;
        for (final r in rows) {
          var name = '${r['name'] ?? ''}'.trim();
          if (name.isEmpty) {
            name = '${r['field_key'] ?? ''}'
                .trim()
                .replaceAll(RegExp(r'[_-]+'), ' ')
                .split(RegExp(r'\s+'))
                .map((w) => w.isEmpty ? w : '${w[0].toUpperCase()}${w.substring(1)}')
                .join(' ');
          }
          names[r['id']] = name;
        }
        break;
      } catch (e) {
        debugPrint('$table: $e');
      }
    }
  }
  return names;
}

/// Values actually used on approved expenses in the period.
Future<Map<String, Set<String>>> fetchFilledValues(String org,
    {required String year, required String month, required String category}) async {
  var q = db.from('expenses').select('id').eq('organization_id', org).eq('status', 'approved');
  if (category != 'all') q = q.ilike('category', category);
  q = q.gte('trip_start', '$year-01-01').lte('trip_start', '$year-12-31');
  if (month != 'all') {
    // The website converts local midnight to a UTC date, which in India lands a day early.
    String utc(DateTime d) => d.toUtc().toIso8601String().substring(0, 10);
    final y = int.parse(year), m = int.parse(month);
    q = q.gte('trip_start', utc(DateTime(y, m, 1))).lte('trip_start', utc(DateTime(y, m + 1, 0)));
  }
  final ids = [for (final r in await q) '${r['id']}'];

  final rows = <Json>[];
  for (final group in _chunks(_chunks(ids, 25), 3)) {
    for (final r in await Future.wait(group.map((batch) => _valueRows(org, batch)))) {
      rows.addAll(r);
    }
  }
  if (rows.isEmpty) return {};

  final templates = await _fieldNames(
      org, 'expense_form_field_templates', {for (final r in rows) r['template_id']}.where((e) => e != null).toList());
  final branches = await _fieldNames(org, 'expense_form_field_option_branches',
      {for (final r in rows) r['branch_field_id']}.where((e) => e != null).toList());

  final filled = <String, Set<String>>{};
  for (final r in rows) {
    final value = '${r['field_value'] ?? ''}'.trim();
    if (value.isEmpty) continue;
    var name = templates[r['template_id']] ?? '';
    if (name.isEmpty) name = branches[r['branch_field_id']] ?? '';
    if (name.isEmpty && (r['template_id'] != null || r['branch_field_id'] != null)) name = 'Custom field';
    if (name.isEmpty) continue;
    (filled[name] ??= {}).add(value);
  }
  return filled;
}

/// Week wins over month, month over year (ISO weeks).
({String from, String to}) detailedDateRange(String year, String month, String week) {
  final y = int.parse(year);
  if (week != 'all') {
    final jan4 = DateTime.utc(y, 1, 4);
    final start = DateTime.utc(y, 1, 4 - (jan4.weekday - 1) + (int.parse(week) - 1) * 7);
    return (from: ymd(start), to: ymd(DateTime.utc(start.year, start.month, start.day + 6)));
  }
  if (month != 'all') {
    final m = int.parse(month);
    return (from: ymd(DateTime(y, m, 1)), to: ymd(DateTime(y, m + 1, 0)));
  }
  return (from: '$year-01-01', to: '$year-12-31');
}
