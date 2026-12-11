// Port of the employee submission paths of src/services/ExpenseService.ts.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/db.dart';
import '../../core/session.dart' show DbRow;
import 'approval_hierarchy.dart';
import 'field_config.dart';
import 'notifications.dart';
import 'receipts.dart';
import 'tracking.dart';
import 'util.dart';

bool isDateLockDbError(Object? e) =>
    e is PostgrestException && (e.code == 'PW010' || e.details == 'EXPENSE_DATE_LOCKED');

class DateLockedError extends AppError {
  DateLockedError()
      : super('This expense date is closed for submission. An organization admin has locked this date range.');
}

/// Server-side required-field refusal, thrown before anything is created.
class PreflightError extends AppError {
  PreflightError(List<String> labels, [int? line])
      : super(line == null
            ? 'Required fields are missing: ${labels.toSet().join(', ')}. Nothing was submitted.'
            : 'Line ${line + 1} is missing required fields: ${labels.toSet().join(', ')}. Nothing was submitted.');
}

class ResolvedExpense {
  ResolvedExpense(this.expenseId, this.status, this.created, this.replay, this.inRecycleBin, this.transactionNumber);
  final String expenseId, status;
  final bool created, replay, inRecycleBin;
  final String? transactionNumber;
}

class BatchLineSubmit {
  BatchLineSubmit({
    required this.title,
    required this.amount,
    required this.category,
    required this.destination,
    required this.purpose,
    required this.tempReceipts,
    required this.formFieldValues,
    required this.branchValues,
    required this.visibleIds,
  });
  final String title, category, destination;
  final String? purpose;
  final num amount;
  final List<String> tempReceipts;
  final Map<String, String>? formFieldValues, branchValues;
  final List<String>? visibleIds;

  List<Map<String, dynamic>> get payload => customFieldPayload(
        templateValues: formFieldValues,
        branchValues: branchValues,
        visibleIds: branchValues == null
            ? null
            : (visibleIds != null && visibleIds!.isNotEmpty ? visibleIds! : branchValues!.keys).toSet(),
      );
}

class BatchLineResult {
  BatchLineResult(this.index, this.ok, {this.expenseId, this.transactionNumber, this.error});
  final int index;
  final bool ok;
  final String? expenseId, transactionNumber, error;
}

Future<String?> _userOrganizationId(String userId) async {
  final m = await soft(db
      .from('organization_memberships')
      .select('organization_id')
      .eq('user_id', userId)
      .eq('is_active', true)
      .maybeSingle());
  return m?['organization_id'] as String?;
}

/// First matching profile row; throws on a failed read.
Future<DbRow?> _firstProfile(String userId, String columns) async {
  final data = await db.from('profiles').select(columns).eq('user_id', userId).limit(1);
  return data.isEmpty ? null : data.first;
}

Future<String> _displayName(String userId) async {
  final p = await soft(_firstProfile(userId, 'name'));
  final name = (p?['name'] as String?)?.trim() ?? '';
  return name.isEmpty ? 'Unknown user' : name;
}

Future<bool> _hasRole(String userId, String org, String role) async {
  if (userId.trim().isEmpty) return false;
  final r = await soft(db
      .from('organization_memberships')
      .select('role')
      .eq('user_id', userId)
      .eq('organization_id', org)
      .eq('role', role)
      .eq('is_active', true)
      .maybeSingle());
  return r != null;
}

Future<String?> _membershipRole(String org, String userId) async {
  final r = await soft(db
      .from('organization_memberships')
      .select('role')
      .eq('organization_id', org)
      .eq('user_id', userId)
      .eq('is_active', true)
      .maybeSingle());
  return r?['role'] as String?;
}

Future<List<String>> _adminIds(String org) async {
  final r = await soft(db
      .from('organization_memberships')
      .select('user_id')
      .eq('organization_id', org)
      .eq('role', 'admin')
      .eq('is_active', true));
  return [for (final m in r ?? const <DbRow>[]) m['user_id'] as String];
}

Future<void> logAction(String expenseId, String userId, String org, String action, [String? comment]) async {
  final payload = <String, dynamic>{'expense_id': expenseId, 'user_id': userId, 'action': action, 'comment': ?comment};
  try {
    await db.from('audit_logs').insert({...payload, 'organization_id': org});
  } on PostgrestException catch (e) {
    debugPrint('audit_logs: ${e.message}');
  } catch (_) {
    await soft(db.from('audit_logs').insert(payload));
  }
}

Future<bool> _featureEnabled(String org, String key) async {
  final r = await soft(db
      .from('organization_features')
      .select('enabled')
      .eq('organization_id', org)
      .eq('feature_key', key)
      .maybeSingle());
  return r?['enabled'] == true;
}

Future<({HierarchyFlags flags, Team? team, String? fallbackAdmin})> _hierarchyContext(
    String org, String userId) async {
  final rows = await soft(db
      .from('organization_features')
      .select('feature_key, enabled')
      .eq('organization_id', org)
      .inFilter('feature_key', ['approval_hierarchy', 'hierarchy_team_leader', 'hierarchy_executive']));
  final map = {for (final r in rows ?? const <DbRow>[]) r['feature_key']: r['enabled'] == true};
  final teams = await _featureEnabled(org, 'teams_enabled');
  final master = map['approval_hierarchy'] == true;
  final flags = HierarchyFlags(
      master, master && map['hierarchy_team_leader'] == true, master && map['hierarchy_executive'] == true);

  Team? team;
  if (master && teams) {
    final membership = await soft(
        db.from('team_members').select('team_id').eq('organization_id', org).eq('user_id', userId).maybeSingle());
    final teamId = membership?['team_id'] as String?;
    if (teamId != null) {
      final r = await soft(db
          .from('teams')
          .select('id, name, routing_mode, team_leader_user_id, executive_user_id, manager_user_id')
          .eq('id', teamId)
          .eq('organization_id', org)
          .maybeSingle());
      if (r != null) team = Team(r);
    }
  }
  String? admin;
  if (master) {
    final r = await soft(db
        .from('organization_memberships')
        .select('user_id')
        .eq('organization_id', org)
        .eq('role', 'admin')
        .eq('is_active', true)
        .limit(1)
        .maybeSingle());
    admin = r?['user_id'] as String?;
  }
  return (flags: flags, team: team, fallbackAdmin: admin);
}

Future<bool> isDateLockedOnServer(String org, String date) async {
  try {
    return await db.rpc('is_expense_date_locked_v1', params: {'p_organization_id': org, 'p_expense_date': date}) ==
        true;
  } catch (e) {
    debugPrint('isDateLockedOnServer failed: $e');
    return false;
  }
}

/// The server maps the logical submission id (or batch id + line) to exactly one expense row.
Future<ResolvedExpense> resolveOrCreateExpense(
  String org, {
  String? clientSubmissionId,
  String? clientBatchId,
  int? lineIndex,
  String? batchId,
  required Map<String, dynamic> fields,
  bool dateLocking = false,
}) async {
  final isLine = clientBatchId != null;
  if (dateLocking && !isLine && await isDateLockedOnServer(org, fields['trip_start'] as String)) {
    throw DateLockedError();
  }
  final r = await db.rpc('resolve_or_create_expense_v1', params: {
    'p_organization_id': org,
    'p_client_submission_id': isLine ? null : clientSubmissionId,
    'p_fields': fields,
    'p_client_batch_id': clientBatchId,
    'p_line_index': isLine ? lineIndex : null,
    'p_batch_id': isLine ? batchId : null,
  }) as Map;
  return ResolvedExpense('${r['expense_id']}', '${r['status']}', r['created'] == true, r['idempotent_replay'] == true,
      r['in_recycle_bin'] == true, r['transaction_number'] as String?);
}

Future<void> claimClientSubmissionId(String expenseId, String id) async {
  await soft(db.rpc('claim_client_submission_id_v1', params: {'p_expense_id': expenseId, 'p_client_submission_id': id}));
}

/// Labels of the user-fixable problems; empty when accepted or when the check is unavailable.
Future<List<String>> preflight(String org, String category, List<Map<String, dynamic>> values) async {
  try {
    final data = await db.rpc('preflight_expense_submission_v1', params: {
      'p_organization_id': org,
      'p_category': category,
      'p_values': [
        for (final v in values)
          {'template_id': v['template_id'], 'branch_field_id': v['branch_field_id'], 'value': v['field_value']},
      ],
    });
    final issues = (data is Map ? data['issues'] as List? : null) ?? const [];
    return [
      for (final i in issues)
        if (i['severity'] == 'user_fixable') '${i['label']}'
    ];
  } catch (e) {
    debugPrint('preflight unavailable: $e');
    return [];
  }
}

bool canOwnerEdit(String? status) => status == 'submitted' || status == 'rejected' || status == 'draft';

Future<bool> _canUserEdit(String expenseId, String userId, String org) async {
  if (await _hasRole(userId, org, 'admin')) return true;
  final e = await soft(db
      .from('expenses')
      .select('user_id, status, organization_id')
      .eq('id', expenseId)
      .eq('organization_id', org)
      .maybeSingle());
  return e != null && e['user_id'] == userId && canOwnerEdit(e['status'] as String?);
}

const _draftColumns = ['title', 'destination', 'trip_start', 'trip_end', 'purpose', 'category', 'total_amount'];

/// [data] holds the draft columns, with the amount already under `total_amount`.
Future<void> updateExpense(String expenseId, String userId, Map<String, dynamic> data) async {
  final org = await _userOrganizationId(userId);
  if (org == null) throw AppError('User is not associated with an organization');
  if (!await _canUserEdit(expenseId, userId, org)) {
    throw AppError("You don't have permission to edit this expense");
  }

  final current = await db.from('expenses').select('*').eq('id', expenseId).eq('organization_id', org).maybeSingle();
  if (current == null) throw AppError("Expense not found or you don't have access");
  final status = current['status'];
  if (status == 'approved' || status == 'paid') throw AppError('Approved expenses cannot be edited.');
  if (!const ['submitted', 'rejected', 'verified', 'draft', 'under_review'].contains(status)) {
    throw AppError('This expense cannot be edited in its current status.');
  }

  final update = <String, dynamic>{...data, 'updated_at': DateTime.now().toUtc().toIso8601String()};
  final Object? updated;
  if (status == 'draft') {
    updated = await db.rpc('update_own_draft_expense_v1', params: {
      'p_expense_id': expenseId,
      'p_fields': {
        for (final k in _draftColumns)
          if (update.containsKey(k)) k: update[k]
      },
    });
  } else {
    updated = await db.from('expenses').update(update).eq('id', expenseId).eq('organization_id', org).select().maybeSingle();
  }
  if (updated == null) throw AppError('Failed to update expense (no row returned)');

  if (current['batch_id'] != null) await _syncBatch(current['batch_id'] as String, org);
  await logAction(expenseId, userId, org, 'expense_updated');
}

Future<void> _syncBatch(String batchId, String org) async {
  try {
    final lines = await db.from('expenses').select('total_amount').eq('batch_id', batchId).eq('organization_id', org);
    final total = lines.fold<num>(0, (s, r) => s + (num.tryParse('${r['total_amount'] ?? 0}') ?? 0));
    await db
        .from('expense_batches')
        .update({'line_count': lines.length, 'total_amount': jsNum(total)})
        .eq('id', batchId)
        .eq('organization_id', org);
  } catch (e) {
    debugPrint('syncExpenseBatchAggregates: $e');
  }
}

/// Moves a draft/rejected expense to submitted, with routing, audit row and notifications.
/// Returns the resulting status.
Future<String?> submitExpense(String expenseId, String userId) async {
  final expense = await db.from('expenses').select('*').eq('id', expenseId).maybeSingle();
  if (expense == null) throw AppError("Expense not found or you don't have access");
  final org = expense['organization_id'] as String?;
  if (org == null) throw AppError('Expense is missing organization_id');

  final settings =
      await db.from('organization_settings').select('attachment_required_above_amount').eq('organization_id', org).limit(1);
  final isAdmin = await _hasRole(userId, org, 'admin');
  final isEngineer = await _hasRole(userId, org, 'engineer');

  final rawLimit = settings.isEmpty ? null : settings.first['attachment_required_above_amount'];
  final limit = rawLimit == null ? 50 : num.tryParse('$rawLimit') ?? 50;
  final amount = num.tryParse('${expense['total_amount']}') ?? 0;

  if (amount > limit) {
    final List<DbRow> bills;
    try {
      bills = await db
          .from('attachments')
          .select('id')
          .eq('expense_id', expenseId)
          .eq('organization_id', org)
          .isFilter('deleted_at', null)
          .limit(1);
    } catch (_) {
      throw AppError('Failed to verify attachments. Please try again or contact support.');
    }
    if (bills.isEmpty) {
      throw AppError('Bill photos are required for expenses above ₹${jsNumStr(limit)}. '
          'This expense (₹${jsNumStr(amount)}) exceeds the limit. Please upload at least one photo of your receipt or bill.');
    }
  }

  // The website's admin auto-approval is not part of the employee app.
  if (isAdmin && expense['user_id'] == userId) {
    throw AppError('Admins must submit their own expenses on the website.');
  }

  final status = expense['status'] as String?;
  if (!(isAdmin || (expense['user_id'] == userId && canOwnerEdit(status)))) {
    throw AppError("You don't have permission to submit this expense");
  }
  final resubmission = status == 'rejected';
  if (!const ['submitted', 'rejected', 'draft'].contains(status)) {
    throw AppError('Only draft, submitted, or rejected expenses can be submitted');
  }

  Future<DbRow> apply(Map<String, dynamic> payload, {required bool scopeToOrg}) async {
    DbRow? row;
    try {
      var q = db.from('expenses').update(payload).eq('id', expenseId);
      if (scopeToOrg) q = q.eq('organization_id', org);
      row = await q.select().maybeSingle();
    } catch (e) {
      if (isDateLockDbError(e)) throw DateLockedError();
      rethrow;
    }
    row ??= await db
        .from('expenses')
        .select('id, status, title')
        .eq('id', expenseId)
        .eq('organization_id', org)
        .maybeSingle();
    if (row == null) throw AppError('Failed to submit expense (row not found after update)');
    if (row['status'] != 'submitted') {
      throw AppError(
          'Submission failed: expense status is still "${row['status']}". Please try again or contact support.');
    }
    return row;
  }

  final title = expense['title'] as String? ?? '';
  final action = resubmission ? 'expense_resubmitted' : 'expense_submitted';

  void after(Future<void> Function() task) =>
      unawaited(task().catchError((Object e) => debugPrint('post-submit tasks failed: $e')));

  Future<void> toAdmins(String name, String message) async {
    await logAction(expenseId, userId, org, action, message);
    final admins = await _adminIds(org);
    if (title.isEmpty) return;
    if (admins.isNotEmpty) unawaited(notifyExpenseSubmitted(expenseId, title, name, null, admins));
    unawaited(notifySubmissionProgress(expenseId, title, userId, 'Admin'));
  }

  if (isEngineer) {
    final row = await apply(
        {'status': 'submitted', 'assigned_engineer_id': null, 'updated_at': DateTime.now().toUtc().toIso8601String()},
        scopeToOrg: true);
    after(() async {
      final p = await soft(_firstProfile(userId, 'name'));
      final name = p?['name'] as String? ?? '';
      await toAdmins(
          name.isEmpty ? 'Engineer' : name,
          resubmission
              ? 'Expense resubmitted after rejection by engineer - sent directly to admin'
              : 'Expense submitted by engineer - sent directly to admin');
    });
    return row['status'] as String?;
  }

  final profile = await _firstProfile(userId, 'reporting_engineer_id, name');
  final submitterRole = await _membershipRole(org, userId);
  final ctx = await _hierarchyContext(org, userId);
  final profileName = profile?['name'] as String? ?? '';
  final employeeName = profileName.isEmpty ? 'Employee' : profileName;
  final reporting = profile?['reporting_engineer_id'] as String?;
  final supervisorRole = reporting == null ? null : await _membershipRole(org, reporting);

  Assignment? assignment;
  final Map<String, dynamic> payload;
  if (ctx.flags.approvalHierarchy) {
    final input = HierarchyInput(
      flags: ctx.flags,
      team: ctx.team,
      reportingEngineerId: reporting,
      reportingSupervisorRole: supervisorRole,
      submitterRole: submitterRole,
      fallbackAdminUserId: ctx.fallbackAdmin,
    );
    final a = assignment = resolveInitialAssignment(input);
    payload = {
      'status': 'submitted',
      'approval_tier': a.tier,
      'assigned_reviewer_id': a.reviewerId,
      'assigned_engineer_id': resolveManagingEngineerId(input) ?? a.engineerId,
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    };
  } else {
    payload = {
      'status': 'submitted',
      'assigned_engineer_id': reporting,
      'approval_tier': null,
      'assigned_reviewer_id': reporting,
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    };
  }
  final row = await apply(payload, scopeToOrg: false);

  after(() async {
    final reviewer =
        assignment?.reviewerId ?? (assignment?.tier == 'engineer' ? assignment?.engineerId : null) ?? reporting;
    if (reviewer != null) {
      final name = await _displayName(reviewer);
      final tier = assignment?.tier ?? 'engineer';
      await logAction(
          expenseId,
          userId,
          org,
          action,
          resubmission
              ? 'Expense resubmitted after rejection and assigned to $name ($tier) for review'
              : 'Expense submitted and assigned to $name ($tier) for review');
      if (title.isNotEmpty) {
        unawaited(notifyExpenseSubmitted(expenseId, title, employeeName, reviewer));
        unawaited(notifySubmissionProgress(
            expenseId, title, userId, assignment?.tier?.replaceAll('_', ' ') ?? 'Manager'));
      }
    } else if (ctx.flags.approvalHierarchy && assignment?.tier == 'admin') {
      await toAdmins(
          employeeName,
          resubmission
              ? 'Expense resubmitted after rejection — sent to admin queue'
              : 'Expense submitted — sent to admin queue (hierarchy)');
    } else {
      await toAdmins(
          employeeName,
          resubmission
              ? 'Expense resubmitted after rejection by employee without assigned engineer - sent directly to admin'
              : 'Expense submitted by employee without assigned engineer - sent directly to admin');
    }
  });
  return row['status'] as String?;
}

Future<void> replaceFieldValues(String expenseId, String org, List<Map<String, dynamic>> values) async {
  await db.rpc('replace_expense_form_field_values',
      params: {'p_expense_id': expenseId, 'p_organization_id': org, 'p_values': values});
}

Future<Map<String, String>> loadBranchValues(String expenseId, String org) async {
  final data = await soft(db
      .from('expense_form_field_values')
      .select('branch_field_id, field_value')
      .eq('expense_id', expenseId)
      .eq('organization_id', org)
      .not('branch_field_id', 'is', null));
  return {
    for (final r in data ?? const <DbRow>[])
      if (r['branch_field_id'] != null) r['branch_field_id'] as String: '${r['field_value']}'
  };
}

/// ExpenseService.submitExpenseBatch.
Future<List<BatchLineResult>> submitBatch({
  required String userId,
  required String expenseDate,
  required String sharedDestination,
  required String label,
  required List<BatchLineSubmit> lines,
  required bool sharedReceipts,
  required List<String> sharedTemps,
  required Map<String, ReceiptMeta> meta,
  required String clientBatchId,
}) async {
  final org = await _userOrganizationId(userId);
  if (org == null) throw AppError('User is not associated with an organization');

  var enabled = await _featureEnabled(org, 'allow_batch_expense_entry');
  if (!enabled) {
    enabled = await soft(db.rpc('get_organization_feature_enabled',
            params: {'p_organization_id': org, 'p_feature_key': 'allow_batch_expense_entry'})) ==
        true;
  }
  if (!enabled) throw AppError('Batch expense entry is not enabled for this organization');

  if (await _featureEnabled(org, 'expense_date_locking') && await isDateLockedOnServer(org, expenseDate)) {
    throw DateLockedError();
  }

  final categories = {
    for (final l in lines)
      if (l.category.trim().isNotEmpty) l.category.trim()
  }.toList();

  // Ask the server's validator about every line before anything is created.
  final seen = <String, List<String>>{};
  for (var i = 0; i < lines.length; i++) {
    final l = lines[i];
    final category = l.category.trim().isEmpty ? 'other' : l.category.trim();
    final values = l.payload;
    final issues = seen[jsonEncode([category, values])] ??= await preflight(org, category, values);
    if (issues.isNotEmpty) throw PreflightError(issues, i);
  }

  final Map batch;
  try {
    batch = await db.rpc('resolve_or_create_expense_batch_v1', params: {
      'p_organization_id': org,
      'p_client_batch_id': clientBatchId,
      'p_label': label.trim().isEmpty ? null : label.trim(),
      'p_shared_category': categories.isEmpty ? null : categories.join(', '),
      'p_shared_expense_date': expenseDate,
      'p_total_amount': jsNum(lines.fold<num>(0, (s, l) => s + l.amount)),
    }) as Map;
  } on PostgrestException catch (e) {
    throw AppError(e.message.isEmpty ? 'Failed to create expense batch' : e.message);
  }
  final batchId = batch['batch_id'] as String;

  final results = <BatchLineResult>[];
  String? sharedSource;
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    String? expenseId;
    try {
      final destination = line.destination.trim().isNotEmpty
          ? line.destination.trim()
          : (sharedDestination.trim().isNotEmpty ? sharedDestination.trim() : '—');
      final purpose = line.purpose?.trim() ?? '';
      final resolved = await resolveOrCreateExpense(org,
          clientBatchId: clientBatchId,
          lineIndex: i,
          batchId: batchId,
          fields: {
            'title': line.title.trim(),
            'destination': destination,
            'trip_start': expenseDate,
            'trip_end': expenseDate,
            'purpose': purpose.isEmpty ? null : purpose,
            'category': line.category.trim().isEmpty ? 'other' : line.category.trim(),
            'total_amount': jsNum(line.amount),
          });
      final id = resolved.expenseId;
      expenseId = id;
      if (resolved.inRecycleBin) {
        throw AppError('This line was moved to the Recycle Bin earlier. Restore it or start a new batch.');
      }
      // A line an earlier attempt already submitted is never touched again.
      if (resolved.status != 'draft') {
        results.add(BatchLineResult(i, true, expenseId: id, transactionNumber: resolved.transactionNumber));
        if (sharedReceipts) sharedSource ??= id;
        continue;
      }

      var hasReceipts = false;
      if (resolved.replay) {
        final att = await soft(
            db.from('attachments').select('id').eq('expense_id', id).isFilter('deleted_at', null).limit(1));
        hasReceipts = att != null && att.isNotEmpty;
      }
      if (!hasReceipts) {
        if (!sharedReceipts) {
          await moveBatchTempFiles(id, userId, org, line.tempReceipts, meta);
        } else if (sharedTemps.isNotEmpty) {
          if (sharedSource == null) {
            await moveBatchTempFiles(id, userId, org, sharedTemps, meta);
            sharedSource = id;
          } else {
            await copyAttachments(sharedSource, id, userId, org);
          }
        }
      }
      await enforceBatchAttachmentSize(id, org);

      // Custom values are written before the status moves to submitted.
      if ((line.formFieldValues?.isNotEmpty ?? false) || (line.branchValues?.isNotEmpty ?? false)) {
        await replaceFieldValues(id, org, line.payload);
      }
      final statusRow = await soft(db.from('expenses').select('status').eq('id', id).maybeSingle());
      if (statusRow?['status'] == 'draft') await submitExpense(id, userId);
      final txn = await soft(db.from('expenses').select('transaction_number').eq('id', id).maybeSingle());
      results.add(BatchLineResult(i, true, expenseId: id, transactionNumber: txn?['transaction_number'] as String?));
    } catch (e) {
      results.add(BatchLineResult(i, false, expenseId: expenseId, error: messageOf(e)));
    }
  }

  final ok = [
    for (final r in results)
      if (r.ok) lines[r.index]
  ];
  await soft(db
      .from('expense_batches')
      .update({'line_count': ok.length, 'total_amount': jsNum(ok.fold<num>(0, (s, l) => s + l.amount))})
      .eq('id', batchId));
  for (final cat in {
    for (final l in ok)
      if (l.category.trim().isNotEmpty) l.category.trim()
  }) {
    await trackCategoryUsage(org, userId, cat);
  }
  return results;
}
