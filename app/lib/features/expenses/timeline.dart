import 'package:flutter/material.dart';

import '../../core/theme.dart';
import '../../widgets/ui.dart';
import 'common.dart';
import 'web_ui.dart';

final _uuid =
    RegExp(r'[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}', caseSensitive: false);

/// Actor names, and user ids inside comments replaced by names.
Future<List<Json>> enrichAuditLogs(List<Json> logs) async {
  await loadAdminStrings();
  if (logs.isEmpty) return [];
  final ids = <String>{};
  for (final log in logs) {
    if (log['user_id'] != null) ids.add('${log['user_id']}');
    ids.addAll(_uuid.allMatches('${log['comment'] ?? ''}').map((m) => m[0]!.toLowerCase()));
  }
  final names = await fetchProfileNames(ids);
  return [
    for (final log in logs)
      {
        'action': log['action'],
        'created_at': log['created_at'],
        'user_name': names['${log['user_id']}'.toLowerCase()] ?? 'Unknown user',
        'comment': '${log['comment'] ?? ''}'
            .replaceAllMapped(_uuid, (m) => names[m[0]!.toLowerCase()] ?? 'Unknown user'),
      }
  ];
}

/// The employee page passes a fixed "submitted" expense to the timeline, so the
/// current status always reads Submitted (as on the website).
class ExpenseTimelineView extends StatelessWidget {
  const ExpenseTimelineView({super.key, required this.logs});
  final List<Json> logs;

  @override
  Widget build(BuildContext context) {
    final events = [...logs]..sort((a, b) =>
        (parseDate(a['created_at']) ?? DateTime(0)).compareTo(parseDate(b['created_at']) ?? DateTime(0)));
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: AppColors.muted.withValues(alpha: 0.3),
          border: Border.all(color: AppColors.border),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
          Text(adminT('review.timeline.currentStatus', 'Current status').toUpperCase(),
              style: twXsMuted.copyWith(fontWeight: FontWeight.w500, letterSpacing: 0.3)),
          const ExpenseBadge('submitted', owner: false),
        ]),
      ),
      const SizedBox(height: 20),
      Text(adminT('review.timeline.activity', 'Activity log'), style: twSmMedium),
      const SizedBox(height: 12),
      if (events.isEmpty)
        // The website's border here is dashed.
        Container(
          padding: const EdgeInsets.all(16),
          decoration:
              BoxDecoration(border: Border.all(color: AppColors.border), borderRadius: BorderRadius.circular(8)),
          child: Text(adminT('review.timeline.noActivity', 'No activity recorded yet for this expense.'),
              style: twSmMuted),
        ),
      for (var i = 0; i < events.length; i++) _event(events[i], i == events.length - 1),
    ]);
  }

  Widget _event(Json event, bool last) {
    final action = '${event['action']}';
    final (color, background, edge) = action.contains('approved')
        ? (Tw.green700, Tw.green50, Tw.green200)
        : action.contains('verified')
            ? (Tw.yellow700, Tw.yellow50, Tw.yellow200)
            : action.contains('rejected')
                ? (Tw.red700, Tw.red50, Tw.red200)
                : action.contains('resubmitted')
                    ? (Tw.blue700, Tw.blue50, Tw.blue200)
                    : action.contains('submitted')
                        ? (Tw.indigo700, Tw.indigo50, Tw.indigo200)
                        : action.contains('created')
                            ? (const Color(0xFF374151), const Color(0xFFF9FAFB), const Color(0xFFE5E7EB))
                            : (const Color(0xFF7E22CE), const Color(0xFFFAF5FF), const Color(0xFFE9D5FF));
    final icon = action.contains('rejected')
        ? Icons.cancel_outlined
        : action.contains('approved')
            ? Icons.verified_user_outlined
            : action.contains('verified')
                ? Icons.how_to_reg_outlined
                : action.contains('submitted')
                    ? Icons.send_outlined
                    : action.contains('created')
                        ? Icons.circle_outlined
                        : Icons.chat_bubble_outline;
    final comment = '${event['comment'] ?? ''}';
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: background,
        border: Border.all(color: edge),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Column(children: [
          Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              color: Tw.white,
              shape: BoxShape.circle,
              border: Border.fromBorderSide(BorderSide(color: AppColors.border)),
              boxShadow: [BoxShadow(color: Color(0x0D000000), blurRadius: 2, offset: Offset(0, 1))],
            ),
            child: Icon(icon, size: 16, color: color),
          ),
          if (!last) Container(width: 1, height: 12, margin: const EdgeInsets.only(top: 4), color: edge),
        ]),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(adminT('review.timeline.actions.$action', humanizeKey(action)),
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: color)),
            if (comment.isNotEmpty) Text(comment, style: twXs),
            const SizedBox(height: 4),
            Text.rich(TextSpan(style: twXsMuted, children: [
              TextSpan(text: '${adminT('review.timeline.by', 'by')} '),
              TextSpan(
                  text: '${event['user_name']}',
                  style: TextStyle(color: AppColors.foreground, fontWeight: FontWeight.w500)),
              TextSpan(text: ' · ${formatDate(event['created_at'], 'MMM d, yyyy · h:mm a')}'),
            ])),
          ]),
        ),
      ]),
    );
  }
}
