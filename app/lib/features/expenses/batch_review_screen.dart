import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/db.dart';
import '../../core/session.dart' show session;
import '../../core/theme.dart';
import '../../widgets/ui.dart';
import 'attachments.dart';
import 'common.dart';
import 'fields_display.dart';
import 'web_ui.dart';

/// Read-only employee view of the website's BatchExpenseReview page.
class BatchReviewScreen extends StatefulWidget {
  const BatchReviewScreen({super.key, required this.batchId});
  final String batchId;

  @override
  State<BatchReviewScreen> createState() => _BatchReviewScreenState();
}

class _BatchReviewScreenState extends State<BatchReviewScreen> {
  Json? _batch;
  List<Json> _expenses = [], _baseFields = [];
  String _submitter = 'Employee';
  String? _openId;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  String _label(String key, String english, String i18nKey) {
    final custom = _baseFields.where((r) => r['field_key'] == key).firstOrNull?['label'] as String?;
    return custom != null && custom != english ? custom : t('expenses:form.fields.$i18nKey', null, english);
  }

  Future<void> _load() async {
    final org = session.organizationId;
    final id = widget.batchId;
    if (org == null) {
      setState(() => _loading = false);
      return;
    }
    try {
      try {
        _baseFields = await db.from('organization_expense_form_fields').select('*').eq('organization_id', org);
      } catch (e) {
        debugPrint('Base field config: $e');
      }
      Json? batch = await db
          .from('expense_batches')
          .select('id, label, shared_category, shared_expense_date, line_count, total_amount, created_at, user_id')
          .eq('id', id)
          .eq('organization_id', org)
          .maybeSingle();
      if (batch == null) {
        final rows = await db
            .from('expenses')
            .select('category, trip_start, user_id, total_amount')
            .eq('batch_id', id)
            .eq('organization_id', org)
            .isFilter('deleted_at', null)
            .order('created_at', ascending: true);
        if (rows.isNotEmpty) {
          batch = {
            'label': null,
            'shared_category': rows.first['category'] ?? 'Other',
            'shared_expense_date': rows.first['trip_start'] ?? ymd(DateTime.now()),
            'total_amount': rows.fold<num>(0, (s, e) => s + toNum(e['total_amount'])),
            'created_at': DateTime.now().toIso8601String(),
            'user_id': rows.first['user_id'] ?? '',
          };
        }
      }
      if (batch == null) {
        _batch = null;
        _expenses = [];
        return;
      }
      final profile = await db
          .from('profiles')
          .select('name')
          .eq('organization_id', org)
          .eq('user_id', batch['user_id'] as String)
          .maybeSingle();
      final name = '${profile?['name'] ?? ''}';
      _submitter = name.isEmpty ? 'Employee' : name;

      final rows = await db
          .from('expenses')
          .select(
              'id, title, category, purpose, destination, trip_start, total_amount, status, transaction_number, user_id')
          .eq('batch_id', id)
          .eq('organization_id', org)
          .isFilter('deleted_at', null)
          .order('created_at', ascending: true);
      final ids = [for (final r in rows) r['id'] as String];
      final userIds = {for (final r in rows) r['user_id'] as String}.toList();
      final profiles = <Json>[];
      if (userIds.isNotEmpty) {
        profiles.addAll(await db
            .from('profiles')
            .select('user_id, name, email')
            .eq('organization_id', org)
            .inFilter('user_id', userIds));
      }
      final corrected = ids.isEmpty ? <String>{} : await fetchCorrectedIds(ids, org);
      _batch = batch;
      final expenses = <Json>[];
      for (final r in rows) {
        final p = profiles.where((p) => p['user_id'] == r['user_id']).firstOrNull;
        expenses.add({
          ...r,
          'user_name': p?['name'] ?? 'Unknown',
          'user_email': p?['email'] ?? '',
          'corrected': corrected.contains(r['id']),
        });
      }
      _expenses = expenses;
    } catch (e) {
      debugPrint('Batch review: $e');
      if (mounted) {
        showToast(context, t('common:error'), message: t('expenses:batchReview.loadFailed'), error: true);
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // The website's Back leads to a reviewer page an employee cannot open, which lands on the dashboard.
    final header = Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: AppColors.border))),
      child: Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        TextButton.icon(
          style: TextButton.styleFrom(foregroundColor: AppColors.foreground),
          onPressed: () => context.go('/dashboard'),
          icon: const Icon(Icons.arrow_back, size: 16),
          label: Text(t('common:back')),
        ),
        Text(t('expenses:batch.review'), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
      ]),
    );
    if (_loading) return AppPage(children: [header, LoadingView(label: t('expenses:batchReview.loading'))]);
    final batch = _batch;
    if (batch == null) {
      return AppPage(children: [
        header,
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 32),
          child: Text(t('expenses:batchReview.notFound'), textAlign: TextAlign.center, style: twSmMuted),
        ),
      ]);
    }
    final open = _expenses.where((e) => e['id'] == _openId).firstOrNull;
    if (open != null) {
      void back() => setState(() => _openId = null);
      return StickyBarPage(
        onRefresh: _load,
        // The phone website shows these to an employee too, always disabled.
        bar: Row(children: [
          Expanded(
            child: FilledButton(
              style: FilledButton.styleFrom(
                disabledBackgroundColor: AppColors.destructive.withValues(alpha: 0.5),
                disabledForegroundColor: Colors.white,
              ),
              onPressed: null,
              child: const Text('Reject'),
            ),
          ),
          const SizedBox(width: 8),
          const Expanded(child: OutlinedButton(onPressed: null, child: Text('Verify'))),
        ]),
        children: [
          header,
          Row(children: [
            TextButton.icon(
              style: TextButton.styleFrom(foregroundColor: AppColors.foreground),
              onPressed: back,
              icon: const Icon(Icons.arrow_back, size: 16),
              label: const Text('Back'),
            ),
            const SizedBox(width: 8),
            Expanded(child: Text('${open['title']}', overflow: TextOverflow.ellipsis, style: twSmMedium)),
          ]),
          const SizedBox(height: 12),
          _BatchDetail(
            key: ValueKey(open['id']),
            expense: open,
            categoryLabel: _label('category', 'Category', 'category'),
            purposeLabel: _label('purpose', 'Purpose', 'purpose'),
            amountLabel: _label('amount', 'Amount', 'amount'),
            destinationLabel: _label('destination', 'Vendor / Location', 'destination'),
            onClose: back,
          ),
        ],
      );
    }
    final pending = _expenses.where((e) => e['status'] != 'approved' && e['status'] != 'rejected').length;
    return AppPage(onRefresh: _load, children: [
      header,
      WebCard(
        title: '${batch['label'] ?? 'Expense batch'}',
        titleSize: 16,
        titleLeading: const Icon(Icons.layers_outlined, size: 16, color: Tw.blue700),
        description: '${formatDate(batch['shared_expense_date'])} · ${batch['shared_category']} · $_submitter',
        descriptionSize: 12,
        headerGap: 8,
        gap: 16,
        color: const Color(0xFFF7FAFF),
        borderColor: Tw.blue200,
        child: Wrap(spacing: 24, runSpacing: 4, children: [
          _stat('Total', formatINR(toNum(batch['total_amount']))),
          _stat('Lines', '${_expenses.length}'),
          if (pending > 0) _stat('Pending', '$pending', Tw.amber700),
        ]),
      ),
      if (_expenses.isEmpty)
        Padding(
          padding: EdgeInsets.symmetric(vertical: 32),
          child: Text('No expenses in this batch.', textAlign: TextAlign.center, style: twSmMuted),
        ),
      for (final e in _expenses) _line(e),
    ]);
  }

  Widget _stat(String label, String value, [Color? color]) =>
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: twXsMuted),
        Text(value, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: color ?? AppColors.foreground)),
      ]);

  Widget _line(Json e) {
    final category = '${e['category'] ?? ''}';
    final number = '${e['transaction_number'] ?? ''}';
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: AppColors.background,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12), side: BorderSide(color: AppColors.border)),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => setState(() => _openId = e['id'] as String),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('${e['title']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: twSmMedium),
                    if (category.isNotEmpty) Text(humanizeKey(category), style: twXsMuted),
                  ]),
                ),
                const SizedBox(width: 8),
                CappedValue(
                    child: Text(formatINR(toNum(e['total_amount'])),
                        style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600))),
                const SizedBox(width: 4),
                Icon(Icons.chevron_right, size: 16, color: AppColors.mutedForeground),
              ]),
              const SizedBox(height: 8),
              Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                ExpenseBadge('${e['status']}', corrected: e['corrected'] == true, owner: false),
                if (number.isNotEmpty) Text('#$number', style: twXsMuted.copyWith(fontFamily: 'monospace')),
              ]),
            ]),
          ),
        ),
      ),
    );
  }
}

class _BatchDetail extends StatefulWidget {
  const _BatchDetail({
    super.key,
    required this.expense,
    required this.categoryLabel,
    required this.purposeLabel,
    required this.amountLabel,
    required this.destinationLabel,
    required this.onClose,
  });
  final Json expense;
  final String categoryLabel, purposeLabel, amountLabel, destinationLabel;
  final VoidCallback onClose;

  @override
  State<_BatchDetail> createState() => _BatchDetailState();
}

class _BatchDetailState extends State<_BatchDetail> {
  List<Json> _lines = [], _attachments = [];
  bool _loading = true, _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final org = session.organizationId!;
    final id = widget.expense['id'] as String;
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      _lines = await db
          .from('expense_line_items')
          .select('id, date, category, amount, description')
          .eq('expense_id', id)
          .eq('organization_id', org)
          .order('date', ascending: true);
      final attachments = await db
          .from('attachments')
          .select('*')
          .eq('expense_id', id)
          .eq('organization_id', org)
          .order('created_at', ascending: true);
      _attachments = [
        for (final a in attachments)
          if (a['deleted_at'] == null) {...a, 'file_url': normalizeReceiptPublicUrl('${a['file_url'] ?? ''}')}
      ];
    } catch (e) {
      debugPrint('Batch detail: $e');
      _failed = true;
    }
    if (mounted) setState(() => _loading = false);
  }

  void _preview(Json a) => showAttachmentPreview(
        context,
        url: a['file_url'] as String,
        contentType: a['content_type'] as String?,
        filename: a['filename'] as String?,
        title: t('expenses:batchReview.previewTitle'),
        uploadedBy: widget.expense['user_id'] as String?,
        expenseId: widget.expense['id'] as String,
      );

  Widget _item(String label, String value, {TextStyle style = twSmMedium, String? sub}) => Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: twSmMuted),
          Text(value, style: style),
          if (sub != null) Text(sub, style: twXsMuted),
        ]),
      );

  Widget _attachment(Json a) {
    final view = OutlinedButton.icon(
        onPressed: () => _preview(a),
        icon: const Icon(Icons.visibility_outlined, size: 16),
        label: Text(t('expenses:batchReview.view')));
    final name = Row(children: [
      _Thumb(a, widget.expense),
      const SizedBox(width: 12),
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${a['filename']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: twSmMedium),
          Text(formatDate(a['created_at']), style: twXsMuted),
        ]),
      ),
    ]);
    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(border: Border.all(color: AppColors.border), borderRadius: BorderRadius.circular(8)),
      child: isTight(context)
          ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [name, const SizedBox(height: 8), view])
          : Row(children: [Expanded(child: name), const SizedBox(width: 12), view]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final e = widget.expense;
    final category = '${e['category'] ?? ''}';
    final purpose = '${e['purpose'] ?? ''}';
    return WebCard(
      title: '${e['title']}',
      titleSize: 18,
      titleTrailing: IconButton(
          tooltip: t('expenses:batchReview.closeDetail'),
          onPressed: widget.onClose,
          icon: const Icon(Icons.close, size: 16)),
      headerExtra: '${e['transaction_number'] ?? ''}'.isEmpty
          ? null
          : Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text('#${e['transaction_number']}', style: twXsMuted.copyWith(fontFamily: 'monospace')),
            ),
      headerGap: 12,
      gap: 12,
      borderColor: AppColors.primary.withValues(alpha: 0.3),
      child: _loading
          ? LoadingView(label: t('expenses:batchReview.loadingDetails'))
          : _failed
              ? ErrorState(t('expenses:batchReview.loadDetailsFailed'), onRetry: _load)
              : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  _item(t('expenses:batchReview.employee'), '${e['user_name']}', sub: '${e['user_email']}'),
                  _item(widget.amountLabel, formatINR(toNum(e['total_amount'])),
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
                  Text(t('expenses:batchReview.status'), style: twSmMuted),
                  const SizedBox(height: 4),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: ExpenseBadge('${e['status']}', corrected: e['corrected'] == true, owner: false),
                  ),
                  const SizedBox(height: 16),
                  _item(widget.destinationLabel, '${e['destination'] ?? ''}'),
                  _item(widget.categoryLabel, category.isEmpty ? '—' : humanizeKey(category)),
                  _item(t('expenses:batchReview.date'), formatDate(e['trip_start'])),
                  if (purpose.isNotEmpty) _item(widget.purposeLabel, purpose, style: twSm),
                  ExpenseFieldsDisplay(
                      expenseId: e['id'] as String, organizationId: session.organizationId!, detail: false),
                  if (_lines.isNotEmpty) ...[
                    const Divider(height: 33),
                    Text(t('expenses:batchReview.lineItems'), style: twSmMedium),
                    for (final item in _lines)
                      Container(
                        margin: const EdgeInsets.only(top: 8),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        decoration: BoxDecoration(
                            border: Border.all(color: AppColors.border), borderRadius: BorderRadius.circular(6)),
                        child: Row(children: [
                          Expanded(
                              child: Text(
                                  '${item['category']} — ${'${item['description'] ?? ''}'.isEmpty ? '—' : item['description']}',
                                  style: twSm)),
                          const SizedBox(width: 8),
                          CappedValue(child: Text(formatINR(toNum(item['amount'])), style: twSmMedium)),
                        ]),
                      ),
                  ],
                  const Divider(height: 33),
                  Text(t('expenses:batchReview.receiptsTitle'), style: twSmMedium),
                  if (_attachments.isEmpty) Text(t('expenses:batchReview.noAttachments'), style: twSmMuted),
                  for (final a in _attachments) _attachment(a),
                ]),
    );
  }
}

class _Thumb extends StatefulWidget {
  const _Thumb(this.attachment, this.expense);
  final Json attachment, expense;

  @override
  State<_Thumb> createState() => _ThumbState();
}

class _ThumbState extends State<_Thumb> {
  late final bool _image = '${widget.attachment['content_type']}'.startsWith('image/');
  late final Future<LoadedFile?>? _file = _image
      ? loadAttachment(widget.attachment['file_url'] as String,
          uploadedBy: widget.expense['user_id'] as String?, expenseId: widget.expense['id'] as String)
      : null;

  @override
  Widget build(BuildContext context) {
    final icon = Icon(
        isPdfAttachment(widget.attachment['file_url'] as String, widget.attachment['content_type'] as String?)
            ? Icons.picture_as_pdf_outlined
            : Icons.insert_drive_file_outlined);
    return Container(
      width: 56,
      height: 56,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(color: AppColors.muted, borderRadius: BorderRadius.circular(4)),
      child: !_image
          ? icon
          : FutureBuilder<LoadedFile?>(
              future: _file,
              builder: (_, snap) => snap.data == null
                  ? const Icon(Icons.image_outlined)
                  : Image.memory(snap.data!.bytes,
                      fit: BoxFit.cover,
                      cacheWidth: 144,
                      errorBuilder: (_, _, _) => const Icon(Icons.image_outlined)),
            ),
    );
  }
}
