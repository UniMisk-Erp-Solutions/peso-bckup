// Port of microlinkExpenseSnapshot.ts, microlinkExpensePersistence.ts and microlinkAttachFirstFlow.ts
// (the single-RPC submission used by one organisation).
import '../../core/db.dart';
import '../../core/session.dart' show DbRow;
import 'field_config.dart';
import 'util.dart';

const microLinkOrganizationId = '6709c1fe-e8c8-404d-bc68-d1edda923344';

bool usesAtomicSubmission(String? org) => org == microLinkOrganizationId;

String? _clean(Object? v) {
  if (v == null) return null;
  final s = '$v'.trim();
  return s.isEmpty ? null : s;
}

Map<String, dynamic> buildSnapshot({
  required String idempotencyKey,
  required String? expenseId,
  required String title,
  required String destination,
  required String tripDate,
  required String category,
  required num amount,
  required String purpose,
  required List<DbRow> fields,
  required Map<String, String> values,
  required Map<String, String> branchValues,
  required List<OptionBranch> branches,
}) {
  for (final e in {'title': title, 'destination': destination, 'trip_start': tripDate, 'category': category}.entries) {
    if (_clean(e.value) == null) throw AppError('${e.key.replaceAll('_', ' ')} is required.');
  }

  final byName = <String, String>{
    for (final f in fields)
      if (f['template']?['id'] != null && f['template']?['name'] != null)
        f['template']['name'] as String: f['template']['id'] as String,
  };
  const known = ['Project Unique ID', 'From location', 'To location'];
  final uidTemplate = byName[known[0]];
  final uid = uidTemplate == null ? null : values[uidTemplate];
  String? branchValue(String key) {
    if (uid == null || uid.isEmpty) return null;
    for (final b in branches) {
      if (b.fieldKey == key && b.optionValue == uid) return branchValues[b.id];
    }
    return null;
  }

  final micro = <String, dynamic>{};
  if (uidTemplate != null) {
    final u = _clean(uid);
    if (u == null) throw AppError('Project Unique ID is required.');
    micro['project_unique_id'] = u;
    final projectId = _clean(branchValue('project_id'));
    if (projectId != null) micro['project_id'] = projectId;
    final projectName = _clean(branchValue('project_name'));
    if (projectName != null) micro['project_name'] = projectName;
  }
  for (final (name, key) in [('From location', 'from_location'), ('To location', 'to_location')]) {
    final id = byName[name];
    if (id == null) continue;
    final v = _clean(values[id]);
    if (v == null) throw AppError('$name is required.');
    micro[key] = v;
  }

  return {
    'idempotency_key': idempotencyKey,
    'core': {
      'title': title.trim(),
      'destination': destination.trim(),
      'trip_start': tripDate,
      'category': category.trim(),
      'total_amount': jsNum(amount),
      'trip_end': tripDate,
      'purpose': ?_clean(purpose),
    },
    'microlink': micro,
    'additional_fields': [
      for (final f in fields)
        if (f['template']?['name'] != null &&
            !known.contains(f['template']['name']) &&
            _clean(values[f['template']['id']]) != null)
          {'template_id': f['template']['id'], 'value': _clean(values[f['template']['id']])},
    ],
    'expense_id': ?_clean(expenseId),
  };
}

sealed class SubmissionOutcome {}

class Committed extends SubmissionOutcome {
  Committed(this.receipt);
  final DbRow receipt;
}

class Rejected extends SubmissionOutcome {
  Rejected(this.code, this.message);
  final String code, message;
}

class Unknown extends SubmissionOutcome {}

const _codeMessages = {
  'PW001': 'Some required details are missing.',
  'PW002': 'This project is not configured correctly. Please contact an administrator.',
  'PW003': 'The project details could not be validated. Reload the form and select the project again.',
  'PW409': 'This expense was changed in another session. Reload it before submitting.',
  'PW010': 'This expense date is closed for submission. An organization admin has locked this date range.',
  '23514': 'Some required details are missing.',
  '42501': 'You are not allowed to submit this expense.',
  '28000': 'Your session has expired. Please sign in again.',
};

bool _ambiguous(Object e) {
  final code = codeOf(e);
  final msg = '$e'.toLowerCase();
  return const ['502', '504', '408'].contains(code) ||
      const [
        'timeout', 'timed out', 'network', 'failed to fetch', 'connection', 'aborted',
        'socketexception', 'clientexception', 'failed host lookup',
      ].any(msg.contains);
}

Future<SubmissionOutcome> _lookup(String key, String action) async {
  Object? data;
  try {
    try {
      data = await db.rpc('get_expense_submission_result_v1', params: {'p_idempotency_key': key, 'p_action': action});
    } catch (e) {
      if (!const ['PGRST202', '42883'].contains(codeOf(e))) rethrow;
      data = await db.rpc('get_expense_submission_result_v1', params: {'p_idempotency_key': key});
    }
  } catch (_) {
    return Unknown();
  }
  if (data is Map && data['committed'] == true) {
    final stored = data['receipt_action'];
    if (stored != null && stored != action) return Unknown();
    return Committed({...Map<String, dynamic>.from(data), 'replayed': true});
  }
  return Unknown();
}

/// [fn] is submit_, save_..._draft_ or update_..._submitted_; [action] the matching receipt action.
Future<SubmissionOutcome> _persist(String fn, String action, Map<String, dynamic> snapshot) async {
  try {
    final data = await db.rpc(fn, params: {'p_snapshot': snapshot});
    if (data is! Map || data['committed'] != true) return await _lookup(snapshot['idempotency_key'] as String, action);
    return Committed(Map<String, dynamic>.from(data));
  } catch (e) {
    if (_ambiguous(e)) return await _lookup(snapshot['idempotency_key'] as String, action);
    final code = codeOf(e).isEmpty ? 'unknown' : codeOf(e);
    final message = messageOf(e).trim();
    return Rejected(code, message.isNotEmpty ? message : _codeMessages[code] ?? 'The expense was not submitted.');
  }
}

Future<SubmissionOutcome> submitAtomic(Map<String, dynamic> s) => _persist('submit_microlink_expense_v1', 'submit', s);
Future<SubmissionOutcome> saveAtomicDraft(Map<String, dynamic> s) =>
    _persist('save_microlink_expense_draft_v1', 'save_draft', s);
Future<SubmissionOutcome> updateAtomicSubmitted(Map<String, dynamic> s) =>
    _persist('update_microlink_submitted_expense_v1', 'update_submitted', s);

const notSubmittedMessage =
    'Your expense was saved as a draft but was NOT submitted. Open it from My Expenses (Drafts) and submit it again.';

/// Null when the receipt really confirms a submission.
String? unsubmittedMessage(DbRow r) {
  final wrongAction = r['receipt_action'] != null && r['receipt_action'] != 'submit';
  return r['status'] == 'submitted' && r['actual_status'] != 'draft' && !wrongAction ? null : notSubmittedMessage;
}

Future<List<String>> verifyPersisted(DbRow receipt) async {
  final data = await soft(db
      .from('expenses')
      .select('id, status, transaction_number')
      .eq('id', receipt['expense_id'] as Object)
      .maybeSingle());
  if (data == null) return ['expense could not be read back'];
  final txn = data['transaction_number'] as String?;
  final expected = receipt['transaction_number'] as String?;
  return [
    if (data['status'] != 'submitted') 'status is ${data['status']}, expected submitted',
    if (txn == null || txn.isEmpty) 'transaction number missing after commit',
    if (expected != null && txn != null && expected != txn) 'transaction number differs from the receipt',
  ];
}
