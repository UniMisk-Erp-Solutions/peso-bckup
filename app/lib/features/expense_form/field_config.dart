// Ports of expenseFormConfig.ts, translateBaseFieldConfig.ts, conditionalFormFields.ts,
// runtimeOptionBranches.ts, useOnDemandOptionBranches.ts and expenseFormFieldPayload.ts.
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../core/db.dart';
import '../../core/i18n.dart';
import '../../core/session.dart' show DbRow;
import 'util.dart';

const baseFieldKeys = ['category', 'title', 'destination', 'expense_date', 'purpose', 'amount'];

const _defaultLabels = {
  'category': 'Category',
  'title': 'Title',
  'destination': 'Vendor / Location',
  'expense_date': 'Expense Date',
  'purpose': 'Purpose',
  'amount': 'Amount',
};

const _labelKeys = {
  'category': 'expenses:form.fields.category',
  'title': 'expenses:form.fields.title',
  'destination': 'expenses:form.fields.destination',
  'expense_date': 'expenses:form.fields.expenseDate',
  'purpose': 'expenses:form.fields.purpose',
  'amount': 'expenses:form.fields.amount',
};

class BaseFieldConfig {
  BaseFieldConfig(this.key, this.label,
      {this.visible = true, this.required = true, this.inputType = 'default', this.options = const []});
  final String key;
  final String label;
  final bool visible;
  final bool required;
  final String inputType; // default | text | number | dropdown
  final List<String> options;
}

Map<String, BaseFieldConfig> defaultBaseFields() => {
      for (final k in baseFieldKeys) k: BaseFieldConfig(k, _defaultLabels[k]!, required: k != 'purpose'),
    };

List<String> _normalizeOptions(Object? raw) {
  var v = raw;
  if (raw is String) {
    try {
      v = jsonDecode(raw);
    } catch (_) {
      v = raw.split(RegExp(r'[\n,]')).map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
    }
  }
  if (v is! List) return const [];
  return v.map((e) => e == null ? '' : '$e'.trim()).where((s) => s.isNotEmpty).toList();
}

Map<String, BaseFieldConfig> resolveBaseFields(List<dynamic> rows) {
  final out = defaultBaseFields();
  for (final r in rows) {
    final key = r['field_key'] as String?;
    final base = out[key];
    if (key == null || base == null) continue;
    final type = (r['input_type'] as String?) ?? base.inputType;
    out[key] = BaseFieldConfig(
      key,
      (r['label'] ?? (r.containsKey('label') ? '' : base.label)) as String,
      visible: r.containsKey('is_visible') ? r['is_visible'] == true : base.visible,
      required: r.containsKey('is_required') ? r['is_required'] == true : base.required,
      inputType: const ['default', 'text', 'number', 'dropdown'].contains(type) ? type : 'default',
      options: r.containsKey('options') ? _normalizeOptions(r['options']) : base.options,
    );
  }
  return out;
}

/// The config with default (English) labels replaced by the current language.
BaseFieldConfig translatedField(Map<String, BaseFieldConfig> config, String key) {
  final c = config[key]!;
  if (c.label.isNotEmpty && c.label != _defaultLabels[key]) return c;
  return BaseFieldConfig(key, t(_labelKeys[key]!),
      visible: c.visible, required: c.required, inputType: c.inputType, options: c.options);
}

// ---------------------------------------------------------------- conditional branches

const _maxDepth = 3;

class OptionBranch {
  OptionBranch({
    required this.id,
    required this.templateId,
    required this.optionValue,
    required this.parentBranchId,
    required this.fieldKey,
    required this.name,
    required this.fieldType,
    required this.required,
    required this.placeholder,
    required this.helpText,
    required this.defaultValue,
    required this.options,
    required this.order,
  });
  final String id, templateId, optionValue, fieldKey, name, fieldType;
  final String? parentBranchId, placeholder, helpText, defaultValue;
  final bool required;
  final List<String> options;
  final int order;
}

class VisibleBranch {
  VisibleBranch(this.branch, this.depth);
  final OptionBranch branch;
  final int depth;
}

List<OptionBranch> _sorted(Iterable<OptionBranch> l) => l.toList()..sort((a, b) => a.order - b.order);

List<VisibleBranch> visibleBranches(
    List<OptionBranch> branches, Map<String, String> templateValues, Map<String, String> branchValues, bool allowNested) {
  final visible = <VisibleBranch>[];
  final templates = {
    for (final b in branches)
      if (b.parentBranchId == null) b.templateId
  };

  void walk(String parentId, String value, int depth) {
    if (!allowNested || depth >= _maxDepth) return;
    for (final c in _sorted(branches.where((b) => b.parentBranchId == parentId && b.optionValue == value))) {
      visible.add(VisibleBranch(c, depth));
      if (c.fieldType == 'select') {
        final v = branchValues[c.id];
        if (v != null && v.isNotEmpty) walk(c.id, v, depth + 1);
      }
    }
  }

  for (final id in templates) {
    final value = templateValues[id];
    if (value == null || value.isEmpty) continue;
    for (final r in _sorted(branches.where((b) => b.templateId == id && b.parentBranchId == null && b.optionValue == value))) {
      visible.add(VisibleBranch(r, 1));
      if (r.fieldType == 'select' && allowNested) {
        final v = branchValues[r.id];
        if (v != null && v.isNotEmpty) walk(r.id, v, 1);
      }
    }
  }
  return visible;
}

Set<String> visibleBranchIds(List<OptionBranch> b, Map<String, String> tv, Map<String, String> bv, bool nested) =>
    {for (final v in visibleBranches(b, tv, bv, nested)) v.branch.id};

Map<String, String> initialBranchValues(
    List<OptionBranch> branches, Map<String, String> templateValues, bool allowNested, Map<String, String> existing) {
  final next = <String, String>{};
  for (final v in visibleBranches(branches, templateValues, existing, allowNested)) {
    final b = v.branch;
    if (existing.containsKey(b.id)) {
      next[b.id] = existing[b.id]!;
    } else if (b.defaultValue != null && b.defaultValue!.isNotEmpty) {
      next[b.id] = b.defaultValue!;
    } else if (b.fieldType == 'checkbox') {
      next[b.id] = 'false';
    }
  }
  return next;
}

List<String> missingBranchFields(
        List<OptionBranch> branches, Map<String, String> tv, Map<String, String> bv, bool allowNested) =>
    [
      for (final v in visibleBranches(branches, tv, bv, allowNested))
        if (v.branch.required && (bv[v.branch.id] ?? '').trim().isEmpty) v.branch.name,
    ];

bool branchUnderTemplate(OptionBranch b, String templateId, List<OptionBranch> all) {
  var current = b;
  while (current.parentBranchId != null) {
    final parent = all.where((x) => x.id == current.parentBranchId);
    if (parent.isEmpty) return false;
    current = parent.first;
  }
  return current.templateId == templateId;
}

int toIntOr0(Object? v) => v is num ? v.toInt() : int.tryParse('${v ?? ''}') ?? 0;

Future<({List<OptionBranch> branches, bool error})> fetchOptionBranches(
    String organizationId, String templateId, String optionValue) async {
  if (organizationId.isEmpty || optionValue.isEmpty) return (branches: <OptionBranch>[], error: false);
  try {
    final data = await db.rpc('get_runtime_form_option_configuration', params: {
      'p_organization_id': organizationId,
      'p_template_id': templateId,
      'p_parent_option_value': optionValue,
    });
    final raw = (data is Map ? data['branches'] as List? : null) ?? const [];
    return (
      branches: [
        for (final r in raw)
          OptionBranch(
            id: r['id'] as String,
            templateId: templateId,
            optionValue: '${r['parent_option_value']}',
            parentBranchId: r['parent_branch_id'] as String?,
            fieldKey: '${r['field_key']}',
            name: '${r['name']}',
            fieldType: '${r['field_type']}',
            required: r['required'] == true,
            placeholder: r['placeholder'] as String?,
            helpText: r['help_text'] as String?,
            defaultValue: r['default_value'] as String?,
            options: r['options'] is List ? (r['options'] as List).map((e) => '$e').toList() : const <String>[],
            order: toIntOr0(r['display_order']),
          ),
      ],
      error: false,
    );
  } catch (e) {
    debugPrint('fetchOptionBranches: $e');
    return (branches: <OptionBranch>[], error: true);
  }
}

/// useOnDemandOptionBranches: one option's branches per select template, fetched on demand.
class OptionBranches extends ChangeNotifier {
  OptionBranches(this.organizationId);
  final String organizationId;

  final _byTemplate = <String, List<OptionBranch>>{};
  final _status = <String, ({String state, String value})>{};
  final _cache = <String, List<OptionBranch>>{};
  final _generation = <String, int>{};
  int _epoch = 0;
  bool _disposed = false;

  List<OptionBranch> get branches => _byTemplate.values.expand((e) => e).toList();
  bool get hasError => _status.values.any((s) => s.state == 'error');

  bool _is(String templateId, String? value, String state) {
    final s = _status[templateId];
    return s != null && s.state == state && s.value == value;
  }

  bool isResolvedFor(String templateId, String? value) => (value ?? '').isEmpty || _is(templateId, value, 'ready');
  bool isLoadingFor(String templateId, String? value) => (value ?? '').isNotEmpty && _is(templateId, value, 'loading');
  bool hasErrorFor(String templateId, String? value) => (value ?? '').isNotEmpty && _is(templateId, value, 'error');

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> select(String templateId, String value) async {
    final mine = (_generation[templateId] ?? 0) + 1;
    final epoch = _epoch;
    _generation[templateId] = mine;
    if (value.isEmpty) {
      _byTemplate[templateId] = [];
      _status.remove(templateId);
      return _notify();
    }
    final key = '$templateId::$value';
    final cached = _cache[key];
    if (cached != null) {
      _byTemplate[templateId] = cached;
      _status[templateId] = (state: 'ready', value: value);
      return _notify();
    }
    _status[templateId] = (state: 'loading', value: value);
    _notify();
    final result = await fetchOptionBranches(organizationId, templateId, value);
    if (_generation[templateId] != mine || _epoch != epoch) return;
    if (!result.error) _cache[key] = result.branches;
    _byTemplate[templateId] = result.error ? [] : result.branches;
    _status[templateId] = (state: result.error ? 'error' : 'ready', value: value);
    _notify();
  }

  void reset() {
    _byTemplate.clear();
    _status.clear();
    _generation.clear();
    _epoch++;
    _notify();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// The reconciliation effect of CategoryFormFieldsSection: returns the new branch values,
/// or null when nothing must change (including while any selection is still unresolved).
Map<String, String>? reconcileBranchValues({
  required List<DbRow> fields,
  required Map<String, String> values,
  required Map<String, String> branchValues,
  required OptionBranches? loader,
  required bool allowConditional,
  required bool allowNested,
}) {
  if (fields.isEmpty) return null;
  final selected = [
    for (final f in fields)
      if (f['template']?['field_type'] == 'select' && (values[f['template']['id']] ?? '').isNotEmpty)
        f['template']['id'] as String,
  ];
  if (selected.isEmpty) return null;
  if (allowConditional && loader != null && !selected.every((id) => loader.isResolvedFor(id, values[id]))) return null;
  final next =
      initialBranchValues(allowConditional ? loader?.branches ?? [] : [], values, allowNested, branchValues);
  return mapEquals(next, branchValues) ? null : next;
}

// ---------------------------------------------------------------- payload

List<Map<String, dynamic>> customFieldPayload({
  Map<String, String>? templateValues,
  Map<String, String>? branchValues,
  Set<String>? visibleIds,
}) =>
    [
      for (final e in (templateValues ?? const <String, String>{}).entries)
        if (e.key.isNotEmpty && e.value != '') {'template_id': e.key, 'branch_field_id': null, 'field_value': e.value},
      for (final e in (branchValues ?? const <String, String>{}).entries)
        if (e.key.isNotEmpty && e.value != '' && (visibleIds == null || visibleIds.contains(e.key)))
          {'template_id': null, 'branch_field_id': e.key, 'field_value': e.value},
    ];

Map<String, String> stringMap(Object? v) => v is Map
    ? {
        for (final e in v.entries)
          if (e.value != null) '${e.key}': e.value is num ? jsNumStr(e.value as num) : '${e.value}'
      }
    : {};
