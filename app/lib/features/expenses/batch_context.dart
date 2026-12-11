import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../widgets/ui.dart';
import 'common.dart';
import 'web_ui.dart';

/// The website's BatchExpenseContextCard.
class BatchContextCard extends StatelessWidget {
  const BatchContextCard(
      {super.key, required this.batch, required this.siblings, required this.currentId, this.edit = false});
  final Json batch;
  final List<Json> siblings;
  final String currentId;

  /// On the edit form.
  final bool edit;

  @override
  Widget build(BuildContext context) {
    final others = siblings.where((s) => s['id'] != currentId).toList();
    final label = '${batch['label'] ?? ''}';
    final count = toNum(batch['line_count']);
    final summary = t('expenses:batchSubmittedOn', {
      'date': dateTimeAt(batch['created_at']),
      'label': label.isEmpty ? '' : ' — $label',
      'summary': count > 0 ? ' (${count.toInt()} expenses, ${formatINR(toNum(batch['total_amount']))} total)' : '',
    });
    return WebCard(
      title: t('expenses:batchSubmission'),
      titleSize: 18,
      description: edit ? '${t('expenses:form.batchEditDescription')}\n$summary' : summary,
      color: const Color(0xFFF9FBFF),
      borderColor: Tw.blue200,
      child: edit && others.isEmpty
          ? null
          : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (!edit)
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton(
                    onPressed: () => context.go('/expenses/batch/${batch['id']}/review?from=review&expense=$currentId'),
                    child: Text(t('expenses:viewEntireBatch')),
                  ),
                ),
              if (others.isNotEmpty) ...[
                const SizedBox(height: 16),
                Text(t('expenses:otherInBatch'), style: twSmMedium),
                for (final s in others)
                  InkWell(
                    onTap: () => context.go('/expenses/${s['id']}'),
                    child: Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                        Text('${s['title']}', style: twSmMedium.copyWith(color: Tw.blue700)),
                        Text(formatINR(toNum(s['total_amount'])), style: twSmMuted),
                        if ('${s['transaction_number'] ?? ''}'.isNotEmpty)
                          Text('#${s['transaction_number']}',
                              style: const TextStyle(fontFamily: 'monospace', fontSize: 12, color: Tw.blue700)),
                        ExpenseBadge('${s['status']}', owner: false),
                        if (canOwnerEdit(s['status']))
                          OutlinedButton(
                              onPressed: () => context.go('/expenses/${s['id']}/edit'),
                              child: Text(t('expenses:actions.edit'), style: const TextStyle(fontSize: 12))),
                      ]),
                    ),
                  ),
              ],
            ]),
    );
  }
}
