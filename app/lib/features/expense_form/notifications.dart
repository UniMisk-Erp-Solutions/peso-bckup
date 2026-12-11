// Port of the submission notifications in src/services/NotificationService.ts.
import 'package:flutter/foundation.dart';

import '../../core/db.dart';
import 'util.dart';

Future<void> _create(String userId, String title, String message, String expenseId) async {
  try {
    final m = await soft(db
        .from('organization_memberships')
        .select('organization_id')
        .eq('user_id', userId)
        .eq('is_active', true)
        .maybeSingle());
    final org = m?['organization_id'];
    if (org == null) return;
    await db.from('notifications').insert({
      'user_id': userId,
      'organization_id': org,
      'type': 'expense_submitted',
      'title': title,
      'message': message,
      'expense_id': expenseId,
    });
  } catch (e) {
    debugPrint('Error creating notification: $e');
  }
}

Future<void> notifyExpenseSubmitted(String expenseId, String title, String employeeName, String? reviewerId,
    [List<String> adminIds = const []]) async {
  final message = '$employeeName has submitted a new expense: "$title"';
  if (reviewerId != null) await _create(reviewerId, 'New Expense Claim', message, expenseId);
  await Future.wait([for (final a in adminIds) _create(a, 'New Expense Claim', message, expenseId)]);
}

Future<void> notifySubmissionProgress(String expenseId, String title, String employeeId, String reviewerLabel) =>
    _create(employeeId, 'Expense Submitted',
        'Your expense "$title" has been submitted and is awaiting $reviewerLabel review.', expenseId);
