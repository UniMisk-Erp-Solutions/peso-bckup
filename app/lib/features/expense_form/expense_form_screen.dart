// Port of src/pages/ExpenseForm.tsx (employee view).
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;

import '../../core/db.dart';
import '../../core/session.dart' show session;
import '../../core/theme.dart';
import '../../widgets/ui.dart';
import '../expenses/batch_context.dart';
import '../expenses/web_ui.dart';
import 'draft_store.dart';
import 'expense_service.dart';
import 'field_config.dart';
import 'fields.dart';
import 'file_upload.dart';
import 'form_data.dart';
import 'microlink.dart';
import 'receipts.dart';
import 'tracking.dart';
import 'util.dart';

enum _Outcome { success, failure, unknown }

class ExpenseFormScreen extends StatefulWidget {
  const ExpenseFormScreen({super.key, this.expenseId, this.prefill});
  final String? expenseId;
  final Map<String, dynamic>? prefill;

  @override
  State<ExpenseFormScreen> createState() => _ExpenseFormScreenState();
}

class _ExpenseFormScreenState extends State<ExpenseFormScreen> {
  final String _userId = session.userId;
  final String _org = session.organizationId ?? '';
  late final _lifecycle = AppLifecycleListener(onPause: _persist, onInactive: _persist);
  Timer? _autosave;

  FormConfig _config = FormConfig();
  late final FieldsState _fields;

  String _title = '', _destination = '', _purpose = '', _category = '', _amount = '';
  DateTime _date = DateTime.now();

  final _registry = ReceiptRegistry();
  List<String> _urls = [];
  List<Attachment> _items = [];
  final _persisted = <String>{};

  String _clientSubmissionId = newUuid();
  String? _submissionKey, _draftKey, _status;
  List<String> _recommended = [];
  bool _showRecommended = true;
  Map<String, List<String>> _recents = {};
  Map<String, dynamic>? _batch;
  List<Map<String, dynamic>> _siblings = [];

  bool _loading = true, _ready = false, _suppressed = false, _saving = false, _uploading = false;
  bool _fieldsLoading = false, _fieldsError = false;
  bool _draftPreserved = false;
  int _fieldsGeneration = 0, _formVersion = 0;
  String _progress = '', _notice = '', _dateNotice = '';

  bool get _isEdit => widget.expenseId != null;
  String get _scope => widget.expenseId ?? 'new';
  bool get _memory => flag('expense_field_memory');
  bool get _customization => flag('allow_base_field_input_customization');
  num get _amountValue {
    final v = jsParseFloat(_amount.replaceAll(',', '.')) ?? 0;
    return v >= 0 ? v : 0;
  }

  bool get _billRequired => _amountValue > _config.threshold;
  bool get _billRequiredRounded => (_amountValue * 100).round() > (_config.threshold * 100).round();
  bool get _dateBlocked => _config.dateLocking && (_config.locksLoading || _config.locksError);

  void _set(VoidCallback fn) {
    if (mounted) setState(fn);
  }

  void _toast(String title, [String? message, bool error = false]) {
    if (mounted) showToast(context, title, message: message, error: error);
  }

  @override
  void initState() {
    super.initState();
    final conditional = flag('allow_conditional_dropdown_fields');
    _fields = FieldsState(
      _org,
      allowConditional: conditional,
      allowNested: conditional && flag('allow_nested_conditional_dropdown_fields'),
      onChanged: () => _set(() {}),
    );
    _lifecycle;
    _autosave = Timer.periodic(const Duration(seconds: 2), (_) => _persist());
    _init();
  }

  @override
  void dispose() {
    _persist();
    _autosave?.cancel();
    _lifecycle.dispose();
    _fields.dispose();
    super.dispose();
  }

  // ------------------------------------------------------------ loading

  Future<void> _init() async {
    _config = await loadFormConfig(_org);
    _set(() {});
    if (_memory) {
      recentValues(_org, _userId).then((v) => _set(() => _recents = v));
    }
    recommendedCategories(_org, _userId, _config.categories).then((v) => _set(() => _recommended = v));
    try {
      if (_isEdit) {
        if (!await _fetchExpense()) return;
        await _restoreDraft();
      } else {
        await _restoreDraft();
        if (widget.prefill != null) _applyPrefill(widget.prefill!);
      }
    } catch (e) {
      debugPrint('load expense: $e');
      _toast(t('common:error'), t('expenses:form.loadFailed'), true);
    }
    _set(() {
      _loading = false;
      _ready = true;
    });
  }

  Future<void> _reloadLocks() async {
    _set(() {
      _config.locksLoading = true;
      _config.locksError = false;
    });
    await _config.loadLocks(_org);
    _set(() {});
  }

  /// False when the expense cannot be edited and the screen is being left.
  Future<bool> _fetchExpense() async {
    final id = widget.expenseId!;
    final e = await db.from('expenses').select('*').eq('id', id).single();
    _status = e['status'] as String?;
    if (e['batch_id'] != null) {
      final batchId = e['batch_id'] as String;
      _batch = await soft<Map<String, dynamic>?>(
          db.from('expense_batches').select('id, label, line_count, total_amount, created_at').eq('id', batchId).maybeSingle());
      _siblings = await soft(db
              .from('expenses')
              .select('id, title, total_amount, status, transaction_number')
              .eq('batch_id', batchId)
              .order('created_at', ascending: true)) ??
          [];
    }
    if (e['user_id'] == _userId && !canOwnerEdit(_status)) {
      _toast(
          t('expenses:form.cannotEdit'),
          t(_status == 'approved' || _status == 'paid'
              ? 'expenses:form.cannotEditApproved'
              : 'expenses:form.cannotEditStatus'),
          true);
      _suppressed = true;
      if (mounted) context.go('/expenses/$id');
      return false;
    }
    _title = '${e['title'] ?? ''}';
    _destination = '${e['destination'] ?? ''}';
    _date = parseDate(e['trip_start']) ?? DateTime.now();
    _purpose = '${e['purpose'] ?? ''}';
    _amount = amountText(toNum(e['total_amount']));
    _category = '${e['category'] ?? ''}';

    var rows = await soft(db
            .from('expense_form_field_values')
            .select('template_id, field_value')
            .eq('expense_id', id)
            .eq('organization_id', _org)) ??
        [];
    if (rows.isEmpty) {
      rows = await soft(db.from('expense_form_field_values').select('template_id, field_value').eq('expense_id', id)) ?? [];
    }
    final values = <String, String>{
      for (final r in rows)
        if (r['template_id'] != null) r['template_id'] as String: '${r['field_value'] ?? ''}'
    };
    final branches = _fields.allowConditional ? await loadBranchValues(id, _org) : <String, String>{};

    final att = await soft(db.from('attachments').select('*').eq('expense_id', id).eq('organization_id', _org)) ?? [];
    final live = att.where((a) => a['deleted_at'] == null).toList()
      ..sort((a, b) => '${b['created_at']}'.compareTo('${a['created_at']}'));
    _items = [
      for (final a in live)
        Attachment(
          id: a['id'] as String,
          filename: '${a['filename'] ?? 'receipt'}',
          contentType: '${a['content_type'] ?? 'image/jpeg'}',
          url: '${a['file_url'] ?? ''}',
          size: toNum(a['file_size']).toInt(),
        ),
    ];
    _urls = [for (final a in _items) a.url];
    _persisted
      ..clear()
      ..addAll(_urls);
    for (final a in live) {
      final path = a['storage_path'] as String?;
      if (path != null) _registry.pathByUrl['${a['file_url']}'] = path;
    }
    _set(() => _formVersion++);
    if (_category.isNotEmpty) await _loadFields(values: values, branches: branches);
    return true;
  }

  Future<void> _loadFields({Map<String, String>? values, Map<String, String>? branches}) async {
    final generation = ++_fieldsGeneration;
    final category = _category;
    _fields
      ..fields = []
      ..values = {}
      ..branchValues = {};
    _fields.loader.reset();
    _set(() {
      _fieldsLoading = category.isNotEmpty;
      _fieldsError = false;
    });
    try {
      final list = await fetchCategoryFields(_org, category);
      if (generation != _fieldsGeneration || !mounted) return;
      _fields.values = values != null
          ? {...values}
          : {
              for (final f in list)
                if ('${f['template']['default_value'] ?? ''}'.isNotEmpty)
                  f['template']['id'] as String: '${f['template']['default_value']}'
                else if (f['template']['field_type'] == 'checkbox')
                  f['template']['id'] as String: 'false'
            };
      _fields.branchValues = {...?branches};
      _fields.fields = list;
      _fields.preload();
      _fields.reconcile();
    } catch (e) {
      debugPrint('fetch category fields: $e');
      if (generation == _fieldsGeneration) _fieldsError = true;
    }
    if (generation == _fieldsGeneration) _set(() => _fieldsLoading = false);
  }

  // ------------------------------------------------------------ drafts

  FormDraft _currentDraft() => FormDraft(
        title: _title,
        destination: _destination,
        date: _date,
        purpose: _purpose,
        amount: _amountValue,
        category: _category,
        formFieldValues: _fields.values,
        branchValues: _fields.branchValues,
        attachments: _urls,
        tempNames: _registry.tempNames.toList(),
        tempMeta: {..._registry.meta},
        clientSubmissionId: _clientSubmissionId,
      );

  Future<void> _persist({bool force = false}) async {
    if (!_ready || _suppressed || _org.isEmpty) return;
    final draft = _currentDraft();
    try {
      final saved = await saveDraft(_org, _userId, _scope, draft, force: force || draft.meaningful);
      if (saved && mounted && _notice.isEmpty) setState(() => _notice = 'saved');
    } catch (e) {
      debugPrint('draft save failed: $e');
      _set(() => _notice = 'failed');
    }
  }

  Future<void> _restoreDraft() async {
    final d = await loadDraft(_org, _userId, _scope);
    if (d == null) return;
    await _applyDraft(d);
    _notice = 'restored';
  }

  Future<void> _applyDraft(FormDraft d) async {
    _title = d.title;
    _destination = d.destination;
    _date = d.date;
    _purpose = d.purpose;
    _amount = amountText(d.amount);
    _category = d.category;
    _clientSubmissionId = d.clientSubmissionId ?? _clientSubmissionId;
    _urls = [...d.attachments];
    _registry.tempNames
      ..clear()
      ..addAll(d.tempNames)
      ..addAll(tempNamesFromUrls(_userId, d.attachments));
    _registry.meta
      ..clear()
      ..addAll(d.tempMeta);
    final byUrl = {for (final a in _items) a.url: a};
    _items = [
      for (final url in _urls)
        byUrl[url] ??
            () {
              final names = tempNamesFromUrls(_userId, [url]);
              final path = names.isNotEmpty ? names.first : url.split('?').first.split('/').last;
              final meta = _registry.meta[path];
              return Attachment(
                id: 'temp-restored-$path',
                filename: meta?.filename ?? (path.isEmpty ? 'receipt' : path),
                contentType: meta?.contentType ?? 'image/jpeg',
                url: url,
                size: meta?.fileSize ?? 0,
                storagePath: path,
              );
            }(),
    ];
    _set(() => _formVersion++);
    if (_category.isNotEmpty) await _loadFields(values: d.formFieldValues, branches: d.branchValues);
  }

  void _applyPrefill(Map<String, dynamic> p) {
    _title = '${p['title'] ?? ''}';
    _destination = '${p['destination'] ?? ''}';
    _purpose = '${p['purpose'] ?? ''}';
    _category = '${p['category'] ?? ''}';
    _amount = amountText(toNum(p['amount']));
    _date = parseDate(p['tripStart']) ?? DateTime.now();
    _urls = [];
    _items = [];
    _registry.clear();
    _formVersion++;
    if (_category.isNotEmpty) _loadFields(values: stringMap(p['customFields']), branches: {});
    WidgetsBinding.instance.addPostFrameCallback(
        (_) => _toast(t('expenses:localBackups.restoredTitle'), t('expenses:localBackups.restoredDescription')));
  }

  void _resetForm() {
    _clientSubmissionId = newUuid();
    _title = '';
    _destination = '';
    _purpose = '';
    _category = '';
    _amount = '';
    _date = DateTime.now();
    _urls = [];
    _items = [];
    _persisted.clear();
    _fieldsGeneration++;
    _fields
      ..fields = []
      ..values = {}
      ..branchValues = {};
    _fields.loader.reset();
    _set(() => _formVersion++);
  }

  Future<void> _clearForm() async {
    if (_loading || _saving) return;
    try {
      // Staging copies are retained; only the local tracking is cleared.
      _registry.clear();
      await clearDraft(_org, _userId, _scope);
      _notice = '';
      if (_isEdit) {
        _suppressed = true;
        _urls = [];
        _items = [];
        await _fetchExpense();
        await clearDraft(_org, _userId, _scope);
        _suppressed = false;
      } else {
        _resetForm();
      }
      _toast(t('expenses:form.clearFormDone'),
          t(_isEdit ? 'expenses:form.clearFormDoneEdit' : 'expenses:form.clearFormDoneNew'));
    } catch (e) {
      _suppressed = false;
      _toast(t('common:error'), t('expenses:form.clearFormFailed'), true);
    }
  }

  Future<void> _finishDraft() async {
    _suppressed = true;
    await clearDraft(_org, _userId, _scope);
  }

  Future<void> _cancel() async {
    await _finishDraft();
    if (mounted) context.go('/expenses');
  }

  // ------------------------------------------------------------ receipts

  void _onUploaded(Attachment a, bytes) {
    _registry.register(a, bytes, _userId);
    _set(() {
      _items = [a, ..._items];
      _urls = [..._urls, a.url];
    });
    _persist(force: true);
  }

  void _onRemoved(Attachment a) {
    _registry.remove(a, _userId);
    _persisted.remove(a.url);
    _set(() {
      _items = _items.where((x) => x.id != a.id).toList();
      _urls = _urls.where((u) => u != a.url).toList();
    });
    _persist(force: true);
  }

  /// Finalizes this session's temp uploads against the expense. Returns the file names handled.
  Future<List<String>> _moveTempFiles(String expenseId, {required bool requireAtLeastOne}) async {
    final manifest = finalizeManifest(_userId, _urls, _persisted, _registry.pathByUrl);
    if (manifest.isEmpty) {
      if (!requireAtLeastOne) return manifest;
      final rows = await soft(
          db.from('attachments').select('id').eq('expense_id', expenseId).eq('organization_id', _org).limit(1));
      if (rows != null && rows.isNotEmpty) return manifest;
      throw AppError(_urls.isNotEmpty
          ? 'Bill photos could not be linked to this expense. Please re-upload your receipts and try again.'
          : 'Bill photos are required for this expense. Please upload at least one receipt and try again.');
    }
    final (finalized, fallback) = await finalizeAndLink(
        expenseId: expenseId, org: _org, userId: _userId, manifest: manifest, registry: _registry);
    if (fallback > 0) {
      _toast(t('expenses:form.receiptsTempFallbackTitle'), t('expenses:form.receiptsTempFallback'));
    }
    if (finalized + fallback == 0) {
      throw AppError('Failed to attach uploaded bill photos. Please re-upload and try again.');
    }
    return manifest;
  }

  // ------------------------------------------------------------ validation

  /// The first problem as the website reports it, or null.
  Future<String?> _validate() async {
    final now = DateTime.now();
    final amount = _amountValue;
    if (_date.isAfter(DateTime(now.year, now.month, now.day, 23, 59, 59, 999))) {
      return t('expenses:form.validation.dateFuture');
    }
    if (amount <= 0) return t('expenses:form.validation.amountPositive');
    if (_category.isEmpty) return t('expenses:form.validation.categoryRequired');

    BaseFieldConfig f(String k) => translatedField(_config.fields, k);
    if (f('title').visible && f('title').required && _title.trim().isEmpty) return '${f('title').label} is required';
    if (f('destination').visible && f('destination').required && _destination.trim().isEmpty) {
      return t('expenses:form.fieldRequired', {'field': f('destination').label});
    }
    final locked = _config.lockMessage(_date);
    if (locked != null) return locked;

    for (final a in _fields.fields) {
      final tpl = a['template'] as Map;
      final value = _fields.values[tpl['id']] ?? '';
      if (isFieldRequired(a) && value.trim().isEmpty) return '${tpl['name']} is required';
      if (tpl['field_type'] == 'number' && value.isNotEmpty) {
        final n = jsParseFloat(value);
        if (n == null) return '${tpl['name']} must be a valid number';
        final rules = tpl['validation_rules'] is Map ? tpl['validation_rules'] as Map : const {};
        final min = rules['min'], max = rules['max'];
        if (min is num && n < min) return '${tpl['name']} must be at least ${jsNumStr(min)}';
        if (max is num && n > max) return '${tpl['name']} must be at most ${jsNumStr(max)}';
      }
    }

    if (_fields.allowConditional) {
      if (_fields.loader.hasError) {
        return 'Could not load additional field configuration for the selected option. Please retry before submitting.';
      }
      if (_unresolved) return 'Loading project information… please wait a moment and try submitting again.';
      final missing = missingBranchFields(
          _fields.loader.branches, _fields.values, _fields.branchValues, _fields.allowNested);
      if (missing.isNotEmpty) return 'Please complete: ${missing.join(', ')}';
    }

    if (_billRequiredRounded) {
      _registry.tempNames.addAll(tempNamesFromUrls(_userId, _urls));
      final message =
          'Bill photos are required for expenses above ₹${jsNumStr(_config.threshold)}. Please upload at least one receipt or bill before submitting.';
      if (!_isEdit && _urls.isEmpty && _registry.tempNames.isEmpty) return message;
      if (_isEdit && _urls.isEmpty) {
        try {
          final rows = await db
              .from('attachments')
              .select('id')
              .eq('expense_id', widget.expenseId!)
              .isFilter('deleted_at', null)
              .limit(1);
          if (rows.isEmpty) return message;
        } catch (_) {
          return 'Failed to verify attachments. Please try again or contact support.';
        }
      }
    }
    return null;
  }

  bool get _unresolved =>
      _fields.allowConditional &&
      _fields.fields.any((a) =>
          a['template']['field_type'] == 'select' &&
          !_fields.loader.isResolvedFor(a['template']['id'] as String, _fields.values[a['template']['id']]));

  // ------------------------------------------------------------ submission

  Map<String, dynamic> _expenseData() => {
        'title': _title,
        'destination': _destination,
        'trip_start': ymd(_date),
        'trip_end': ymd(_date),
        'purpose': _purpose,
        'amount': jsNum(_amountValue),
        'category': _category,
      };

  Map<String, dynamic> _columns() {
    final d = _expenseData();
    return {
      for (final k in ['title', 'destination', 'trip_start', 'trip_end', 'purpose', 'category']) k: d[k],
      'total_amount': d['amount'],
    };
  }

  Set<String> _visibleIds() => !_fields.allowConditional || _fields.loader.branches.isEmpty
      ? <String>{}
      : visibleBranchIds(_fields.loader.branches, _fields.values, _fields.branchValues, _fields.allowNested);

  List<Map<String, dynamic>> _payload() => customFieldPayload(
      templateValues: _fields.values, branchValues: _fields.branchValues, visibleIds: _visibleIds());

  Future<void> _saveFieldValues(String expenseId) async {
    final branches = _fields.allowConditional ? _fields.loader.branches : <OptionBranch>[];
    if (_fields.fields.isEmpty && branches.isEmpty) return;
    if (_unresolved) {
      throw AppError(
          'Could not load additional field configuration for the selected option. Please retry before submitting.');
    }
    try {
      await replaceFieldValues(expenseId, _org, _payload());
    } catch (e) {
      debugPrint('replace_expense_form_field_values: $e');
      throw AppError(
          'Your expense was not saved because the additional information could not be stored. Please try again.');
    }

    // Best-effort usage tracking, captured before the form is reset.
    final values = {..._fields.values};
    final branchValues = {..._fields.branchValues};
    final selects = [
      for (final a in _fields.fields)
        if (a['template']['field_type'] == 'select' && (values[a['template']['id']] ?? '').trim().isNotEmpty)
          a['template']['id'] as String,
    ];
    final branchSelects = [
      for (final b in branches)
        if (b.fieldType == 'select' && (branchValues[b.id] ?? '').trim().isNotEmpty) b.id,
    ];
    final base = {
      'category': _category,
      'title': _title,
      'destination': _destination,
      'purpose': _purpose,
      'amount': _amountValue == 0 ? '' : jsNumStr(_amountValue),
      'expense_date': ymd(_date),
    };
    final customization = _customization, memory = _memory, config = _config.fields;
    unawaited(() async {
      await Future.wait([
        for (final id in selects) trackOptionUsage(_org, _userId, id, 'template', values[id]!),
        for (final id in branchSelects) trackOptionUsage(_org, _userId, id, 'branch', branchValues[id]!),
      ]);
      if (customization) await trackBaseSelections(_org, _userId, config, base);
      if (memory) await recordRecentValues(expenseId);
    }());
  }

  void _phase(String key) => _set(() => _progress = t('expenses:progress.$key'));

  Future<_Outcome> _submitEdit() async {
    final id = widget.expenseId!;
    final status = _status;
    if (status == 'draft') unawaited(claimClientSubmissionId(id, newUuid()));
    _phase('saving');
    await updateExpense(id, _userId, _columns());
    _phase('savingReceipts');
    final required = _billRequired;
    await Future.wait([
      () async {
        await _moveTempFiles(id, requireAtLeastOne: required);
        await enforceAttachmentSize(id, _org);
      }(),
      _saveFieldValues(id),
    ]);
    unawaited(trackCategoryUsage(_org, _userId, _category));
    if (status == 'rejected' || status == 'draft') {
      _phase('submitting');
      await submitExpense(id, _userId);
    }
    final draft = _currentDraft();
    unawaited(keepSafetyCopy(org: _org, userId: _userId, sourceExpenseId: id, status: 'submitted', draft: draft));
    _toast(t('common:success'),
        t(status == 'rejected' ? 'expenses:form.toast.submitted' : 'expenses:form.toast.saved'));
    await _finishDraft();
    if (mounted) context.go('/expenses/$id');
    return _Outcome.success;
  }

  Future<_Outcome> _submitNew() async {
    _phase('preparing');
    final category = _category;
    final issues = await preflight(_org, category, _payload());
    if (issues.isNotEmpty) throw PreflightError(issues);
    await _persist(force: true);

    _phase('saving');
    final data = _columns();
    final resolved = await resolveOrCreateExpense(_org,
        clientSubmissionId: _clientSubmissionId, fields: data, dateLocking: _config.dateLocking);
    _draftPreserved = true;
    final id = resolved.expenseId;
    if (resolved.inRecycleBin) {
      _clientSubmissionId = newUuid();
      throw AppError(
          'This expense was moved to the Recycle Bin. Restore it from there, or press Submit again to create a new one.');
    }

    if (resolved.status == 'draft' || resolved.status == 'rejected') {
      _phase('savingReceipts');
      final required = _billRequired;
      Object? fieldError, attachError;
      await Future.wait([
        _saveFieldValues(id).catchError((Object e) {
          fieldError = e;
        }),
        () async {
          try {
            await _moveTempFiles(id, requireAtLeastOne: required);
            final count = await enforceAttachmentSize(id, _org);
            if (required && count == 0) {
              throw AppError(
                  'Bill photos could not be saved to this expense. Please re-upload your receipts and try again.');
            }
          } catch (e) {
            attachError = e;
          }
        }(),
      ]);
      if (attachError != null) {
        final draft = _currentDraft();
        unawaited(keepSafetyCopy(org: _org, userId: _userId, sourceExpenseId: id, status: 'draft', draft: draft));
        _registry.clear();
        await _finishDraft();
        _resetForm();
        _toast('Expense saved as draft',
            '${messageOf(attachError)} Open the expense to re-upload receipts and submit.', true);
        if (mounted) context.go('/expenses/$id');
        return _Outcome.success;
      }
      if (fieldError != null) throw fieldError!;
    }

    _phase('submitting');
    Future<String?> readStatus() async =>
        (await soft(db.from('expenses').select('status').eq('id', id).maybeSingle()))?['status'] as String?;
    var status = resolved.created ? 'draft' : await readStatus();
    if (status == 'draft' || status == 'rejected') status = await submitExpense(id, _userId);
    status ??= await readStatus();
    if (status == 'draft') {
      throw AppError('The expense is still a draft after submitting. Your draft was preserved; please try again.');
    }

    _clientSubmissionId = newUuid();
    unawaited(trackCategoryUsage(_org, _userId, category));
    final draft = _currentDraft();
    unawaited(keepSafetyCopy(org: _org, userId: _userId, sourceExpenseId: id, status: 'submitted', draft: draft));
    _registry.clear();
    await _finishDraft();
    _resetForm();
    _toast(t('common:success'), t('expenses:toast.submitted'));
    if (mounted) context.go('/expenses');
    return _Outcome.success;
  }

  /// The single-RPC path used by one organisation.
  Future<_Outcome> _submitAtomically() async {
    if (_unresolved) {
      throw AppError('Project details are still loading. Please wait a moment and submit again.');
    }
    final category = _category;
    final status = _status;
    var snapshot = buildSnapshot(
      idempotencyKey: _submissionKey ??= newUuid(),
      expenseId: widget.expenseId,
      title: _title,
      destination: _destination,
      tripDate: ymd(_date),
      category: category,
      amount: _amountValue,
      purpose: _purpose,
      fields: _fields.fields,
      values: _fields.values,
      branchValues: _fields.branchValues,
      branches: _fields.allowConditional ? _fields.loader.branches : [],
    );
    final required = _billRequired;
    final hasTemps = _registry.tempNames.isNotEmpty;
    final pending = hasTemps || _urls.isNotEmpty;
    final attachFirst = !_isEdit && required && pending;

    Future<void> linkBills(String id) async {
      _phase('savingReceipts');
      final moved = await _moveTempFiles(id, requireAtLeastOne: true);
      if (_org.isNotEmpty && (moved.isNotEmpty || !required)) await reconcileAttachments(id, _org, moved);
      await enforceAttachmentSize(id, _org);
    }

    _phase('saving');
    if (attachFirst) {
      final outcome = await saveAtomicDraft({...snapshot, 'idempotency_key': _draftKey ??= newUuid()});
      if (outcome is! Committed) {
        throw AppError(
            outcome is Rejected ? outcome.message : 'Your expense could not be saved. Nothing was submitted.');
      }
      final draftId = '${outcome.receipt['expense_id']}';
      await linkBills(draftId);
      snapshot = {...snapshot, 'expense_id': draftId, 'expected_revision': ?outcome.receipt['revision']};
    }
    final linkBefore = _isEdit && required && hasTemps && (status == 'draft' || status == 'rejected');
    if (linkBefore) {
      await linkBills(widget.expenseId!);
      _persisted.addAll(_urls);
    }

    _phase('submitting');
    final submittedEdit = _isEdit && status == 'submitted';
    final outcome = submittedEdit ? await updateAtomicSubmitted(snapshot) : await submitAtomic(snapshot);
    if (outcome is Rejected) throw AppError(outcome.message);
    if (outcome is! Committed) {
      _toast(
          'Submission not confirmed',
          'Your connection dropped and we could not confirm whether the expense was submitted. Reload before retrying so you do not submit it twice.',
          true);
      return _Outcome.failure;
    }
    final receipt = outcome.receipt;
    if (!submittedEdit) {
      final message = unsubmittedMessage(receipt);
      if (message != null) throw AppError(message);
    }
    final id = '${receipt['expense_id']}';

    if (!attachFirst && !linkBefore && pending) {
      try {
        await _moveTempFiles(id, requireAtLeastOne: false);
        await enforceAttachmentSize(id, _org);
      } catch (e) {
        _toast(
            submittedEdit
                ? 'Expense saved, but a receipt did not attach'
                : 'Expense submitted, but a receipt did not attach',
            messageOf(e),
            true);
      }
    }

    final mismatches = await verifyPersisted(receipt);
    if (!submittedEdit && mismatches.any((m) => m.startsWith('status is'))) throw AppError(notSubmittedMessage);
    if (mismatches.isNotEmpty) {
      _toast(
          'Submitted, but please verify',
          'The saved expense did not match what the server confirmed (${mismatches.join('; ')}). Please open it and check.',
          true);
    }

    _submissionKey = null;
    _draftKey = null;
    final draft = _currentDraft();
    unawaited(keepSafetyCopy(org: _org, userId: _userId, sourceExpenseId: id, status: 'submitted', draft: draft));
    _registry.clear();
    _persisted.clear();
    await _finishDraft();
    if (_isEdit) {
      _toast(t('expenses:toast.saved'));
      if (mounted) context.go('/expenses/$id');
    } else {
      _resetForm();
      _toast(t('expenses:toast.submitted'), 'Transaction ${receipt['transaction_number'] ?? ''}');
      if (mounted) context.go('/expenses');
    }
    return _Outcome.success;
  }

  bool _isDrop(Object e) =>
      e is! PostgrestException &&
      e is! AppError &&
      RegExp(r'socketexception|clientexception|failed host lookup|failed to fetch|network|connection', caseSensitive: false)
          .hasMatch('$e');

  bool _isSlow(Object e) =>
      const ['57014', '55P03', '502', '503', '504'].contains(codeOf(e)) ||
      RegExp(r'statement timeout|timeoutexception|timed out|bad gateway|service unavailable|gateway time', caseSensitive: false)
          .hasMatch('$e');

  String _failureMessage(Object e) {
    final message = messageOf(e);
    final all = '${codeOf(e)} $e';
    if (RegExp(r'jwt|not authenticated|invalid refresh token|session (has )?expired|session_not_found|refresh_token_not_found|28000|pgrst30',
            caseSensitive: false)
        .hasMatch(all)) {
      return 'Your session expired. Please sign in again and retry.';
    }
    final tail = _draftPreserved
        ? ' Your draft was preserved. Fix any highlighted fields and press Submit again - it will reuse the same expense.'
        : null;
    if (_isSlow(e)) {
      return 'The server took too long to respond. Nothing is lost.${tail ?? ' Please try again in a moment.'}';
    }
    if (_isDrop(e)) {
      return 'The connection dropped while submitting. Nothing is lost.${tail ?? ' Check your connection and try again.'}';
    }
    if (RegExp(r'required additional field|required fields are missing', caseSensitive: false).hasMatch(message)) {
      return 'Some required fields are missing.${tail ?? ''}';
    }
    if (message.contains('still a draft after submitting')) return 'The expense could not be submitted.${tail ?? ''}';
    return message;
  }

  Future<_Outcome> _runOnce({required bool last}) async {
    try {
      if (usesAtomicSubmission(_org)) return await _submitAtomically();
      return _isEdit ? await _submitEdit() : await _submitNew();
    } catch (e) {
      debugPrint('save expense failed: $e');
      if (!last && (_isDrop(e) || _isSlow(e))) return _Outcome.unknown;
      if (e is PreflightError) {
        _toast('Required fields are missing', e.message, true);
      } else if (e is DateLockedError || isDateLockDbError(e)) {
        _toast(t('common:error'), 'This expense date is closed for submission.', true);
      } else {
        final generic = _isDrop(e) ||
            _isSlow(e) ||
            RegExp(r'jwt|required additional field|still a draft|session', caseSensitive: false).hasMatch('$e');
        _toast(generic ? 'Submission failed' : t('common:error'), _failureMessage(e), true);
      }
      return _Outcome.failure;
    }
  }

  Future<void> _submit() async {
    if (_saving || _dateBlocked) return;
    setState(() {
      _saving = true;
      _draftPreserved = false;
    });
    try {
      _phase('preparing');
      final problem = await _validate();
      if (problem != null) {
        _toast(t('common:error'), problem, true);
        return;
      }
      if (await _runOnce(last: false) == _Outcome.unknown) {
        _set(() => _progress =
            'Checking your submission…\nThe connection was interrupted. Confirming with the server - please keep this screen open.');
        await Future<void>.delayed(const Duration(seconds: 1));
        await _runOnce(last: true);
      }
    } finally {
      _set(() {
        _saving = false;
        _progress = '';
      });
    }
  }

  // ------------------------------------------------------------ view

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final picked = await showDatePicker(
      context: context,
      initialDate: _date.isAfter(today) ? today : _date,
      firstDate: DateTime(1900),
      lastDate: today,
    );
    if (picked == null) return;
    final locked = _config.lockMessage(picked);
    if (locked != null) {
      _set(() => _dateNotice = locked);
      return _toast(t('common:error'), locked, true);
    }
    _set(() {
      _date = picked;
      _dateNotice = '';
    });
  }

  void _chooseCategory(String c) {
    if (c == _category) return;
    setState(() => _category = c);
    _loadFields();
  }

  Widget _baseField(String key, String value, ValueChanged<String> onChanged,
      {String? hint, int maxLines = 1, TextInputType? keyboardType}) {
    final c = translatedField(_config.fields, key);
    if (!c.visible) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        FieldLabel(c.label, required: c.required),
        BaseInput(
          key: ValueKey('$key-$_formVersion'),
          config: c,
          value: value,
          onChanged: (v) {
            setState(() => onChanged(v));
          },
          customization: _customization,
          org: _org,
          userId: _userId,
          hint: hint,
          maxLines: maxLines,
          keyboardType: keyboardType,
          suggestions: _memory ? _recents['system:$key'] ?? const [] : null,
        ),
      ]),
    );
  }

  Widget _batchCard() => BatchContextCard(batch: _batch!, siblings: _siblings, currentId: widget.expenseId!, edit: true);

  Widget _draftBanner() {
    final (icon, background, border, color) = switch (_notice) {
      'restored' => (Icons.rotate_left, Tw.amber50, Tw.amber200, Tw.amber950),
      'failed' => (Icons.error_outline, Tw.red50, Tw.red200, Tw.red950),
      _ => (Icons.check_circle_outline, Tw.emerald50, Tw.emerald200, Tw.emerald950),
    };
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Notice(
        background: background,
        border: border,
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(icon, size: 20, color: color),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(t('expenses:form.draft.${_notice}Title'), style: twSmMedium.copyWith(color: color)),
              Text(t('expenses:form.draft.${_notice}Hint'), style: twXs.copyWith(color: color)),
            ]),
          ),
        ]),
      ),
    );
  }

  Widget _recommendedBox() => Container(
        margin: const EdgeInsets.only(top: 12),
        padding: EdgeInsets.all(isTight(context) ? 10 : 16),
        decoration: BoxDecoration(
          gradient: const LinearGradient(colors: [Tw.blue50, Tw.indigo50]),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: Tw.blue200, width: 2),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('⭐ ${t('expenses:form.recommended.title')}',
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: Tw.blue900)),
          Text(t('expenses:form.recommended.subtitle'), style: twXs.copyWith(color: Tw.blue700)),
          const SizedBox(height: 12),
          if (_showRecommended) ...[
            Wrap(spacing: 8, runSpacing: 8, children: [for (final c in _recommended) _recommendedChip(c)]),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                style: TextButton.styleFrom(foregroundColor: Tw.blue700),
                onPressed: () => setState(() => _showRecommended = false),
                child: Text(t('expenses:form.recommended.hide'), style: twXs),
              ),
            ),
          ] else
            TextButton(
              style: TextButton.styleFrom(foregroundColor: Tw.blue700),
              onPressed: () => setState(() => _showRecommended = true),
              child: Text(t('expenses:form.recommended.show', {'count': _recommended.length}), style: twXs),
            ),
        ]),
      );

  Widget _recommendedChip(String c) {
    final selected = c == _category;
    return OutlinedButton(
      style: OutlinedButton.styleFrom(
        backgroundColor: selected ? Tw.blue600 : Tw.white,
        foregroundColor: selected ? Colors.white : Tw.blue900,
        side: BorderSide(color: selected ? Tw.blue600 : Tw.blue300),
        minimumSize: const Size(40, 40),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      ),
      onPressed: () => _chooseCategory(c),
      child: Text(c, textAlign: TextAlign.center),
    );
  }

  Widget _billsCard(String threshold) {
    final locale = _billRequired;
    final card = WebCard(
      title: t('expenses:form.bills.title'),
      headerExtra: locale
          ? Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text('* ${t('expenses:form.bills.requiredTag')}', style: twSm.copyWith(color: Tw.red500)),
            )
          : null,
      description: t(locale ? 'expenses:form.bills.descriptionRequired' : 'expenses:form.bills.descriptionOptional',
          {'amount': threshold}),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        FileUploadCard(
          expenseId: widget.expenseId,
          items: _items,
          required: _billRequired,
          onUploaded: _onUploaded,
          onRemoved: _onRemoved,
          onBeforePick: () => _persist(force: true),
          onBusy: (v) => _set(() => _uploading = v),
        ),
        if (!_billRequired) ...[
          const SizedBox(height: 16),
          Notice(
            background: Tw.blue50,
            border: Tw.blue200,
            child: Text(
                'ℹ️ ${t('expenses:form.bills.infoUnderThreshold', {
                      'threshold': threshold,
                      'current': formatINR(_amountValue)
                    })}',
                style: twSm.copyWith(color: const Color(0xFF1E40AF))),
          ),
        ],
        if (_billRequired && _urls.isNotEmpty) ...[
          const SizedBox(height: 16),
          Text('✓ ${t('expenses:form.bills.countUploaded', {'count': _urls.length})}',
              style: twSmMedium.copyWith(color: Tw.green600)),
        ],
        if (_billRequired && _urls.isEmpty) ...[
          const SizedBox(height: 16),
          Notice(
            background: Tw.yellow50,
            border: Tw.yellow200,
            child: Text('⚠️ ${t('expenses:form.bills.mustUpload', {'amount': threshold})}',
                style: twSm.copyWith(color: Tw.yellow800)),
          ),
        ],
      ]),
    );
    // Kept in the same wrapper either way, so the upload card keeps its state.
    return Opacity(opacity: _billRequired ? 1 : 0.75, child: card);
  }

  Widget _actionBar(bool rejected) {
    final submit = FilledButton.icon(
      style: const ButtonStyle(minimumSize: WidgetStatePropertyAll(Size(40, 44))),
      onPressed: _loading || _saving || _uploading || !_ready || _org.isEmpty || _dateBlocked ? null : _submit,
      icon: _saving
          ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
          : const Icon(Icons.send_outlined, size: 16),
      label: Text(
          _saving && _progress.isNotEmpty ? _progress : t(rejected ? 'expenses:form.resubmit' : 'expenses:form.submit'),
          textAlign: TextAlign.center),
    );
    final cancel = OutlinedButton(
      style: const ButtonStyle(minimumSize: WidgetStatePropertyAll(Size(40, 44))),
      onPressed: _saving ? null : _cancel,
      child: Text(t('common:cancel', null, 'Cancel')),
    );
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (_progress.isNotEmpty) ...[
        const LinearProgressIndicator(),
        Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Text(_progress, textAlign: TextAlign.center, style: twXsMuted)),
      ],
      if (isTight(context))
        ...[submit, const SizedBox(height: 8), cancel]
      else
        Row(children: [Expanded(child: submit), const SizedBox(width: 8), Expanded(child: cancel)]),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final rejected = _isEdit && _status == 'rejected';
    final kind = rejected ? 'Resubmit' : (_isEdit ? 'Edit' : 'New');
    final category = translatedField(_config.fields, 'category');
    final date = translatedField(_config.fields, 'expense_date');
    final locked = _config.lockMessage(_date);
    final threshold = formatINR(_config.threshold);
    return StickyBarPage(bar: _actionBar(rejected), children: [
      Text(t('expenses:form.description$kind'), textAlign: TextAlign.center, style: twSmMuted),
      const SizedBox(height: 16),
      if (_batch != null) _batchCard(),
      WebCard(
        title: t('expenses:form.title'),
        description: t('expenses:form.cardDescription'),
        centerHeader: true,
        headerExtra: _notice.isEmpty ? null : _draftBanner(),
        gap: 16,
        child: _loading
            ? Padding(
                padding: const EdgeInsets.symmetric(vertical: 48),
                child: Column(children: [
                  const CircularProgressIndicator(),
                  const SizedBox(height: 8),
                  Text(t(_isEdit ? 'expenses:form.draft.loadingExpense' : 'expenses:form.draft.loading'),
                      textAlign: TextAlign.center, style: twSmMuted),
                ]),
              )
            : AbsorbPointer(
                absorbing: _saving,
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  OutlinedButton.icon(
                    onPressed: _saving ? null : _clearForm,
                    icon: const Icon(Icons.rotate_left, size: 16),
                    label: Text(t('expenses:form.clearForm')),
                  ),
                  const SizedBox(height: 16),
                  if (category.visible) ...[
                    FieldLabel(category.label, required: category.required),
                    SelectField(
                      value: _category,
                      options: _customization && category.inputType == 'dropdown' && category.options.isNotEmpty
                          ? category.options
                          : _config.categories,
                      hint: t('expenses:form.selectCategory'),
                      searchHint: t('expenses:form.searchCategories'),
                      emptyText: t('expenses:form.noCategories'),
                      onChanged: _chooseCategory,
                    ),
                    if (_recommended.isNotEmpty) _recommendedBox(),
                    if (_config.categories.isEmpty) Text(t('expenses:form.noCategoriesUser'), style: twXsMuted),
                    const SizedBox(height: 16),
                  ],
                  if (_fieldsLoading)
                    Text(t('expenses:form.customFields.loadingAdditionalFields'), style: twSmMuted),
                  if (_fieldsError) ...[
                    Text(t('expenses:form.customFields.loadAdditionalFieldsError'),
                        style: twSm.copyWith(color: AppColors.destructive)),
                    TextButton(onPressed: _loadFields, child: Text(t('expenses:progress.retry'))),
                  ],
                  if (_fields.fields.isNotEmpty) ...[
                    Text(t('expenses:form.customFields.sectionTitle'), style: twSmMedium),
                    const SizedBox(height: 12),
                    KeyedSubtree(
                      key: ValueKey('custom-$_formVersion-$_fieldsGeneration'),
                      child: CustomFields(state: _fields, userId: _userId, recents: _memory ? _recents : null),
                    ),
                  ],
                  _baseField('title', _title, (v) => _title = v, hint: t('expenses:form.placeholders.title')),
                  _baseField('destination', _destination, (v) => _destination = v,
                      hint: t('expenses:form.placeholders.destination')),
                  if (date.visible) ...[
                    FieldLabel(date.label, required: date.required),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(alignment: Alignment.centerLeft),
                      onPressed: _dateBlocked ? null : _pickDate,
                      icon: const Icon(Icons.calendar_today_outlined, size: 16),
                      label: Text(longDate(_date), style: const TextStyle(fontWeight: FontWeight.w400)),
                    ),
                    if (_config.dateLocking && _config.locksLoading)
                      Text(t('expenses:dateLock.checking'), style: twXsMuted),
                    if (_config.dateLocking && _config.locksError) ...[
                      Text(t('expenses:dateLock.loadError'), style: twXs.copyWith(color: AppColors.destructive)),
                      Align(
                          alignment: Alignment.centerLeft,
                          child:
                              OutlinedButton(onPressed: _reloadLocks, child: Text(t('expenses:progress.retry')))),
                    ],
                    if (locked != null || _dateNotice.isNotEmpty)
                      Text(locked ?? _dateNotice, style: twXs.copyWith(color: AppColors.destructive)),
                    const SizedBox(height: 16),
                  ],
                  _baseField('purpose', _purpose, (v) => _purpose = v,
                      hint: t('expenses:form.placeholders.purpose'), maxLines: 3),
                  _baseField('amount', _amount, (v) => _amount = v,
                      hint: t('expenses:form.placeholders.amount'),
                      keyboardType: const TextInputType.numberWithOptions(decimal: true)),
                ]),
              ),
      ),
      if (!_loading) _billsCard(threshold),
    ]);
  }
}
