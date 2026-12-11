import 'package:flutter/material.dart';

import '../features/money/web_widgets.dart';
import '../widgets/ui.dart';
import 'db.dart';
import 'session.dart';

/// Return Money dialog. [fromDashboard] keeps the website's dashboard behaviour,
/// where its button always answers "Invalid Amount"; the My Expenses one works.
Future<void> showReturnMoneyDialog(BuildContext context, {required bool fromDashboard}) async {
  final amount = TextEditingController();
  final note = TextEditingController();
  var busy = false;
  const field = TextStyle(fontSize: 16);
  await showDialog<void>(
    context: context,
    barrierColor: dialogBarrier,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        final value = double.tryParse(amount.text.trim());
        return WebDialog(children: [
          WebDialogHeader(
            fromDashboard ? 'Return Money' : t('expenses:returnMoney', null, 'Return Money'),
            fromDashboard
                ? 'Return money to your assigned cashier. Your current balance: ${formatINR(session.balance)}'
                : "Return money to cashier. The amount will be deducted from your balance and added to a cashier's account.",
          ),
          const SizedBox(height: 32),
          WebField(
            fromDashboard ? 'Amount to Return' : 'Amount to Return (INR)',
            child: TextField(
              controller: amount,
              style: field,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(hintText: '0.00'),
              onChanged: (_) => setState(() {}),
            ),
          ),
          if (!fromDashboard && session.balance != null) ...[
            const SizedBox(height: 8),
            Text.rich(
              TextSpan(text: 'Your current balance: ', children: [
                TextSpan(text: formatINR(session.balance), style: const TextStyle(fontWeight: FontWeight.w600)),
              ]),
              style: textSm,
            ),
          ],
          const SizedBox(height: 16),
          WebField(
            'Note (optional)',
            child: TextField(
              controller: note,
              style: field,
              minLines: 3,
              maxLines: 5,
              decoration: const InputDecoration(hintText: 'Add reason or context for this return', hintMaxLines: 3),
            ),
          ),
          const SizedBox(height: 32),
          FilledButton(
            style: primaryStyle(),
            onPressed: busy || amount.text.trim().isEmpty || (fromDashboard && (value ?? 1) <= 0)
                ? null
                : () async {
                    if (fromDashboard) {
                      showToast(context, 'Invalid Amount', message: 'Please enter a valid amount greater than 0', error: true);
                      return;
                    }
                    setState(() => busy = true);
                    final done = await _submit(context, value, note.text);
                    if (!ctx.mounted) return;
                    if (done) {
                      Navigator.pop(ctx);
                    } else {
                      setState(() => busy = false);
                    }
                  },
            child: Text(busy ? 'Returning...' : 'Return Money'),
          ),
          const SizedBox(height: 8),
          OutlinedButton(
            style: outlineStyle(),
            onPressed: () => Navigator.pop(ctx),
            child: Text(t('common:cancel', null, 'Cancel')),
          ),
        ]);
      },
    ),
  );
}

Future<bool> _submit(BuildContext context, double? amount, String note) async {
  void fail(String title, String message) {
    if (context.mounted) showToast(context, title, message: message, error: true);
  }

  final balance = session.balance;
  if (balance == null) return false;
  if (amount == null || amount <= 0) {
    fail('Invalid Amount', 'Please enter a valid amount greater than 0');
    return false;
  }
  if (amount > balance) {
    fail('Insufficient Balance', 'You only have ${formatINR(balance)}. Cannot return ${formatINR(amount)}');
    return false;
  }
  try {
    final uid = session.userId;
    final profile = await db
        .from('profiles')
        .select('assigned_cashier_id, reporting_engineer_id, organization_id, name, balance')
        .eq('user_id', uid)
        .single();
    final org = profile['organization_id'] as String?;
    final managerId = profile['reporting_engineer_id'] as String?;
    if (managerId == null) {
      fail('No Manager Assigned', "You don't have a manager assigned. Please contact an administrator.");
      return false;
    }

    Future<String?> activeCashier(List<String> ids, [List<String> roles = const ['cashier']]) async {
      if (ids.isEmpty) return null;
      var q = db.from('organization_memberships').select('user_id').inFilter('user_id', ids).inFilter('role', roles).eq('is_active', true);
      if (org != null) q = q.eq('organization_id', org);
      final rows = await q;
      return rows.isEmpty ? null : rows.first['user_id'] as String?;
    }

    // 1) assigned cashier  2) manager's cashier  3) direct assignment  4) location
    String? target;
    final assigned = profile['assigned_cashier_id'] as String?;
    if (assigned != null) target = await activeCashier([assigned], const ['cashier', 'admin']);
    if (target == null) {
      try {
        final id = await db.rpc('get_cashier_for_engineer', params: {'engineer_user_id': managerId}) as String?;
        if (id != null) target = await activeCashier([id]) ?? id;
      } catch (e) {
        debugPrint('get_cashier_for_engineer: $e');
      }
    }
    if (target == null) {
      var q = db.from('profiles').select('user_id').eq('cashier_assigned_engineer_id', managerId);
      if (org != null) q = q.eq('organization_id', org);
      target = await activeCashier([for (final r in await q.limit(10)) r['user_id'] as String]);
    }
    if (target == null) {
      final loc = await db.from('engineer_locations').select('location_id').eq('engineer_id', managerId).limit(1).maybeSingle();
      if (loc?['location_id'] != null) {
        var q = db.from('profiles').select('user_id').eq('cashier_assigned_location_id', loc!['location_id'] as String);
        if (org != null) q = q.eq('organization_id', org);
        target = await activeCashier([for (final r in await q.limit(10)) r['user_id'] as String]);
      }
    }
    if (target == null) {
      fail('No Cashier Assigned', 'Could not find an active cashier assignment for your manager. Please contact an administrator.');
      return false;
    }

    if (amount > toNum(profile['balance'])) throw Exception('Insufficient balance. You only have ${formatINR(toNum(profile['balance']))}');
    if (org == null) throw Exception('Could not determine your organization. Please contact an administrator.');
    if (await activeCashier([target], const ['cashier', 'admin']) == null) {
      throw Exception('Assigned cashier is not active in your organization.');
    }

    await db.from('money_return_requests').insert({
      'requester_id': uid,
      'cashier_id': target,
      'amount': amount,
      'organization_id': org,
      'note': note.trim().isEmpty ? null : note.trim(),
      'status': 'pending',
    }).select().single();

    try {
      await db.from('notifications').insert({
        'user_id': target,
        'organization_id': org,
        'type': 'balance_added',
        'title': 'Money Return Request',
        'message': '${profile['name'] ?? 'User'} wants to return ${formatINR(amount)} to you. Please approve or reject this request.',
      });
    } catch (e) {
      debugPrint('Return notification: $e');
    }

    session.refreshBalance();
    if (context.mounted) {
      showToast(context, 'Return Request Submitted',
          message: "Your return request of ${formatINR(amount)} has been sent to your cashier for approval. You will be notified once it's approved.");
    }
    return true;
  } catch (e) {
    fail('Error', errorText(e));
    return false;
  }
}
