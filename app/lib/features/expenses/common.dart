import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/db.dart';
import '../../core/theme.dart';
import '../../widgets/ui.dart';
import 'web_ui.dart';

typedef Json = Map<String, dynamic>;

// src/lib/expenseEditRules.ts
bool canOwnerEdit(Object? s) => s == 'submitted' || s == 'rejected' || s == 'draft';
bool canOwnerTrash(Object? s) => s == 'draft';
bool canOwnerWithdraw(Object? s) => s == 'submitted';

String dateTimeAt(Object? v) {
  final d = parseDate(v);
  return d == null ? '—' : formatDate(d, "MMM d, yyyy 'at' h:mm a");
}

List<List<T>> chunks<T>(List<T> list, [int size = 100]) => [
      for (var i = 0; i < list.length; i += size)
        list.sublist(i, i + size > list.length ? list.length : i + size)
    ];

/// The website's StatusBadge (expenses namespace) with the "Reviewer adjusted" pill.
class ExpenseBadge extends StatelessWidget {
  const ExpenseBadge(this.status, {super.key, this.corrected = false, this.owner = true});
  final String status;
  final bool corrected;
  final bool owner;

  static const _labels = {
    'submitted': 'submitted',
    'level_1_verified': 'level1Verified',
    'level_2_verified': 'level2Verified',
    'verified': 'verified',
    'approved': 'approved',
    'rejected': 'rejected',
    'edited': 'edited',
  };

  @override
  Widget build(BuildContext context) {
    final key = owner && status == 'edited' ? 'submitted' : status;
    final label = _labels[key];
    // StatusBadge.tsx: background, text, border.
    final (bg, fg, edge) = switch (key) {
      'submitted' => (AppColors.primary, Colors.white, AppColors.primary),
      'level_1_verified' => (Tw.sky100, Tw.sky900, Tw.sky200),
      'level_2_verified' => (Tw.indigo100, Tw.indigo900, Tw.indigo200),
      'verified' || 'approved' => (Tw.green100, Tw.green800, Tw.green200),
      'rejected' => (Tw.red100, Tw.red800, Tw.red200),
      'edited' => (Tw.amber50, Tw.amber900, Tw.amber200),
      _ => (AppColors.secondary, AppColors.foreground, AppColors.secondary),
    };
    final text = label == null
        ? status
        : !owner && key == 'edited'
            ? 'Adjusted'
            : t('expenses:status.$label');
    return Wrap(spacing: 6, runSpacing: 4, children: [
      WebBadge(text, background: bg, foreground: fg, border: edge),
      if (corrected && const {'approved', 'verified', 'paid'}.contains(status.toLowerCase()))
        WebBadge('Reviewer adjusted', background: Tw.amber50, foreground: Tw.amber900, border: Tw.amber200),
    ]);
  }
}

class Pill extends StatelessWidget {
  const Pill(this.label, this.color, {super.key, this.icon});
  final String label;
  final Color color;
  final IconData? icon;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(99),
          border: Border.all(color: color.withValues(alpha: 0.35)),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (icon != null)
            Padding(padding: const EdgeInsets.only(right: 4), child: Icon(icon, size: 13, color: color)),
          Flexible(
            child: Text(label, style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w600)),
          ),
        ]),
      );
}

/// Small grey caption above a value.
class Field extends StatelessWidget {
  const Field(this.label, this.value, {super.key, this.big = false});
  final String label;
  final String value;
  final bool big;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: TextStyle(fontSize: 13, color: AppColors.mutedForeground)),
          Text(value, style: TextStyle(fontWeight: big ? FontWeight.w700 : FontWeight.w500, fontSize: big ? 22 : 14)),
        ]),
      );
}

Set<String> _expenseIds(Object? data) {
  final out = <String>{};
  if (data is! List) return out;
  for (final row in data) {
    if (row is String) {
      out.add(row);
    } else if (row is Map && row['expense_id'] != null) {
      out.add('${row['expense_id']}');
    }
  }
  return out;
}

Future<Set<String>> fetchResubmittedIds(List<String> ids, String? org) async {
  final out = <String>{};
  for (final c in chunks(ids, 200)) {
    try {
      out.addAll(_expenseIds(await db.rpc('get_resubmitted_expense_ids', params: {'p_expense_ids': c})));
    } catch (e) {
      debugPrint('get_resubmitted_expense_ids: $e');
    }
  }
  if (out.isNotEmpty) return out;
  for (final c in chunks(ids)) {
    try {
      var q = db.from('audit_logs').select('expense_id').inFilter('expense_id', c).eq('action', 'expense_resubmitted');
      if (org != null) q = q.eq('organization_id', org);
      out.addAll(_expenseIds(await q));
    } catch (e) {
      debugPrint('fetchResubmittedExpenseIds fallback: $e');
    }
  }
  return out;
}

Future<Set<String>> fetchCorrectedIds(List<String> ids, String? org) async {
  final out = <String>{};
  for (final c in chunks(ids, 200)) {
    try {
      out.addAll(_expenseIds(await db.rpc('get_reviewer_corrected_expense_ids',
          params: {'p_expense_ids': c, 'p_organization_id': org})));
    } catch (e) {
      debugPrint('get_reviewer_corrected_expense_ids: $e');
    }
  }
  if (out.isNotEmpty) return out;
  for (final c in chunks(ids)) {
    try {
      var q = db.from('expense_correction_logs').select('expense_id').inFilter('expense_id', c);
      if (org != null) q = q.eq('organization_id', org);
      out.addAll(_expenseIds(await q));
    } catch (e) {
      debugPrint('correction logs fallback: $e');
    }
  }
  return out;
}

String humanizeKey(String key) => key
    .trim()
    .replaceAll(RegExp(r'[_-]+'), ' ')
    .replaceAll(RegExp(r'\s+'), ' ')
    .replaceAllMapped(RegExp(r'\b\w'), (m) => m[0]!.toUpperCase());

/// fetchExpenseCustomFieldsMap: expense id -> {field name: value}.
Future<Map<String, Map<String, String>>> fetchCustomFieldsMap(String org, List<String> expenseIds) async {
  final result = <String, Map<String, String>>{};
  if (expenseIds.isEmpty) return result;
  final values = <Json>[];
  for (final group in chunks(chunks(expenseIds, 25), 3)) {
    final pages = await Future.wait(group.map((batch) async {
      try {
        return List<Json>.from(await db
            .from('expense_form_field_values')
            .select('expense_id, field_value, template_id, branch_field_id')
            .inFilter('expense_id', batch)
            .eq('organization_id', org));
      } catch (e) {
        debugPrint('custom field values: $e');
        return <Json>[];
      }
    }));
    for (final p in pages) {
      values.addAll(p);
    }
  }
  if (values.isEmpty) return result;

  Future<Map<String, String>> labels(String table, String column) async {
    final ids = {
      for (final r in values)
        if (r[column] != null) r[column] as String
    }.toList();
    final out = <String, String>{};
    for (final batch in chunks(ids)) {
      for (final useOrg in const [true, false]) {
        try {
          var q = db.from(table).select('id, name, field_key').inFilter('id', batch);
          if (useOrg) q = q.eq('organization_id', org);
          final rows = await q;
          if (rows.isEmpty) continue;
          for (final r in rows) {
            final name = '${r['name'] ?? ''}'.trim();
            out[r['id'] as String] = name.isNotEmpty ? name : humanizeKey('${r['field_key'] ?? ''}');
          }
          break;
        } catch (e) {
          debugPrint('$table: $e');
        }
      }
    }
    return out;
  }

  final templates = await labels('expense_form_field_templates', 'template_id');
  final branches = await labels('expense_form_field_option_branches', 'branch_field_id');
  for (final r in values) {
    final value = '${r['field_value'] ?? ''}'.trim();
    if (value.isEmpty) continue;
    var name = templates[r['template_id']] ?? '';
    if (name.isEmpty) name = branches[r['branch_field_id']] ?? '';
    if (name.isEmpty && (r['template_id'] != null || r['branch_field_id'] != null)) name = 'Custom field';
    if (name.isEmpty) continue;
    (result[r['expense_id'] as String] ??= {})[name] = value;
  }
  return result;
}

Future<Map<String, String>> fetchProfileNames(Iterable<String> userIds) async {
  final out = <String, String>{};
  for (final batch in chunks(userIds.toSet().toList())) {
    try {
      for (final r in await db.from('profiles').select('user_id, name').inFilter('user_id', batch)) {
        final name = '${r['name'] ?? ''}'.trim();
        out['${r['user_id']}'.toLowerCase()] = name.isEmpty ? 'Unknown user' : name;
      }
    } catch (e) {
      debugPrint('fetchProfileNames: $e');
    }
  }
  return out;
}

/// `admin` is not among the namespaces the app preloads, so its keys are read here.
final _admin = <String, Json>{};

Future<void> loadAdminStrings() async {
  for (final l in {I18n.instance.lang, 'en'}) {
    try {
      _admin[l] ??= jsonDecode(await rootBundle.loadString('assets/locales/$l/admin.json')) as Json;
    } catch (e) {
      debugPrint('admin strings: $e');
    }
  }
}

String adminT(String path, String fallback) {
  for (final l in [I18n.instance.lang, 'en']) {
    dynamic cur = _admin[l];
    for (final p in path.split('.')) {
      cur = cur is Map ? cur[p] : null;
    }
    if (cur is String && cur.isNotEmpty) return cur;
  }
  return fallback;
}
