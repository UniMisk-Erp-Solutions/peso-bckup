// Ports of expenseFormDraft.ts, expenseLocalBackup.ts and expenseSubmissionDraftService.ts (safety copy).
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/db.dart';
import '../../core/format.dart';
import 'receipts.dart';
import 'util.dart';

class FormDraft {
  FormDraft({
    required this.title,
    required this.destination,
    required this.date,
    required this.purpose,
    required this.amount,
    required this.category,
    required this.formFieldValues,
    required this.branchValues,
    required this.attachments,
    required this.tempNames,
    required this.tempMeta,
    this.clientSubmissionId,
  });

  final String title, destination, purpose, category;
  final DateTime date;
  final num amount;
  final Map<String, String> formFieldValues, branchValues;
  final List<String> attachments, tempNames;
  final Map<String, ReceiptMeta> tempMeta;
  final String? clientSubmissionId;

  bool get meaningful =>
      title.trim().isNotEmpty ||
      destination.trim().isNotEmpty ||
      purpose.trim().isNotEmpty ||
      amount > 0 ||
      attachments.isNotEmpty ||
      tempNames.isNotEmpty ||
      (category.isNotEmpty && category != 'other') ||
      formFieldValues.values.any((v) => v != 'false' && v.trim().isNotEmpty) ||
      branchValues.isNotEmpty;

  Map<String, dynamic> payload() => {
        'expense': {
          'title': title,
          'destination': destination,
          'expense_date': date.toUtc().toIso8601String(),
          'purpose': purpose,
          'amount': jsNum(amount),
          'category': category,
        },
        'formFieldValues': formFieldValues,
        'branchValues': branchValues,
        'attachments': attachments,
        'sessionTempFilenames': tempNames,
        'sessionTempMeta': [
          for (final e in tempMeta.entries)
            {'path': e.key, 'filename': e.value.filename, 'file_size': e.value.fileSize, 'content_type': e.value.contentType},
        ],
        'clientSubmissionId': ?clientSubmissionId,
      };

  static FormDraft fromPayload(Map p) {
    final e = (p['expense'] as Map?) ?? const {};
    Map<String, String> strings(Object? v) =>
        v is Map ? {for (final x in v.entries) '${x.key}': '${x.value}'} : <String, String>{};
    List<String> list(Object? v) => v is List ? v.map((x) => '$x').toList() : <String>[];
    return FormDraft(
      title: '${e['title'] ?? ''}',
      destination: '${e['destination'] ?? ''}',
      date: DateTime.tryParse('${e['expense_date'] ?? ''}')?.toLocal() ?? DateTime.now(),
      purpose: '${e['purpose'] ?? ''}',
      amount: toNum(e['amount']),
      category: '${e['category'] ?? ''}',
      formFieldValues: strings(p['formFieldValues']),
      branchValues: strings(p['branchValues']),
      attachments: list(p['attachments']),
      tempNames: list(p['sessionTempFilenames']),
      tempMeta: {
        for (final m in (p['sessionTempMeta'] as List?) ?? const [])
          '${m['path']}':
              ReceiptMeta('${m['filename']}', toNum(m['file_size']).toInt(), '${m['content_type'] ?? 'image/jpeg'}'),
      },
      clientSubmissionId: p['clientSubmissionId'] as String?,
    );
  }
}

String _draftKey(String org, String userId, String scope) => 'pesowise:expense-browser-cache:$org:$userId:$scope';

/// False when nothing was written.
Future<bool> saveDraft(String org, String userId, String scope, FormDraft draft, {bool force = false}) async {
  if (!force && !draft.meaningful) return false;
  final prefs = await SharedPreferences.getInstance();
  return prefs.setString(
    _draftKey(org, userId, scope),
    jsonEncode({'v': 2, 'savedAt': DateTime.now().millisecondsSinceEpoch, 'pendingSubmit': true, ...draft.payload()}),
  );
}

Future<FormDraft?> loadDraft(String org, String userId, String scope) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_draftKey(org, userId, scope));
    if (raw == null) return null;
    final data = jsonDecode(raw) as Map;
    final age = DateTime.now().millisecondsSinceEpoch - toNum(data['savedAt']).toInt();
    if (age > const Duration(days: 30).inMilliseconds) {
      await prefs.remove(_draftKey(org, userId, scope));
      return null;
    }
    return FormDraft.fromPayload(data);
  } catch (e) {
    debugPrint('loadDraft: $e');
    return null;
  }
}

Future<void> clearDraft(String org, String userId, String scope) async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.remove(_draftKey(org, userId, scope));
}

/// Safety copy after a submit (or a fallback to draft): on this device and in expense_submission_drafts.
/// Never fails the caller.
Future<void> keepSafetyCopy({
  required String org,
  required String userId,
  required String sourceExpenseId,
  required String status,
  required FormDraft draft,
}) async {
  final tripStart = ymd(draft.date);
  try {
    final prefs = await SharedPreferences.getInstance();
    final key = 'expense_backups:$userId';
    final now = DateTime.now();
    var list = <dynamic>[];
    try {
      list = jsonDecode(prefs.getString(key) ?? '[]') as List;
    } catch (_) {}
    list = [
      {
        'title': draft.title,
        'destination': draft.destination,
        'purpose': draft.purpose,
        'category': draft.category,
        'amount': jsNumStr(draft.amount),
        'tripStart': tripStart,
        'customFields': draft.formFieldValues,
        'savedAt': now.toUtc().toIso8601String(),
      },
      for (final b in list)
        if (now.difference(DateTime.tryParse('${b['savedAt']}') ?? DateTime(0)).inDays < 7) b,
    ];
    await prefs.setString(key, jsonEncode(list.take(40).toList()));
  } catch (e) {
    debugPrint('local backup failed: $e');
  }
  try {
    final now = DateTime.now().toUtc();
    final title = draft.title.trim();
    await db.from('expense_submission_drafts').insert({
      'user_id': userId,
      'organization_id': org,
      'source_expense_id': sourceExpenseId,
      'submission_status': status,
      'title': title.isEmpty ? null : title,
      'destination': draft.destination.trim().isEmpty ? null : draft.destination.trim(),
      'trip_start': tripStart,
      'total_amount': jsNum(draft.amount),
      'category': draft.category.trim().isEmpty ? null : draft.category.trim(),
      'payload': draft.payload(),
      'expires_at': now.add(const Duration(days: 7)).toIso8601String(),
      'dismissed_at': null,
      'updated_at': now.toIso8601String(),
    }).select('id');
  } catch (e) {
    debugPrint('safety copy failed: $e');
  }
}
