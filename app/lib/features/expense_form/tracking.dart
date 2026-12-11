// Ports of recommendedCategories.ts, recommendedFormFieldOptions.ts and expenseFieldMemory.ts.
import 'package:flutter/foundation.dart';

import '../../core/db.dart';
import 'field_config.dart';
import 'util.dart';

const _common = ['Travel', 'Food', 'Office Supplies', 'Transport', 'Meals', 'Fuel', 'Accommodation'];

/// [limit] is 4 on the single form and 3 on the batch form, as on the website.
Future<List<String>> recommendedCategories(String org, String userId, List<String> categories, {int limit = 4}) async {
  if (categories.isEmpty) return [];
  try {
    final data = await soft(db
        .from('category_usage_tracking')
        .select('category_name, usage_count')
        .eq('organization_id', org)
        .eq('user_id', userId)
        .order('usage_count', ascending: false)
        .order('last_used_at', ascending: false)
        .limit(4));
    var out = <String>[
      for (final r in data ?? const [])
        if (categories.contains(r['category_name'])) r['category_name'] as String,
    ];
    if (out.length < 3) {
      final common = categories
          .where((c) => !out.contains(c) && _common.any((h) => c.toLowerCase().contains(h.toLowerCase())))
          .toList();
      out = [...out, ...common.take(3 - out.length)];
      if (out.length < 3) out = [...out, ...categories.where((c) => !out.contains(c)).toList().take(3 - out.length)];
    }
    return out.take(limit).toList();
  } catch (_) {
    return categories.take(3).toList();
  }
}

Future<void> trackCategoryUsage(String org, String userId, String category) async {
  if (category.isEmpty) return;
  try {
    await db.rpc('increment_category_usage',
        params: {'p_organization_id': org, 'p_user_id': userId, 'p_category_name': category});
    return;
  } catch (_) {}
  try {
    final existing = await soft(db
        .from('category_usage_tracking')
        .select('usage_count')
        .eq('organization_id', org)
        .eq('user_id', userId)
        .eq('category_name', category)
        .maybeSingle());
    await db.from('category_usage_tracking').upsert({
      'organization_id': org,
      'user_id': userId,
      'category_name': category,
      'usage_count': existing == null ? 1 : toIntOr0(existing['usage_count']) + 1,
      'last_used_at': DateTime.now().toUtc().toIso8601String(),
    }, onConflict: 'organization_id,user_id,category_name');
  } catch (e) {
    debugPrint('Failed to track category usage: $e');
  }
}

// ---------------------------------------------------------------- option usage

List<dynamic>? _usage;
DateTime _usageAt = DateTime(0);
String _usageKey = '';

Future<List<dynamic>> _usageRows(String org, String userId) async {
  final key = '$org:$userId';
  if (_usage != null && _usageKey == key && DateTime.now().difference(_usageAt).inSeconds < 60) return _usage!;
  final data = await soft(db
      .from('form_field_option_usage_tracking')
      .select('field_key, field_kind, option_value, usage_count, last_used_at')
      .eq('organization_id', org)
      .eq('user_id', userId)
      .order('usage_count', ascending: false)
      .order('last_used_at', ascending: false));
  if (data == null) return const [];
  _usage = data;
  _usageKey = key;
  _usageAt = DateTime.now();
  return data;
}

/// Up to four "recent" options for a dropdown: used ones first, padded with the first options.
Future<List<String>> recommendedOptions(
    String org, String userId, String kind, String fieldKey, List<String> options) async {
  if (options.isEmpty) return [];
  final rows = await _usageRows(org, userId);
  var out = <String>[
    for (final r in rows)
      if (r['field_key'] == fieldKey && r['field_kind'] == kind && options.contains(r['option_value']))
        r['option_value'] as String,
  ].take(4).toList();
  if (out.length < 4) out = [...out, ...options.where((o) => !out.contains(o)).toList().take(4 - out.length)];
  return out;
}

Future<void> trackOptionUsage(String org, String userId, String fieldKey, String kind, String value) async {
  final v = value.trim();
  if (v.isEmpty) return;
  try {
    await db.rpc('increment_form_field_option_usage', params: {
      'p_organization_id': org,
      'p_user_id': userId,
      'p_field_key': fieldKey,
      'p_field_kind': kind,
      'p_option_value': v,
    });
  } catch (e) {
    debugPrint('trackOptionUsage: $e');
  }
  _usage = null;
}

Future<void> trackBaseSelections(
    String org, String userId, Map<String, BaseFieldConfig> fields, Map<String, String> values) async {
  await Future.wait([
    for (final f in fields.values)
      if (f.inputType == 'dropdown' && (values[f.key] ?? '').trim().isNotEmpty)
        trackOptionUsage(org, userId, f.key, 'base', values[f.key]!),
  ]);
}

Future<void> trackSelectionsForCategory(String org, String userId, String category, Map<String, String> values,
    Map<String, String> branchValues, bool allowConditional) async {
  if (category.trim().isEmpty) return;
  final cat = await soft(
      db.from('expense_categories').select('id').eq('organization_id', org).eq('name', category).maybeSingle());
  if (cat == null) return;
  final assignments = await soft(db
      .from('expense_category_form_fields')
      .select('template_id, expense_form_field_templates(field_type)')
      .eq('organization_id', org)
      .eq('category_id', cat['id'] as Object));
  final selects = <(String, String)>[
    for (final r in assignments ?? const [])
      if (r['expense_form_field_templates']?['field_type'] == 'select' &&
          (values[r['template_id']] ?? '').trim().isNotEmpty)
        (r['template_id'] as String, values[r['template_id']]!),
  ];
  var branchSelects = <(String, String)>[];
  if (allowConditional && selects.isNotEmpty) {
    final results = await Future.wait([for (final s in selects) fetchOptionBranches(org, s.$1, s.$2)]);
    branchSelects = [
      for (final b in results.expand((r) => r.branches))
        if (b.fieldType == 'select' && (branchValues[b.id] ?? '').trim().isNotEmpty) (b.id, branchValues[b.id]!),
    ];
  }
  await Future.wait([
    for (final s in selects) trackOptionUsage(org, userId, s.$1, 'template', s.$2),
    for (final s in branchSelects) trackOptionUsage(org, userId, s.$1, 'branch', s.$2),
  ]);
}

// ---------------------------------------------------------------- recent free-text values

final _bootstrapped = <String>{};
List<dynamic>? _recent;
String _recentKey = '';
DateTime _recentAt = DateTime(0);

/// Recently used values keyed by field identity ("system:title", "custom:ID", "branch:ID").
Future<Map<String, List<String>>> recentValues(String org, String userId) async {
  final key = '$org:$userId';
  var rows = _recentKey == key && DateTime.now().difference(_recentAt).inSeconds < 60 ? _recent : null;
  if (rows == null) {
    if (_bootstrapped.add(key)) {
      await soft(db.rpc('bootstrap_my_expense_field_memory_v1', params: {'p_organization_id': org}));
    }
    final data = await soft(db.rpc('get_recent_expense_field_values_v1',
        params: {'p_organization_id': org, 'p_field_identities': null}));
    if (data is! List) return {};
    rows = data;
    _recent = data;
    _recentKey = key;
    _recentAt = DateTime.now();
  }
  final out = <String, List<String>>{};
  for (final r in rows) {
    (out['${r['field_identity']}'] ??= []).add('${r['display_value']}');
  }
  return out;
}

Future<void> recordRecentValues(String expenseId) async {
  try {
    await db.rpc('record_recent_expense_field_values_v1', params: {'p_expense_id': expenseId});
    _recent = null;
  } catch (e) {
    debugPrint('recordRecentValues: $e');
  }
}
