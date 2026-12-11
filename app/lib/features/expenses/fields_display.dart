import 'package:flutter/material.dart';

import '../../core/db.dart';
import '../../core/theme.dart';
import '../../widgets/ui.dart';
import 'common.dart';
import 'web_ui.dart';

// Port of ExpenseFormFieldsDisplay + fetchExpenseFormFieldDisplay.ts.
class _Field {
  _Field(this.id, this.name, this.type, this.value, this.order,
      {this.stableId, this.templateId, this.parentTemplateId, this.parentBranchId});
  final String id;
  final String? stableId, templateId, parentTemplateId, parentBranchId;
  final String name, type, value;
  final int order;

  _Field copy({String? name, String? value}) => _Field(id, name ?? this.name, type, value ?? this.value, order,
      stableId: stableId, templateId: templateId, parentTemplateId: parentTemplateId, parentBranchId: parentBranchId);
}

const _generic = 'Field';
final _uuid =
    RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$', caseSensitive: false);
bool _isGeneric(String n) => n.trim().isEmpty || n.trim() == _generic;
String _norm(String n) => n.trim().toLowerCase();
bool _filled(String v) => v.trim().isNotEmpty;

String _label(Json meta) {
  final name = '${meta['name'] ?? ''}'.trim();
  if (name.isNotEmpty && name != _generic) return name;
  final key = '${meta['field_key'] ?? ''}'.trim();
  return key.isNotEmpty ? humanizeKey(key) : _generic;
}

List<_Field> _sorted(Iterable<_Field> rows) => rows.toList()
  ..sort((a, b) => a.order != b.order ? a.order - b.order : a.name.toLowerCase().compareTo(b.name.toLowerCase()));

int _int(Object? v, int fallback) => v is num ? v.toInt() : fallback;

Future<Map<String, Json>> _meta(String table, List<String> ids, String org, List<String> selects) async {
  final out = <String, Json>{};
  for (final batch in chunks(ids)) {
    var done = false;
    for (final select in selects) {
      for (final useOrg in const [true, false]) {
        try {
          var q = db.from(table).select(select).inFilter('id', batch);
          if (useOrg) q = q.eq('organization_id', org);
          for (final Json r in await q) {
            out[r['id'] as String] = r;
          }
          done = true;
        } catch (_) {}
        if (done) break;
      }
      if (done) break;
    }
  }
  return out;
}

Future<Map<String, Json>> _templates(List<String> ids, String org) async {
  final out = await _meta('expense_form_field_templates', ids, org, const [
    'id, name, field_key, field_type, show_on_review, show_on_detail',
    'id, name, field_key, field_type',
    'id, name, field_type',
    'id, name',
  ]);
  final orders = <String, int>{};
  for (final batch in chunks(ids)) {
    try {
      for (final r in await db
          .from('expense_category_form_fields')
          .select('template_id, display_order')
          .eq('organization_id', org)
          .inFilter('template_id', batch)) {
        final id = r['template_id'] as String;
        final o = _int(r['display_order'], 0);
        if (orders[id] == null || o < orders[id]!) orders[id] = o;
      }
    } catch (_) {}
  }
  for (final e in orders.entries) {
    if (out[e.key] != null) out[e.key] = {...out[e.key]!, 'display_order': e.value};
  }
  return out;
}

Future<List<Json>> _values(String expenseId, String org) async {
  for (final select in const ['id, template_id, branch_field_id, field_value', 'id, template_id, field_value']) {
    var orgError = false;
    try {
      final List<Json> rows = await db
          .from('expense_form_field_values')
          .select(select)
          .eq('expense_id', expenseId)
          .eq('organization_id', org);
      if (rows.isNotEmpty) return rows;
    } catch (_) {
      orgError = true;
    }
    try {
      final List<Json> rows = await db.from('expense_form_field_values').select(select).eq('expense_id', expenseId);
      if (rows.isNotEmpty) return rows;
      if (!orgError) return [];
    } catch (e) {
      debugPrint('field values: $e');
    }
  }
  return [];
}

Future<List<_Field>> _rpc(String expenseId, String org) async {
  for (final ctx in const ['all', 'review', 'detail']) {
    try {
      final data = await db.rpc('get_expense_form_field_display',
          params: {'p_organization_id': org, 'p_expense_id': expenseId, 'p_context': ctx});
      if (data is List && data.isNotEmpty) {
        return [
          for (final r in data)
            _Field(
              '${r['id']}',
              '${r['name'] ?? ''}'.trim().isEmpty ? _generic : '${r['name']}'.trim(),
              '${r['field_type'] ?? ''}'.isEmpty ? 'text' : '${r['field_type']}',
              '${r['field_value'] ?? ''}',
              _int(r['display_order'], 0),
            )
        ];
      }
    } catch (e) {
      debugPrint('get_expense_form_field_display: $e');
    }
  }
  return [];
}

List<_Field> _applyMap(List<_Field> rows, Map<String, String> map) {
  final byName = <String, MapEntry<String, String>>{};
  for (final e in map.entries) {
    if (_filled(e.value)) byName[_norm(e.key)] = MapEntry(e.key, e.value.trim());
  }
  if (byName.isEmpty) return rows;
  final seen = <String>{};
  final merged = <_Field>[];
  for (final row in rows) {
    final key = _norm(row.name);
    seen.add(key);
    final mapped = byName[key];
    merged.add(mapped != null && !_filled(row.value) ? row.copy(value: mapped.value) : row);
  }
  for (final e in byName.entries) {
    if (seen.contains(e.key)) continue;
    merged.add(_Field('map:${e.value.key}', e.value.key, 'text', e.value.value, 9000 + merged.length));
  }
  return _sorted(merged);
}

List<_Field> _mergeByName(List<_Field> rows) {
  final byKey = <String, _Field>{};
  for (final row in rows) {
    final key = row.stableId ?? _norm(row.name);
    if (key.isEmpty) continue;
    final prev = byKey[key];
    if (prev == null) {
      byKey[key] = row;
      continue;
    }
    byKey[key] = _Field(
      prev.id.startsWith('category:') || prev.id.startsWith('prefetch:') ? row.id : prev.id,
      !_isGeneric(row.name) ? row.name : (!_isGeneric(prev.name) ? prev.name : row.name),
      row.type,
      _filled(row.value) ? row.value : prev.value,
      prev.order < row.order ? prev.order : row.order,
      stableId: row.stableId ?? prev.stableId,
    );
  }
  return _sorted(byKey.values);
}

/// `client` wins over `base` for rows with the same value id.
List<_Field> _merge(List<_Field> client, List<_Field> base) {
  final merged = <String, _Field>{for (final r in base) r.id: r};
  for (final row in client) {
    final prev = merged[row.id];
    merged[row.id] = prev == null
        ? row
        : _Field(
            row.id,
            !_isGeneric(row.name) ? row.name : (!_isGeneric(prev.name) ? prev.name : row.name),
            row.type,
            row.value.isNotEmpty ? row.value : prev.value,
            row.order,
            stableId: row.stableId ?? prev.stableId,
            templateId: row.templateId ?? prev.templateId,
            parentTemplateId: row.parentTemplateId ?? prev.parentTemplateId,
            parentBranchId: row.parentBranchId ?? prev.parentBranchId,
          );
  }
  return _sorted(merged.values);
}

Future<List<_Field>> _categoryRows(String expenseId, String org, List<Json> values, Map<String, Json> branches,
    Map<String, String> fieldMap, Map<String, Json> templates) async {
  var expense = await db.from('expenses').select('category').eq('id', expenseId).eq('organization_id', org).maybeSingle();
  expense ??= await db.from('expenses').select('category').eq('id', expenseId).maybeSingle();
  final category = '${expense?['category'] ?? ''}'.trim();
  if (category.isEmpty) return [];
  List<Json> assignments;
  try {
    final c = await db
        .from('expense_categories')
        .select('id')
        .eq('organization_id', org)
        .ilike('name', category)
        .maybeSingle();
    if (c == null) return [];
    assignments = await db
        .from('expense_category_form_fields')
        .select('template_id, display_order')
        .eq('organization_id', org)
        .eq('category_id', c['id'] as String)
        .order('display_order', ascending: true);
  } catch (_) {
    return [];
  }
  if (assignments.isEmpty) return [];
  final ids = [for (final a in assignments) a['template_id'] as String];
  final all = {
    ...templates,
    ...await _templates([
      for (final i in ids)
        if (!templates.containsKey(i)) i
    ], org)
  };
  final byTemplate = {
    for (final v in values)
      if (v['template_id'] != null) v['template_id'] as String: v
  };
  final rows = <_Field>[];
  for (final a in assignments) {
    final id = a['template_id'] as String;
    final tpl = all[id];
    final saved = byTemplate[id];
    rows.add(_Field('${saved?['id'] ?? 'category:$id'}', tpl == null ? _generic : _label(tpl),
        '${tpl?['field_type'] ?? 'text'}', '${saved?['field_value'] ?? ''}', _int(a['display_order'], 0)));
  }
  for (final v in values) {
    if (v['branch_field_id'] != null) {
      final b = branches[v['branch_field_id']];
      rows.add(_Field('${v['id']}', b == null ? _generic : _label(b), '${b?['field_type'] ?? 'text'}',
          '${v['field_value'] ?? ''}', _int(b?['display_order'], 1000)));
    } else if (v['template_id'] != null && !ids.contains(v['template_id'])) {
      final tpl = all[v['template_id']];
      rows.add(_Field('${v['id']}', tpl == null ? _generic : _label(tpl), '${tpl?['field_type'] ?? 'text'}',
          '${v['field_value'] ?? ''}', _int(tpl?['display_order'], 500)));
    }
  }
  return [
    for (final r in _applyMap(_sorted(rows), fieldMap))
      if (_filled(r.value)) r
  ];
}

Future<List<_Field>> _fetch(String expenseId, String orgHint, String context, Map<String, String>? prefetched) async {
  var own = await db
      .from('expenses')
      .select('organization_id')
      .eq('id', expenseId)
      .eq('organization_id', orgHint)
      .maybeSingle();
  own ??= await db.from('expenses').select('organization_id').eq('id', expenseId).maybeSingle();
  final org = '${own?['organization_id'] ?? orgHint}';
  if (org.isEmpty) return [];

  final valuesFuture = _values(expenseId, org);
  final rpcFuture = _rpc(expenseId, org);
  final values = await valuesFuture;
  final rpcRows = await rpcFuture;
  List<String> ids(String column) => {
        for (final v in values)
          if (v[column] != null) v[column] as String
      }.toList();
  final templates = await _templates(ids('template_id'), org);
  final branches = await _meta('expense_form_field_option_branches', ids('branch_field_id'), org, const [
    'id, name, field_key, field_type, display_order, parent_template_id, parent_branch_id',
    'id, name, field_key, field_type, display_order',
    'id, name, field_type, display_order',
    'id, name, field_type',
    'id, name',
  ]);

  final fieldMap = <String, String>{};
  for (final v in values) {
    final value = '${v['field_value'] ?? ''}'.trim();
    if (value.isEmpty) continue;
    final meta = templates[v['template_id']] ?? branches[v['branch_field_id']];
    if (meta != null) fieldMap[_label(meta)] = value;
  }
  prefetched?.forEach((name, value) {
    if (!_uuid.hasMatch(name.trim()) && _filled(value)) fieldMap[name] = value.trim();
  });
  var i = 0;
  final prefetchRows = [
    for (final e in fieldMap.entries)
      if (!_uuid.hasMatch(e.key.trim())) _Field('prefetch:${e.key}', e.key, 'text', e.value, i++)
  ];

  final client = <_Field>[];
  for (final v in values) {
    final id = '${v['id']}';
    final value = '${v['field_value'] ?? ''}';
    final tid = v['template_id'] as String?;
    final bid = v['branch_field_id'] as String?;
    if (tid != null) {
      final tpl = templates[tid];
      if (context == 'review' && tpl?['show_on_review'] == false) continue;
      if (context == 'detail' && tpl?['show_on_detail'] == false) continue;
      client.add(_Field(id, tpl == null ? _generic : _label(tpl), '${tpl?['field_type'] ?? 'text'}', value,
          _int(tpl?['display_order'], 0),
          stableId: 'template:$tid', templateId: tid));
    } else if (bid != null) {
      final b = branches[bid];
      client.add(_Field(id, b == null ? _generic : _label(b), '${b?['field_type'] ?? 'text'}', value,
          _int(b?['display_order'], 1000),
          stableId: 'branch:$bid',
          parentTemplateId: b?['parent_template_id'] as String?,
          parentBranchId: b?['parent_branch_id'] as String?));
    } else {
      client.add(_Field(id, _generic, 'text', value, 9999, stableId: 'legacy:$id'));
    }
  }

  _Field enrich(_Field row) {
    if (!_isGeneric(row.name)) return row;
    final raw = values.where((v) => '${v['id']}' == row.id).firstOrNull;
    final meta = raw == null ? null : templates[raw['template_id']] ?? branches[raw['branch_field_id']];
    return meta == null || _isGeneric(_label(meta)) ? row : row.copy(name: _label(meta));
  }

  var result = _merge(client.map(enrich).toList(), rpcRows.map(enrich).toList());
  final existing = {for (final r in result) _norm(r.name)};
  final fresh = [
    for (final r in prefetchRows)
      if (!existing.contains(_norm(r.name))) r
  ];
  if (fresh.isNotEmpty) result = _merge(result, fresh);
  result = _mergeByName(_applyMap(result, fieldMap));
  if (!result.any((r) => _filled(r.value))) {
    final categoryRows = await _categoryRows(expenseId, org, values, branches, fieldMap, templates);
    result = _applyMap(_mergeByName(_merge(result, categoryRows)), fieldMap);
  }
  return [
    for (final r in _mergeByName(result))
      if (_filled(r.value)) r
  ];
}

class ExpenseFieldsDisplay extends StatefulWidget {
  const ExpenseFieldsDisplay(
      {super.key, required this.expenseId, required this.organizationId, required this.detail, this.prefetched});
  final String expenseId, organizationId;

  /// Detail page (card) or batch review (inline).
  final bool detail;
  final Map<String, String>? prefetched;

  @override
  State<ExpenseFieldsDisplay> createState() => _ExpenseFieldsDisplayState();
}

class _ExpenseFieldsDisplayState extends State<ExpenseFieldsDisplay> {
  late Future<List<_Field>> _future = _load();

  Future<List<_Field>> _load() async {
    await loadAdminStrings();
    return _fetch(widget.expenseId, widget.organizationId, widget.detail ? 'detail' : 'review', widget.prefetched);
  }

  Widget _line(_Field r, {bool indent = false}) {
    final size = widget.detail ? 16.0 : 14.0;
    return Padding(
      padding: EdgeInsets.only(left: indent ? 16 : 0, top: 4, bottom: 4),
      child: Text.rich(TextSpan(children: [
        TextSpan(
            text: '${r.name}: ',
            style: TextStyle(fontSize: size - 2, color: AppColors.mutedForeground, fontWeight: FontWeight.w500)),
        TextSpan(
          text: r.type == 'checkbox'
              ? t('expenses:fieldDisplay.${r.value == 'true' ? 'checkboxYes' : 'checkboxNo'}')
              : (r.value.isEmpty ? '—' : r.value),
          style: TextStyle(fontSize: size, fontWeight: indent ? FontWeight.w400 : FontWeight.w500),
        ),
      ])),
    );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<_Field>>(
        future: _future,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return LoadingView(label: t('expenses:fieldDisplay.loading'));
          }
          if (snap.hasError) {
            return ErrorState(t('expenses:fieldDisplay.loadFailed'),
                onRetry: () => setState(() {
                      _future = _load();
                    }));
          }
          final rows = snap.data!;
          if (rows.isEmpty) return const SizedBox.shrink();
          bool isChild(_Field r) => (r.stableId?.startsWith('branch:') ?? false) && r.parentTemplateId != null;
          final lines = <Widget>[];
          for (final r in rows.where((r) => !isChild(r))) {
            lines.add(_line(r));
            if (r.templateId != null && (r.stableId?.startsWith('template:') ?? false)) {
              final children = rows.where((c) => isChild(c) && c.parentTemplateId == r.templateId).toList()
                ..sort((a, b) {
                  final depth = (a.parentBranchId != null ? 1 : 0) - (b.parentBranchId != null ? 1 : 0);
                  if (depth != 0) return depth;
                  return a.order != b.order ? a.order - b.order : a.name.compareTo(b.name);
                });
              lines.addAll(children.map((c) => _line(c, indent: true)));
            }
          }
          final body = Column(crossAxisAlignment: CrossAxisAlignment.start, children: lines);
          if (!widget.detail) {
            return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(adminT('review.additionalInformation', 'Additional Information'),
                  style: const TextStyle(fontWeight: FontWeight.w600)),
              body,
            ]);
          }
          return WebCard(
            title: t('expenses:fieldDisplay.sectionTitle'),
            description: 'Category-specific form field data',
            child: body,
          );
        },
      );
}
