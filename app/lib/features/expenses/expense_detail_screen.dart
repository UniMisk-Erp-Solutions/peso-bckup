import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/db.dart';
import '../../core/session.dart' show session;
import '../../core/theme.dart';
import '../../widgets/ui.dart';
import 'attachments.dart';
import 'batch_context.dart';
import 'common.dart';
import 'fields_display.dart';
import 'receipt_pdf.dart';
import 'timeline.dart';
import 'web_ui.dart';

class ExpenseDetailScreen extends StatefulWidget {
  const ExpenseDetailScreen({super.key, required this.expenseId});
  final String expenseId;

  @override
  State<ExpenseDetailScreen> createState() => _ExpenseDetailScreenState();
}

class _ExpenseDetailScreenState extends State<ExpenseDetailScreen> {
  Json? _expense, _batch;
  List<Json> _siblings = [], _lines = [], _attachments = [], _logs = [], _baseFields = [];
  Map<String, String> _custom = {};
  bool _loading = true, _corrected = false;

  @override
  void initState() {
    super.initState();
    _load();
    _loadBaseFields();
  }

  Future<void> _loadBaseFields() async {
    final org = session.organizationId;
    if (org == null) return;
    try {
      final rows = await db
          .from('organization_expense_form_fields')
          .select(
              'field_key, label, is_visible, is_required, display_order, show_on_submit, show_on_review, show_on_detail, input_type, options')
          .eq('organization_id', org);
      if (mounted) setState(() => _baseFields = rows);
    } catch (e) {
      debugPrint('Base field config: $e');
    }
  }

  static const _baseDefaults = {
    'category': ('Category', 'category'),
    'destination': ('Vendor / Location', 'destination'),
    'expense_date': ('Expense Date', 'expenseDate'),
    'purpose': ('Purpose', 'purpose'),
  };

  Json? _config(String key) => _baseFields.where((r) => r['field_key'] == key).firstOrNull;
  bool _visible(String key) => _config(key)?['show_on_detail'] != false;
  String _label(String key) {
    final (english, i18nKey) = _baseDefaults[key]!;
    final custom = _config(key)?['label'] as String?;
    return custom != null && custom != english ? custom : t('expenses:form.fields.$i18nKey', null, english);
  }

  Future<(String, String)> _submitter(String org, String userId) async {
    Json? row;
    try {
      final data = await db
          .rpc('get_expense_submitter_profiles', params: {'p_organization_id': org, 'p_user_ids': [userId]});
      if (data is List && data.isNotEmpty) row = Map<String, dynamic>.from(data.first as Map);
    } catch (_) {
      row = await db
          .from('profiles')
          .select('user_id, name, email, balance, employee_id')
          .eq('organization_id', org)
          .eq('user_id', userId)
          .maybeSingle();
    }
    if (row == null) return ('Unknown User', '');
    final name = '${row['name'] ?? ''}'.trim();
    return (name.isEmpty ? 'Unknown User' : name, '${row['email'] ?? ''}'.trim());
  }

  Future<void> _load() async {
    final org = session.organizationId;
    final id = widget.expenseId;
    if (org == null) {
      setState(() => _loading = false);
      return;
    }
    try {
      final data = await db.from('expenses').select('*').eq('id', id).eq('organization_id', org).maybeSingle();
      if (data == null) return;
      final (name, email) = await _submitter(org, data['user_id'] as String);
      final engineerId = data['assigned_engineer_id'] as String?;
      final engineer =
          engineerId == null ? null : (await fetchProfileNames([engineerId]))[engineerId.toLowerCase()];

      final me = session.userId;
      final canView = data['user_id'] == me || engineerId == me || data['assigned_reviewer_id'] == me;
      if (!mounted) return;
      if (!canView) {
        showToast(context, t('expenses:form.accessDenied'), message: t('common:notAuthorized'), error: true);
        context.go('/expenses');
        return;
      }

      _expense = <String, dynamic>{
        ...data,
        'user_name': name,
        'user_email': email,
        'assigned_engineer_name': engineer,
      };
      final expenseOrg = '${data['organization_id'] ?? org}';
      try {
        _custom = (await fetchCustomFieldsMap(expenseOrg, [id]))[id] ?? {};
      } catch (e) {
        debugPrint('ExpenseDetail custom fields: $e');
      }
      _corrected = (await fetchCorrectedIds([id], expenseOrg)).contains(id);

      final batchId = data['batch_id'] as String?;
      if (batchId != null) {
        try {
          _batch = await db
              .from('expense_batches')
              .select('id, label, line_count, total_amount, created_at')
              .eq('id', batchId)
              .eq('organization_id', expenseOrg)
              .maybeSingle();
          _siblings = await db
              .from('expenses')
              .select('id, title, total_amount, status, transaction_number')
              .eq('batch_id', batchId)
              .eq('organization_id', expenseOrg)
              .order('created_at', ascending: true);
        } catch (e) {
          debugPrint('Batch context: $e');
        }
      }

      _lines = await db
          .from('expense_line_items')
          .select('*')
          .eq('expense_id', id)
          .eq('organization_id', expenseOrg)
          .order('date', ascending: true);
      final attachments = await db
          .from('attachments')
          .select('*')
          .eq('expense_id', id)
          .eq('organization_id', expenseOrg)
          .order('created_at', ascending: true);
      _attachments = [
        for (final a in attachments)
          if (a['deleted_at'] == null) {...a, 'file_url': normalizeReceiptPublicUrl('${a['file_url'] ?? ''}')}
      ];

      final audit = await db
          .from('audit_logs')
          .select('*')
          .eq('expense_id', id)
          .eq('organization_id', expenseOrg)
          .inFilter('action', [
        'expense_created',
        'expense_submitted',
        'expense_resubmitted',
        'expense_verified',
        'expense_approved',
        'expense_rejected',
      ]).order('created_at', ascending: false);
      _logs = await enrichAuditLogs(audit);
    } catch (e) {
      debugPrint('Error fetching expense details: $e');
      if (mounted) showToast(context, 'Error', message: 'Failed to load expense details', error: true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  bool get _canEdit {
    final e = _expense;
    if (e == null || session.isAccountantCashier) return false;
    return e['user_id'] == session.userId && canOwnerEdit(e['status']);
  }

  Future<void> _export(bool print) async {
    try {
      await printExpenseReceipt(_expense!, _attachments, print: print);
    } catch (e) {
      if (mounted) showToast(context, 'Error', message: errorText(e), error: true);
    }
  }

  Widget get _back => Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          style: TextButton.styleFrom(foregroundColor: AppColors.foreground),
          onPressed: () => context.go('/expenses'),
          icon: const Icon(Icons.arrow_back, size: 16),
          label: Text(t('expenses:backToExpenses')),
        ),
      );

  /// Icon and muted caption above a value.
  Widget _info(IconData icon, String label, Widget value) =>
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 16, color: AppColors.mutedForeground),
          const SizedBox(width: 8),
          Flexible(child: Text(label, style: twSmMuted)),
        ]),
        const SizedBox(height: 8),
        value,
      ]);

  static const _medium = TextStyle(fontSize: 16, fontWeight: FontWeight.w500);
  static const _rule = Divider(height: 33);
  static const _leftAligned = ButtonStyle(alignment: Alignment.centerLeft);

  Widget _boxed(Widget child, [double pad = 12]) => Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: EdgeInsets.all(pad),
        decoration: BoxDecoration(border: Border.all(color: AppColors.border), borderRadius: BorderRadius.circular(8)),
        child: child,
      );

  @override
  Widget build(BuildContext context) {
    final e = _expense;
    if (_loading) {
      return AppPage(children: [
        _back,
        const SizedBox(height: 32),
        LoadingView(label: t('expenses:loadingDetail')),
      ]);
    }
    if (e == null) {
      return AppPage(children: [
        _back,
        const SizedBox(height: 64),
        Text(t('expenses:notFound'),
            textAlign: TextAlign.center, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700)),
        Text(t('expenses:notFoundDescription'), textAlign: TextAlign.center, style: twSmMuted),
      ]);
    }
    final id = widget.expenseId;
    final status = '${e['status'] ?? ''}';
    final category = '${e['category'] ?? ''}';
    final purpose = '${e['purpose'] ?? ''}';
    final tier = '${e['approval_tier'] ?? ''}';
    final comment = '${e['admin_comment'] ?? ''}';
    final engineer = e['assigned_engineer_name'];
    final number = '${e['transaction_number'] ?? ''}';
    return AppPage(onRefresh: _load, children: [
      _back,
      const SizedBox(height: 8),
      Text('${e['title'] ?? ''}',
          style: const TextStyle(fontSize: 22, height: 1.2, fontWeight: FontWeight.w700, letterSpacing: -0.6)),
      Text(t('expenses:createdOn', {'date': dateTimeAt(e['created_at'])}), style: twSmMuted),
      const SizedBox(height: 12),
      Padding(
        padding: const EdgeInsets.only(bottom: 24),
        child: Wrap(spacing: 8, runSpacing: 8, children: [
          if (_canEdit)
            FilledButton.icon(
              onPressed: () => context.go('/expenses/$id/edit'),
              icon: const Icon(Icons.edit_outlined, size: 16),
              label: Text(t('expenses:actions.edit')),
            ),
          // The website's header Export button has no action.
          OutlinedButton.icon(
              onPressed: () {},
              icon: const Icon(Icons.file_download_outlined, size: 16),
              label: Text(t('expenses:export'))),
        ]),
      ),
      if (_batch != null) BatchContextCard(batch: _batch!, siblings: _siblings, currentId: id),
      WebCard(
        title: 'Expense Overview',
        titleLeading: status == 'approved'
            ? const Icon(Icons.check_circle_outline, size: 16, color: Tw.green600)
            : const Icon(Icons.schedule, size: 16, color: Tw.yellow600),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Pair(
            _info(
                Icons.person_outline,
                'Employee',
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('${e['user_name']}', style: _medium),
                  Text('${e['user_email']}', style: twSmMuted),
                ])),
            _info(
                Icons.toll_outlined,
                'Total Amount',
                Text(formatINR(toNum(e['total_amount'])),
                    style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700))),
          ),
          _rule,
          if (_visible('destination'))
            Pair(
              _info(Icons.place_outlined, _label('destination'), Text('${e['destination'] ?? ''}', style: _medium)),
              _visible('expense_date')
                  ? _info(Icons.calendar_today_outlined, _label('expense_date'),
                      Text(formatDate(e['trip_start']), style: _medium))
                  : null,
            ),
          _rule,
          _info(Icons.schedule, t('expenses:dateCreated'), Text(dateTimeAt(e['created_at']), style: _medium)),
          if (category.isNotEmpty && _visible('category')) ...[
            _rule,
            _info(Icons.description_outlined, _label('category'), Text(humanizeKey(category), style: _medium)),
          ],
          if (purpose.isNotEmpty && _visible('purpose')) ...[
            _rule,
            _info(Icons.description_outlined, _label('purpose'), Text(purpose, style: twSm)),
          ],
          _rule,
          Pair(
            _info(
                Icons.schedule,
                'Status',
                Wrap(spacing: 8, runSpacing: 4, children: [
                  ExpenseBadge(status, corrected: _corrected, owner: e['user_id'] == session.userId),
                  if (tier.isNotEmpty) WebBadge('Tier: ${humanizeKey(tier)}'),
                ])),
            engineer == null ? null : _info(Icons.person_outline, 'Assigned Manager', Text('$engineer', style: _medium)),
          ),
          if (number.isNotEmpty) ...[
            _rule,
            _info(
                Icons.description_outlined,
                'Transaction Number',
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  SelectableText(number,
                      style: const TextStyle(
                          fontFamily: 'monospace', fontWeight: FontWeight.w700, fontSize: 18, color: Tw.blue600)),
                  Text('Use this number to track the expense in Tally', style: twXsMuted),
                ])),
          ],
        ]),
      ),
      ExpenseFieldsDisplay(
        key: ValueKey('$id-${(_custom.keys.toList()..sort()).join(',')}'),
        expenseId: id,
        organizationId: '${e['organization_id'] ?? session.organizationId}',
        detail: true,
        prefetched: _custom,
      ),
      WebCard(
        title: 'Expense Line Items',
        description: 'Detailed breakdown of all expense items',
        child: _lines.isEmpty
            ? Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Text('No line items found', textAlign: TextAlign.center, style: twSmMuted),
              )
            : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                for (final item in _lines)
                  _boxed(
                      Row(children: [
                        Text(
                            switch (item['category']) {
                              'travel' => '✈️',
                              'lodging' => '🏨',
                              'food' => '🍽️',
                              _ => '📄',
                            },
                            style: const TextStyle(fontSize: 18)),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(humanizeKey('${item['category'] ?? ''}'), style: _medium),
                            Text('${item['description'] ?? ''}', style: twSmMuted),
                            Text(formatDate(item['date']), style: twXsMuted),
                          ]),
                        ),
                        const SizedBox(width: 8),
                        CappedValue(
                            child: Text(formatINR(toNum(item['amount'])),
                                style: const TextStyle(fontWeight: FontWeight.w600))),
                      ]),
                      16),
              ]),
      ),
      if (_attachments.isNotEmpty)
        WebCard(
          title: 'Receipts & Attachments',
          description: 'Supporting documents and receipts',
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            for (final a in _attachments) _attachment(a),
          ]),
        ),
      if (comment.isNotEmpty) WebCard(title: 'Admin Comments', child: Text(comment, style: twSm)),
      WebCard(
        title: 'Status Timeline',
        description: 'Track the progress of this expense',
        child: ExpenseTimelineView(logs: _logs),
      ),
      WebCard(
        title: 'Quick Actions',
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          OutlinedButton.icon(
              style: _leftAligned,
              onPressed: () => _export(false),
              icon: const Icon(Icons.file_download_outlined, size: 16),
              label: const Text('Export as PDF')),
          const SizedBox(height: 8),
          OutlinedButton.icon(
              style: _leftAligned,
              onPressed: () => _export(true),
              icon: const Icon(Icons.description_outlined, size: 16),
              label: const Text('Print Receipt')),
          if (_canEdit) ...[
            const SizedBox(height: 8),
            FilledButton.icon(
              style: _leftAligned,
              onPressed: () => context.go('/expenses/$id/edit'),
              icon: const Icon(Icons.edit_outlined, size: 16),
              label: Text(status == 'rejected' ? 'Edit & Resubmit' : 'Edit Expense'),
            ),
          ],
        ]),
      ),
    ]);
  }

  Widget _attachment(Json a) {
    final type = '${a['content_type']}';
    final view = OutlinedButton.icon(
        onPressed: () => _preview(a), icon: const Icon(Icons.visibility_outlined, size: 16), label: const Text('View'));
    final name = Row(children: [
      Text(
          type.startsWith('image/')
              ? '🖼️'
              : type == 'application/pdf'
                  ? '📄'
                  : type.contains('word')
                      ? '📝'
                      : '📎',
          style: const TextStyle(fontSize: 18)),
      const SizedBox(width: 12),
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${a['filename']}', style: _medium),
          Text('$type • ${formatDate(a['created_at'])}', style: twSmMuted),
        ]),
      ),
    ]);
    return _boxed(isTight(context)
        ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [name, const SizedBox(height: 8), view])
        : Row(children: [Expanded(child: name), const SizedBox(width: 8), view]));
  }

  void _preview(Json a) => showAttachmentPreview(
        context,
        url: a['file_url'] as String,
        contentType: a['content_type'] as String?,
        filename: a['filename'] as String?,
        uploadedBy: _expense?['user_id'] as String?,
        expenseId: widget.expenseId,
      );
}
