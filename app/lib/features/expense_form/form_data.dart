// The organisation configuration both expense forms read.
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;

import '../../core/db.dart';
import '../../core/i18n.dart';
import '../../core/format.dart';
import 'field_config.dart';
import 'util.dart';

class FormConfig {
  List<String> categories = [];
  Map<String, BaseFieldConfig> fields = defaultBaseFields();
  num threshold = 50;
  String batchAttachmentMode = 'per_line';
  bool dateLocking = false;
  bool locksLoading = false;
  bool locksError = false;
  List<Map<String, dynamic>> locks = [];

  Future<void> loadLocks(String org) async {
    locksLoading = true;
    locksError = false;
    try {
      locks = await db
          .from('organization_expense_date_locks')
          .select('id, organization_id, date_from, date_to, reason, is_active, created_by, created_at, updated_at')
          .eq('organization_id', org)
          .order('date_from', ascending: false);
    } catch (e) {
      debugPrint('date locks: $e');
      locksError = true;
    }
    locksLoading = false;
  }

  /// The reason [date] is closed for submission, or null.
  String? lockMessage(DateTime date) {
    if (!dateLocking) return null;
    final day = ymd(date);
    for (final l in locks) {
      if (l['is_active'] != true) continue;
      if (day.compareTo('${l['date_from']}') >= 0 && day.compareTo('${l['date_to']}') <= 0) {
        final reason = l['reason'] as String? ?? '';
        return reason.isNotEmpty
            ? t('expenses:dateLock.closedWithReason', {'reason': reason})
            : '${t('expenses:dateLock.closed')} ${t('expenses:dateLock.adminBlocked')}';
      }
    }
    return null;
  }
}

Future<List<String>> _categories(String org) async {
  Future<List<Map<String, dynamic>>> read(String column) => db
      .from('expense_categories')
      .select('name, $column')
      .eq('organization_id', org)
      .eq(column, true)
      .order('name');
  try {
    List<Map<String, dynamic>> rows;
    try {
      rows = await read('active');
    } on PostgrestException catch (e) {
      if (e.code != '42703') rethrow;
      rows = await read('is_active');
    }
    return [for (final r in rows) '${r['name']}'];
  } catch (e) {
    debugPrint('categories: $e');
    return [];
  }
}

Future<FormConfig> loadFormConfig(String org) async {
  final config = FormConfig()..dateLocking = flag('expense_date_locking');
  if (org.isEmpty) return config;
  await Future.wait([
    () async {
      config.categories = await _categories(org);
    }(),
    () async {
      final rows = await soft(db.from('organization_expense_form_fields').select('*').eq('organization_id', org));
      if (rows != null) config.fields = resolveBaseFields(rows);
    }(),
    () async {
      final s = await soft(db
          .from('organization_settings')
          .select(
              'organization_id, approval_hierarchy_role_labels, allow_cashier_expense_submission, require_immediate_supervisor, engineer_approval_limit, attachment_required_above_amount, batch_expense_attachment_mode')
          .eq('organization_id', org)
          .maybeSingle());
      var value = s?['attachment_required_above_amount'];
      if (s == null) {
        final legacy = await soft(db
            .from('settings')
            .select('value')
            .eq('key', 'attachment_required_above_amount')
            .eq('organization_id', org)
            .maybeSingle());
        value = legacy?['value'];
      }
      config.threshold = num.tryParse('${value ?? ''}') ?? 50;
      if (s?['batch_expense_attachment_mode'] == 'shared') config.batchAttachmentMode = 'shared';
    }(),
    if (config.dateLocking) config.loadLocks(org),
  ]);
  return config;
}
