// Port of src/pages/ExpenseBatchForm.tsx.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/db.dart';
import '../../core/session.dart' show session;
import '../../core/theme.dart';
import '../../widgets/ui.dart';
import '../expenses/web_ui.dart';
import 'expense_service.dart';
import 'field_config.dart';
import 'fields.dart';
import 'file_upload.dart';
import 'form_data.dart';
import 'receipts.dart';
import 'tracking.dart';
import 'util.dart';

const _minLines = 2, _maxLines = 25;

class _Line {
  _Line(this.custom, {this.title = ''});
  final FieldsState custom;
  final String id = newUuid();
  String title, destination = '', category = '', purpose = '', amount = '';
  List<Attachment> receipts = [];

  num get amountValue {
    final v = jsParseFloat(amount.replaceAll(',', '.')) ?? 0;
    return v >= 0 ? v : 0;
  }
}

/// The custom fields of the categories in use, split into "once per batch" and "per line".
class _Plan {
  final shared = <String, Map<String, dynamic>>{}; // by template id
  final sharedCategories = <String, Set<String>>{};
  final perLine = <String, List<Map<String, dynamic>>>{}; // by category name
}

class BatchFormScreen extends StatefulWidget {
  const BatchFormScreen({super.key});

  @override
  State<BatchFormScreen> createState() => _BatchFormScreenState();
}

class _BatchFormScreenState extends State<BatchFormScreen> {
  final String _userId = session.userId;
  final String _org = session.organizationId ?? '';
  final _scroll = ScrollController();

  FormConfig _config = FormConfig();
  late final FieldsState _shared = _newFields();
  late List<_Line> _lines = [_newLine(), _newLine()];
  final _registry = ReceiptRegistry();
  List<Attachment> _sharedReceipts = [];
  _Plan _plan = _Plan();

  String _label = '', _sharedTitle = '', _sharedDestination = '', _clientBatchId = newUuid();
  DateTime _date = DateTime.now();
  num? _balance;
  List<String> _recommended = [];
  Map<String, List<String>> _recents = {};
  List<BatchLineResult>? _results;
  List<BatchLineSubmit> _submitted = [];

  int _step = 1, _planGeneration = 0, _version = 0;
  bool _loading = true, _planLoading = false, _planError = false, _busy = false, _uploading = false;

  bool get _memory => flag('expense_field_memory');
  bool get _customization => flag('allow_base_field_input_customization');
  bool get _perLineReceipts => _config.batchAttachmentMode != 'shared';
  num get _total => _lines.fold<num>(0, (s, l) => s + l.amountValue);
  bool _needsBill(num amount) => amount > _config.threshold;

  FieldsState _newFields() {
    final conditional = flag('allow_conditional_dropdown_fields');
    return FieldsState(
      _org,
      allowConditional: conditional,
      allowNested: conditional && flag('allow_nested_conditional_dropdown_fields'),
      onChanged: () => _set(() {}),
    );
  }

  _Line _newLine() => _Line(_newFields(), title: _sharedTitle);

  void _set(VoidCallback fn) {
    if (mounted) setState(fn);
  }

  void _toast(String title, [String? message, bool error = false]) {
    if (mounted) showToast(context, title, message: message, error: error);
  }

  @override
  void initState() {
    super.initState();
    _init();
  }

  @override
  void dispose() {
    _scroll.dispose();
    _shared.dispose();
    for (final l in _lines) {
      l.custom.dispose();
    }
    super.dispose();
  }

  Future<void> _init() async {
    var enabled = flag('allow_batch_expense_entry');
    if (!enabled) {
      enabled = await soft(db.rpc('get_organization_feature_enabled',
              params: {'p_organization_id': _org, 'p_feature_key': 'allow_batch_expense_entry'})) ==
          true;
    }
    if (!enabled) {
      _toast(
          'Not available',
          'Batch expense entry is not enabled for your organization. Ask your master admin to turn on “Allow batch expense entry”.',
          true);
      if (mounted) context.go('/expenses');
      return;
    }
    _config = await loadFormConfig(_org);
    final profile = await soft(db.from('profiles').select('balance').eq('user_id', _userId).maybeSingle());
    _balance = profile?['balance'] == null ? null : toNum(profile!['balance']);
    _set(() => _loading = false);
    recommendedCategories(_org, _userId, _config.categories, limit: 3).then((v) => _set(() => _recommended = v));
    if (_memory) recentValues(_org, _userId).then((v) => _set(() => _recents = v));
  }

  Future<void> _reloadLocks() async {
    _set(() => _config.locksLoading = true);
    await _config.loadLocks(_org);
    _set(() {});
  }

  // ------------------------------------------------------------ field plan

  Future<void> _loadPlan() async {
    final generation = ++_planGeneration;
    final used = {for (final l in _lines) if (l.category.isNotEmpty) l.category}.toList();
    _set(() {
      _planLoading = used.isNotEmpty;
      _planError = false;
    });
    final plan = _Plan();
    try {
      if (used.isNotEmpty) {
        final categories = await db
            .from('expense_categories')
            .select('id, name')
            .eq('organization_id', _org)
            .inFilter('name', used);
        final names = {for (final c in categories) c['id']: c['name'] as String};
        if (names.isNotEmpty) {
          final rows = await db
              .from('expense_category_form_fields')
              .select(
                  'id, category_id, required, display_order, show_on_submit, ask_once_per_batch, expense_form_field_templates (id, name, field_type, required, placeholder, help_text, options, show_on_submit, batch_entry_mode)')
              .eq('organization_id', _org)
              .inFilter('category_id', names.keys.cast<Object>().toList())
              .order('display_order', ascending: true);
          for (final r in rows) {
            final tpl = r['expense_form_field_templates'] as Map<String, dynamic>?;
            if (tpl == null || (r['show_on_submit'] ?? tpl['show_on_submit'] ?? true) != true) continue;
            final name = names[r['category_id']]!;
            final field = <String, dynamic>{...r, 'template': tpl};
            var mode = tpl['batch_entry_mode'];
            if (mode != 'once_per_batch' && mode != 'per_line') {
              mode = r['ask_once_per_batch'] == true ? 'once_per_batch' : 'per_line';
            }
            if (mode == 'once_per_batch') {
              plan.shared.putIfAbsent(tpl['id'] as String, () => field);
              (plan.sharedCategories[tpl['id'] as String] ??= {}).add(name);
            } else {
              (plan.perLine[name] ??= []).add(field);
            }
          }
        }
      }
    } catch (e) {
      debugPrint('batch field plan: $e');
      if (generation == _planGeneration) {
        _set(() {
          _planError = true;
          _planLoading = false;
        });
      }
      return;
    }
    if (generation != _planGeneration || !mounted) return;
    _plan = plan;
    _shared.fields = plan.shared.values.toList();
    _shared.preload();
    for (final l in _lines) {
      l.custom.fields = plan.perLine[l.category] ?? [];
      l.custom.preload();
    }
    _set(() => _planLoading = false);
  }

  void _setCategory(_Line l, String c) {
    if (c == l.category) return;
    l.category = c;
    l.custom
      ..fields = []
      ..values = {}
      ..branchValues = {};
    l.custom.loader.reset();
    setState(() {});
    _loadPlan();
  }

  void _addLine() {
    if (_lines.length >= _maxLines) return;
    setState(() => _lines = [..._lines, _newLine()]);
  }

  void _duplicate(int i) {
    if (_lines.length >= _maxLines) return;
    final from = _lines[i];
    final copy = _newLine()
      ..title = from.title
      ..destination = from.destination
      ..category = from.category
      ..purpose = from.purpose
      ..amount = from.amount;
    copy.custom
      ..values = {...from.custom.values}
      ..branchValues = {...from.custom.branchValues}
      ..fields = from.custom.fields;
    copy.custom.preload();
    setState(() => _lines = [..._lines.sublist(0, i + 1), copy, ..._lines.sublist(i + 1)]);
  }

  void _delete(_Line l) {
    if (_lines.length <= _minLines) return;
    for (final a in l.receipts) {
      _registry.remove(a, _userId);
    }
    setState(() => _lines = _lines.where((x) => x != l).toList());
    WidgetsBinding.instance.addPostFrameCallback((_) => l.custom.dispose());
    _loadPlan();
  }

  void _clearForm() {
    final old = _lines;
    _registry.clear();
    _shared
      ..fields = []
      ..values = {}
      ..branchValues = {};
    _shared.loader.reset();
    _planGeneration++;
    setState(() {
      _label = '';
      _sharedTitle = '';
      _sharedDestination = '';
      _date = DateTime.now();
      _lines = [_newLine(), _newLine()];
      _sharedReceipts = [];
      _plan = _Plan();
      _planLoading = false;
      _planError = false;
      _results = null;
      _step = 1;
      _version++;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final l in old) {
        l.custom.dispose();
      }
    });
    _toast(t('expenses:form.clearFormDone'), t('expenses:form.clearFormDoneNew'));
  }

  // ------------------------------------------------------------ validation

  BaseFieldConfig _field(String k) => translatedField(_config.fields, k);

  void _go(int step) {
    setState(() => _step = step);
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _next1() {
    final locked = _config.lockMessage(_date);
    if (locked != null) return _toast(t('common:error'), locked, true);
    if (_date.isAfter(DateTime.now())) return _toast('Validation', 'Expense date cannot be in the future.', true);
    final destination = _field('destination');
    if (destination.visible && destination.required && _sharedDestination.trim().isEmpty) {
      return _toast('Validation', '${destination.label} is required', true);
    }
    final title = _field('title');
    if (title.visible && title.required && _sharedTitle.trim().isEmpty) {
      return _toast('Validation', '${title.label} is required', true);
    }
    _go(2);
  }

  String? _lineProblem() {
    if (_lines.length < _minLines) return 'Add at least 2 expense lines.';
    if (_lines.length > _maxLines) return 'Maximum 25 lines per batch.';
    for (var i = 0; i < _lines.length; i++) {
      final l = _lines[i];
      final n = 'Line ${i + 1}';
      if (l.amountValue <= 0) return '$n: Amount must be greater than 0';
      final title = _field('title');
      if (title.visible && title.required && l.title.trim().isEmpty) return '$n: ${title.label} is required';
      if (l.category.isEmpty) {
        final label = _field('category').label;
        return '$n: ${label.isEmpty ? 'Category' : label} is required';
      }
      final purpose = _field('purpose');
      if (purpose.visible && purpose.required && l.purpose.trim().isEmpty) return '$n: ${purpose.label} is required';
    }
    for (var i = 0; i < _lines.length; i++) {
      final destination = _field('destination');
      if (destination.visible &&
          destination.required &&
          _lines[i].destination.trim().isEmpty &&
          _sharedDestination.trim().isEmpty) {
        return 'Line ${i + 1}: ${destination.label} is required';
      }
    }
    return null;
  }

  bool _lineBillsOk() {
    if (!_perLineReceipts) return true;
    for (var i = 0; i < _lines.length; i++) {
      if (_needsBill(_lines[i].amountValue) && _lines[i].receipts.isEmpty) {
        _toast('Bills required',
            'Line ${i + 1} requires a bill photo (amount above ${formatINR(_config.threshold)}).', true);
        return false;
      }
    }
    return true;
  }

  /// Shared answers are merged over each line's own, for every line whose category has the template.
  ({Map<String, String> values, Map<String, String> branches, List<OptionBranch> all}) _merged(_Line l) {
    final values = {...l.custom.values};
    final branches = {...l.custom.branchValues};
    final all = [...l.custom.loader.branches];
    for (final e in _plan.sharedCategories.entries) {
      if (!e.value.contains(l.category)) continue;
      final value = _shared.values[e.key];
      if (value != null) values[e.key] = value;
      for (final b in _shared.loader.branches) {
        if (!branchUnderTemplate(b, e.key, _shared.loader.branches)) continue;
        all.add(b);
        final v = _shared.branchValues[b.id];
        if (v != null) branches[b.id] = v;
      }
    }
    return (values: values, branches: branches, all: all);
  }

  String? _customProblem() {
    for (final f in _shared.fields) {
      final tpl = f['template'] as Map;
      if (isFieldRequired(f) && (_shared.values[tpl['id']] ?? '').trim().isEmpty) {
        return '"${tpl['name']}" is required for this batch';
      }
    }
    for (var i = 0; i < _lines.length; i++) {
      final l = _lines[i];
      final label = l.title.isNotEmpty ? l.title : (l.category.isNotEmpty ? l.category : 'Line ${i + 1}');
      final m = _merged(l);
      final missing = l.custom.allowConditional
          ? missingBranchFields(m.all, m.values, m.branches, l.custom.allowNested)
          : <String>[];
      if (missing.isNotEmpty) return 'Line "$label": complete ${missing.join(', ')}';
      for (final f in l.custom.fields) {
        final tpl = f['template'] as Map;
        if (isFieldRequired(f) && (l.custom.values[tpl['id']] ?? '').trim().isEmpty) {
          return 'Line "$label": "${tpl['name']}" is required';
        }
      }
    }
    return null;
  }

  /// Null when every selected option's configuration is loaded.
  Future<bool> _branchesReady() async {
    for (final state in [_shared, for (final l in _lines) l.custom]) {
      if (!state.allowConditional) return true;
      for (final f in state.fields) {
        final id = f['template']['id'] as String;
        final v = state.values[id] ?? '';
        if (f['template']['field_type'] != 'select' || v.isEmpty) continue;
        if (!state.loader.isResolvedFor(id, v)) await state.loader.select(id, v);
        if (!state.loader.isResolvedFor(id, v)) {
          _toast('Could not load additional fields',
              'Some conditional field configuration failed to load. Please retry before continuing.', true);
          return false;
        }
      }
      state.reconcile();
    }
    return true;
  }

  Future<void> _next2() async {
    final problem = _lineProblem();
    if (problem != null) return _toast('Validation', problem, true);
    if (!_lineBillsOk()) return;
    if (!await _branchesReady() || !mounted) return;
    final custom = _customProblem();
    if (custom != null) return _toast('Additional fields required', custom, true);
    _go(3);
  }

  // ------------------------------------------------------------ submit

  List<String> _temps(List<Attachment> list) =>
      [for (final a in list) ...[if (a.storagePath != null) a.storagePath!]];

  Future<void> _submit() async {
    if (_busy) return;
    final locked = _config.lockMessage(_date);
    if (locked != null) return _toast(t('common:error'), locked, true);
    if (_planError) {
      return _toast('Could not load additional fields',
          'Some conditional field configuration failed to load. Please retry before submitting.', true);
    }
    if (!_perLineReceipts &&
        _lines.any((l) => _needsBill(l.amountValue)) &&
        _sharedReceipts.isEmpty) {
      return _toast('Bills required',
          'Upload at least one receipt for this batch (required for amounts above ${formatINR(_config.threshold)}).', true);
    }
    if (!_lineBillsOk()) return;
    setState(() => _busy = true);
    try {
      if (!await _branchesReady()) return;
      final custom = _customProblem();
      if (custom != null) return _toast('Additional fields required', custom, true);

      final prepared = <BatchLineSubmit>[];
      for (final l in _lines) {
        final m = _merged(l);
        final purpose = l.purpose.trim();
        prepared.add(BatchLineSubmit(
          title: l.title,
          amount: l.amountValue,
          category: l.category.isEmpty ? 'other' : l.category,
          destination: l.destination.trim().isNotEmpty
              ? l.destination
              : (_sharedDestination.trim().isNotEmpty ? _sharedDestination : '—'),
          purpose: purpose.isEmpty ? null : purpose,
          tempReceipts: _temps(l.receipts),
          formFieldValues: m.values.isEmpty ? null : m.values,
          branchValues: m.branches.isEmpty ? null : m.branches,
          visibleIds: visibleBranchIds(m.all, m.values, m.branches, l.custom.allowNested).toList(),
        ));
      }
      _submitted = prepared;
      final results = await submitBatch(
        userId: _userId,
        expenseDate: ymd(_date),
        sharedDestination: _sharedDestination,
        label: _label,
        lines: prepared,
        sharedReceipts: !_perLineReceipts,
        sharedTemps: _temps(_sharedReceipts),
        meta: _registry.meta,
        clientBatchId: _clientBatchId,
      );
      _afterSubmit(results);
    } catch (e) {
      _toast('Error', e is DateLockedError || isDateLockDbError(e) ? DateLockedError().message : messageOf(e), true);
    } finally {
      _set(() => _busy = false);
    }
  }

  void _afterSubmit(List<BatchLineResult> results) {
    final lines = _submitted;
    final ok = results.where((r) => r.ok).toList();
    final config = _config.fields;
    final conditional = _shared.allowConditional;
    for (final r in ok) {
      final l = lines[r.index];
      unawaited(() async {
        await trackSelectionsForCategory(
            _org, _userId, l.category, l.formFieldValues ?? {}, l.branchValues ?? {}, conditional);
        if (_customization) {
          await trackBaseSelections(_org, _userId, config, {
            'category': l.category,
            'title': l.title,
            'destination': l.destination,
            'purpose': l.purpose ?? '',
            'amount': jsNumStr(l.amount),
          });
        }
        if (_memory && r.expenseId != null) await recordRecentValues(r.expenseId!);
      }());
    }
    _toast('Batch submitted', '${ok.length} of ${results.length} expenses submitted.');
    if (ok.length == results.length) {
      _clientBatchId = newUuid();
      _registry.clear();
    }
    _set(() => _results = results);
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  // ------------------------------------------------------------ view

  Widget _receipts(List<Attachment> items, void Function(List<Attachment>) update, Object key, bool required) =>
      FileUploadCard(
        key: ValueKey('upload-$key-$_version'),
        expenseId: null,
        items: items,
        required: required,
        onUploaded: (a, bytes) {
          _registry.register(a, bytes, _userId);
          update([a]);
        },
        onRemoved: (a) {
          _registry.remove(a, _userId);
          update([a]);
        },
        onBusy: (v) => _set(() => _uploading = v),
      );

  Widget _labelled(String label, Widget input, {bool required = false}) => Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          FieldLabel(label, required: required),
          input,
        ]),
      );

  Widget _base(String key, String label, bool required, String value, ValueChanged<String> onChanged, Object id,
          {String? hint, int maxLines = 1, TextInputType? keyboardType}) =>
      _labelled(
        label,
        BaseInput(
          key: ValueKey('$key-$id-$_version'),
          config: _field(key),
          value: value,
          onChanged: (v) => setState(() => onChanged(v)),
          customization: _customization,
          org: _org,
          userId: _userId,
          hint: hint,
          maxLines: maxLines,
          keyboardType: keyboardType,
          suggestions: _memory ? _recents['system:$key'] ?? const [] : null,
        ),
        required: required,
      );

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
        context: context, initialDate: _date, firstDate: DateTime(1900), lastDate: DateTime(now.year, now.month, now.day));
    if (picked == null) return;
    final locked = _config.lockMessage(picked);
    if (locked != null) return _toast(t('common:error'), locked, true);
    _set(() => _date = picked);
  }

  Widget _clearButton() => Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: OutlinedButton.icon(
          onPressed: _busy ? null : _clearForm,
          icon: const Icon(Icons.rotate_left, size: 16),
          label: Text(t('expenses:form.clearForm')),
        ),
      );

  /// Back/Next row: apart on one line, wrapping when they do not fit.
  Widget _footer(Widget left, Widget right) => Padding(
        padding: const EdgeInsets.only(top: 16),
        child: Wrap(alignment: WrapAlignment.spaceBetween, spacing: 8, runSpacing: 8, children: [left, right]),
      );

  Widget _box(Widget child, {Color? color}) => Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
            color: color ?? AppColors.muted.withValues(alpha: 0.2),
            border: Border.all(color: AppColors.border),
            borderRadius: BorderRadius.circular(8)),
        child: child,
      );

  Widget _heading(String s) => Text(s.toUpperCase(),
      style: twXsMuted.copyWith(fontWeight: FontWeight.w600, letterSpacing: 0.3));

  List<Widget> _step1() {
    final title = _field('title'), date = _field('expense_date'), destination = _field('destination');
    final blocked = _config.dateLocking && (_config.locksLoading || _config.locksError);
    return [
      WebCard(
        title: t('expenses:batch.sharedDetails'),
        description: t('expenses:batch.sharedDetailsDescription'),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _clearButton(),
          _labelled(
            t('expenses:batch.batchLabel'),
            BoundTextField(
              key: ValueKey('label-$_version'),
              value: _label,
              hint: t('expenses:batch.batchLabelPlaceholder'),
              onChanged: (v) => _label = v,
            ),
          ),
          if (title.visible)
            _base('title', '${title.label}${title.required ? '' : ' (same for all expenses)'}', title.required,
                _sharedTitle, (v) {
              _sharedTitle = v;
              for (final l in _lines) {
                l.title = v;
              }
            }, 'shared', hint: t('expenses:form.placeholders.title')),
          _labelled(
            date.label,
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(alignment: Alignment.centerLeft),
              onPressed: blocked ? null : _pickDate,
              icon: const Icon(Icons.calendar_today_outlined, size: 16),
              label: Text(longDate(_date), style: const TextStyle(fontWeight: FontWeight.w400)),
            ),
            required: date.required,
          ),
          if (_config.dateLocking && _config.locksLoading) Text(t('expenses:dateLock.checking'), style: twXsMuted),
          if (_config.dateLocking && _config.locksError) ...[
            Text(t('expenses:dateLock.loadError'), style: twXs.copyWith(color: AppColors.destructive)),
            Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton(onPressed: _reloadLocks, child: Text(t('expenses:progress.retry')))),
          ],
          if (_config.lockMessage(_date) != null)
            Text(_config.lockMessage(_date)!, style: twXs.copyWith(color: AppColors.destructive)),
          if (destination.visible)
            _base(
                'destination',
                '${destination.label}${destination.required ? '' : ' (default for all lines)'}',
                destination.required,
                _sharedDestination,
                (v) => _sharedDestination = v,
                'shared',
                hint: t('expenses:form.placeholders.destination')),
          _footer(
            OutlinedButton(onPressed: () => context.go('/expenses'), child: Text(t('common:cancel', null, 'Cancel'))),
            FilledButton.icon(
                iconAlignment: IconAlignment.end,
                onPressed: blocked ? null : _next1,
                icon: const Icon(Icons.chevron_right, size: 16),
                label: Text(t('common:next', null, 'Next'))),
          ),
        ]),
      ),
    ];
  }

  /// BatchLineReceiptSection: caption, upload card and the status line.
  List<Widget> _billPhotos(List<Attachment> items, bool required, int count, Object key,
          void Function(List<Attachment>) update) =>
      [
        Text.rich(TextSpan(text: 'Bill photos', style: twSmMedium, children: [
          TextSpan(
              text: required ? ' * Required' : ' (optional)',
              style: TextStyle(fontWeight: FontWeight.w400, color: required ? Tw.red500 : AppColors.mutedForeground)),
        ])),
        const SizedBox(height: 4),
        Text(
            required
                ? 'Required for amounts above ${formatINR(_config.threshold)}.'
                : 'Optional for amounts up to ${formatINR(_config.threshold)}.',
            style: twXsMuted),
        const SizedBox(height: 8),
        _receipts(items, update, key, required),
        if (required && count > 0)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text('✓ $count bill photo${count > 1 ? 's' : ''} uploaded',
                style: twXs.copyWith(color: Tw.green600, fontWeight: FontWeight.w500)),
          ),
        if (required && count == 0)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Notice(
              background: Tw.amber50,
              border: Tw.amber200,
              child: Text('Upload at least one bill for amounts above ${formatINR(_config.threshold)}.',
                  style: twXs.copyWith(color: const Color(0xFF92400E))),
            ),
          ),
      ];

  Widget _lineCard(int i) {
    final l = _lines[i];
    final destination = _field('destination'), purpose = _field('purpose'), amount = _field('amount');
    return KeyedSubtree(
      key: ValueKey(l.id),
      child: _box(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(child: Text('${t('expenses:batch.line')} ${i + 1}', style: twSmMedium)),
          IconButton(
              tooltip: 'Duplicate',
              icon: const Icon(Icons.copy_outlined, size: 16),
              onPressed: _lines.length >= _maxLines ? null : () => _duplicate(i)),
          IconButton(
              tooltip: t('expenses:batch.removeLine'),
              icon: const Icon(Icons.delete_outline, size: 16),
              onPressed: _lines.length <= _minLines ? null : () => _delete(l)),
        ]),
        if (_field('category').visible)
          _labelled(
            _field('category').label,
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              SelectField(
                value: l.category,
                options: _config.categories,
                hint: t('expenses:form.selectCategory'),
                searchHint: t('expenses:form.searchCategories'),
                emptyText: t('expenses:form.noCategories'),
                onChanged: (c) => _setCategory(l, c),
              ),
              if (_recommended.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Wrap(spacing: 8, runSpacing: 4, children: [
                    for (final c in _recommended)
                      ChoiceChip(
                          label: Text(c, softWrap: true),
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                          selected: c == l.category,
                          onSelected: (_) => _setCategory(l, c)),
                  ]),
                ),
            ]),
            required: _field('category').required,
          ),
        if (l.custom.fields.isNotEmpty) CustomFields(state: l.custom, userId: _userId, recents: _memory ? _recents : null),
        if (_field('title').visible)
          Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text(_field('title').label, style: twXsMuted.copyWith(fontWeight: FontWeight.w500)),
              const SizedBox(height: 4),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                    color: AppColors.muted.withValues(alpha: 0.5),
                    border: Border.all(color: AppColors.border),
                    borderRadius: BorderRadius.circular(6)),
                child: Text(_sharedTitle.isEmpty ? '—' : _sharedTitle,
                    style: _sharedTitle.isEmpty ? twSmMuted : twSm),
              ),
            ]),
          ),
        _base('amount', '${amount.label} (₹)', true, l.amount, (v) => l.amount = v, l.id,
            hint: t('expenses:form.placeholders.amount'),
            keyboardType: const TextInputType.numberWithOptions(decimal: true)),
        if (destination.visible && _sharedDestination.trim().isEmpty)
          _base('destination', destination.label, destination.required, l.destination, (v) => l.destination = v, l.id,
              hint: t('expenses:form.placeholders.destination')),
        if (purpose.visible)
          _base('purpose', purpose.label, purpose.required, l.purpose, (v) => l.purpose = v, l.id,
              hint: t('expenses:form.placeholders.purpose'), maxLines: 2),
        if (_perLineReceipts) ...[
          const Divider(height: 17),
          ..._billPhotos(l.receipts, _needsBill(l.amountValue), l.receipts.length, l.id, (changed) {
            final a = changed.single;
            _set(() => l.receipts = l.receipts.any((x) => x.id == a.id)
                ? l.receipts.where((x) => x.id != a.id).toList()
                : [...l.receipts, a]);
          }),
        ],
      ])),
    );
  }

  List<Widget> _step2() => [
        WebCard(
          title: 'Expense lines',
          description: 'Add 2–25 expenses — verify in card or table view',
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            _clearButton(),
            if (_lines.any((l) => l.category.trim().isNotEmpty)) ...[
              _heading('Batch Information'),
              Text('These fields apply to all lines in this batch', style: twXsMuted),
              const SizedBox(height: 16),
            ],
            if (_planError) ...[
              Notice(
                background: AppColors.destructive.withValues(alpha: 0.05),
                border: AppColors.destructive.withValues(alpha: 0.25),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Could not load the expense form configuration. Retry before submitting.',
                      style: twSm.copyWith(color: AppColors.destructive)),
                  const SizedBox(height: 8),
                  OutlinedButton(onPressed: _loadPlan, child: Text(t('expenses:progress.retry'))),
                ]),
              ),
              const SizedBox(height: 16),
            ],
            if (_shared.fields.isNotEmpty)
              Container(
                margin: const EdgeInsets.only(bottom: 16),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                    color: AppColors.primary.withValues(alpha: 0.05),
                    border: Border.all(color: AppColors.primary.withValues(alpha: 0.25)),
                    borderRadius: BorderRadius.circular(6)),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Text(
                      'Shared for all "${_plan.sharedCategories.values.expand((s) => s).toSet().join(', ')}" lines in this batch (answer once)',
                      style: twXs.copyWith(color: AppColors.primary, fontWeight: FontWeight.w500)),
                  const SizedBox(height: 8),
                  CustomFields(state: _shared, userId: _userId, recents: _memory ? _recents : null),
                ]),
              ),
            _heading('Individual Expenses'),
            const SizedBox(height: 8),
            for (var i = 0; i < _lines.length; i++) _lineCard(i),
            OutlinedButton.icon(
              onPressed: _lines.length >= _maxLines ? null : _addLine,
              icon: const Icon(Icons.add, size: 16),
              label: Text(t('expenses:batch.addLine')),
            ),
            _footer(
              OutlinedButton.icon(
                  onPressed: () => _go(1),
                  icon: const Icon(Icons.chevron_left, size: 16),
                  label: Text(t('common:back', null, 'Back'))),
              FilledButton.icon(
                iconAlignment: IconAlignment.end,
                onPressed: _planLoading || _planError || _uploading ? null : _next2,
                icon: const Icon(Icons.chevron_right, size: 16),
                label: Text(_planLoading ? t('expenses:loadingFields') : 'Review'),
              ),
            ),
          ]),
        ),
      ];

  List<Widget> _step3() {
    final maxAmount = _lines.fold<num>(0, (m, l) => l.amountValue > m ? l.amountValue : m);
    final purposeShown = _field('purpose').visible;
    return [
      WebCard(
        title: 'Review and submit',
        description: '${_lines.length} expenses · Total ${formatINR(_total)}',
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _clearButton(),
          if (_balance != null && _total > _balance!) ...[
            Notice(
              background: Tw.amber50,
              border: Tw.amber200,
              child: Text(
                  'Your balance (${formatINR(_balance!)}) is less than this batch total. Submission is allowed; approval may require a balance top-up.',
                  style: twSm.copyWith(color: Tw.amber900)),
            ),
            const SizedBox(height: 16),
          ],
          for (var i = 0; i < _lines.length; i++)
            _box(Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('${i + 1}. ${_lines[i].title}', style: twSmMedium),
                  Text(_lines[i].category.isEmpty ? '—' : _lines[i].category, style: twXsMuted),
                  if (purposeShown && _lines[i].purpose.trim().isNotEmpty)
                    Text(_lines[i].purpose, maxLines: 1, overflow: TextOverflow.ellipsis, style: twXsMuted),
                ]),
              ),
              const SizedBox(width: 8),
              CappedValue(
                  child: Text(formatINR(_lines[i].amountValue),
                      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600))),
            ])),
          if (!_perLineReceipts) ...[
            const Divider(height: 33),
            ..._billPhotos(_sharedReceipts, _needsBill(maxAmount), _sharedReceipts.length, 'shared', (changed) {
              final a = changed.single;
              _set(() => _sharedReceipts = _sharedReceipts.any((x) => x.id == a.id)
                  ? _sharedReceipts.where((x) => x.id != a.id).toList()
                  : [..._sharedReceipts, a]);
            }),
            const SizedBox(height: 8),
            Text('Shared bill for lines above the attachment threshold (same rules as single expenses).',
                style: twXsMuted),
          ],
          if (_busy) ...[
            const SizedBox(height: 16),
            const LinearProgressIndicator(),
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(t('expenses:progress.batchSubmitting'), textAlign: TextAlign.center, style: twSmMuted),
            ),
          ],
          _footer(
            OutlinedButton.icon(
                onPressed: _busy ? null : () => _go(2),
                icon: const Icon(Icons.chevron_left, size: 16),
                label: Text(t('common:back', null, 'Back'))),
            FilledButton.icon(
              onPressed: _busy || _uploading ? null : _submit,
              icon: const Icon(Icons.send_outlined, size: 16),
              label: Text(_busy ? 'Submitting…' : 'Submit ${_lines.length} expenses'),
            ),
          ),
        ]),
      ),
    ];
  }

  List<Widget> _resultView() {
    final results = _results!;
    final ok = results.where((r) => r.ok).length;
    final failed = results.length - ok;
    return [
      WebCard(
        title: 'Submission results',
        description: '$ok succeeded, $failed failed',
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (failed > 0) ...[
            Notice(
              background: Tw.amber50,
              border: Tw.amber300,
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(
                    '$failed line(s) were saved as drafts and not submitted. Retrying reuses those drafts - already submitted lines are not created again.',
                    style: twSm.copyWith(color: Tw.amber900)),
                const SizedBox(height: 8),
                FilledButton(onPressed: _busy ? null : _submit, child: Text(_busy ? 'Retrying…' : 'Retry failed lines')),
              ]),
            ),
            const SizedBox(height: 16),
          ],
          for (final r in results)
            _box(
                color: Tw.white,
                Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        Text('${t('expenses:batch.line')} ${r.index + 1}', style: twSmMedium),
                        if (r.ok)
                          WebBadge('Submitted',
                              background: Tw.green100, foreground: Tw.green800, border: Tw.green100)
                        else
                          Text(r.error ?? '', style: twSm.copyWith(color: const Color(0xFFDC2626))),
                      ]),
                  if (r.transactionNumber != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text('#${r.transactionNumber}', style: twXsMuted.copyWith(fontFamily: 'monospace')),
                    ),
                  if (r.ok && r.expenseId != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Wrap(spacing: 8, runSpacing: 4, children: [
                        OutlinedButton(
                            onPressed: () => context.go('/expenses/${r.expenseId}'),
                            child: Text(t('expenses:batch.results.view'))),
                        OutlinedButton(
                            onPressed: () => context.go('/expenses/${r.expenseId}/edit'),
                            child: Text(t('expenses:batch.results.edit'))),
                      ]),
                    ),
                ])),
          const SizedBox(height: 4),
          FilledButton(onPressed: () => context.go('/expenses'), child: const Text('Back to my expenses')),
        ]),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return AppPage(children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 48),
          child: Text(t('expenses:batch.loadingForm'), textAlign: TextAlign.center, style: twSmMuted),
        ),
      ]);
    }
    return AppPage(controller: _scroll, children: [
      Text(
          t('expenses:batch.stepDescription',
              {'step': _results != null ? t('expenses:batch.stepComplete') : _step}),
          textAlign: TextAlign.center,
          style: twSmMuted),
      const SizedBox(height: 24),
      if (_results != null)
        ..._resultView()
      else
        ...switch (_step) { 1 => _step1(), 2 => _step2(), _ => _step3() },
    ]);
  }
}
