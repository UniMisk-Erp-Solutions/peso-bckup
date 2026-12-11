// Inputs: ports of BaseExpenseFieldInput, CategoryFormFieldsSection, SearchableSelect and
// RecentValueTextInput.
import 'dart:convert';

import 'package:flutter/material.dart';

import '../../core/db.dart';
import '../../core/i18n.dart';
import '../../core/theme.dart';
import 'field_config.dart';
import 'tracking.dart';
import 'util.dart';

List<String> _templateOptions(Object? raw) {
  var v = raw;
  if (raw is String) {
    try {
      v = jsonDecode(raw);
    } catch (_) {
      return const [];
    }
  }
  return v is List ? v.map((e) => '$e').toList() : const [];
}

bool isFieldRequired(Map<String, dynamic> f) => (f['required'] ?? f['template']?['required']) == true;

/// The visible custom field assignments of a category, each with its template under `template`.
Future<List<Map<String, dynamic>>> fetchCategoryFields(String org, String category) async {
  if (category.isEmpty) return [];
  final cat =
      await db.from('expense_categories').select('id').eq('organization_id', org).eq('name', category).maybeSingle();
  if (cat == null) return [];
  final data = await db
      .from('expense_category_form_fields')
      .select('*, expense_form_field_templates(*)')
      .eq('organization_id', org)
      .eq('category_id', cat['id'] as Object)
      .order('display_order', ascending: true);
  return [
    for (final r in data)
      if (r['expense_form_field_templates'] != null &&
          (r['show_on_submit'] ?? r['expense_form_field_templates']['show_on_submit'] ?? true) == true)
        {...r, 'template': r['expense_form_field_templates']},
  ];
}

/// Fields, their answers and the conditional branches for one section of a form.
class FieldsState {
  FieldsState(this.organizationId, {required this.allowConditional, required this.allowNested, required this.onChanged})
      : loader = OptionBranches(organizationId) {
    loader.addListener(_onBranches);
  }

  final String organizationId;
  final bool allowConditional, allowNested;
  final VoidCallback onChanged;
  final OptionBranches loader;

  List<Map<String, dynamic>> fields = [];
  Map<String, String> values = {};
  Map<String, String> branchValues = {};

  void _onBranches() {
    reconcile();
    onChanged();
  }

  void reconcile() {
    final next = reconcileBranchValues(
      fields: fields,
      values: values,
      branchValues: branchValues,
      loader: loader,
      allowConditional: allowConditional,
      allowNested: allowNested,
    );
    if (next != null) branchValues = next;
  }

  bool _isSelect(String templateId) =>
      fields.any((f) => f['template']['id'] == templateId && f['template']['field_type'] == 'select');

  /// Loads the branches of every select field that already has a value.
  void preload() {
    if (!allowConditional) return;
    for (final f in fields) {
      final id = f['template']['id'] as String;
      final v = values[id] ?? '';
      if (f['template']['field_type'] == 'select' && v.isNotEmpty) loader.select(id, v);
    }
  }

  void setValue(String templateId, String v) {
    values = {...values, templateId: v};
    if (allowConditional && _isSelect(templateId)) {
      loader.select(templateId, v);
    } else {
      reconcile();
    }
    onChanged();
  }

  void setBranch(OptionBranch b, String v) {
    branchValues = {...branchValues, b.id: v};
    if (b.fieldType == 'select') {
      branchValues = initialBranchValues(loader.branches, values, allowNested, branchValues);
    }
    onChanged();
  }

  void dispose() {
    loader.removeListener(_onBranches);
    loader.dispose();
  }
}

class FieldLabel extends StatelessWidget {
  const FieldLabel(this.text, {super.key, this.required = false});
  final String text;
  final bool required;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text(required ? '$text *' : text, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
      );
}

/// A text field whose content follows [value].
class BoundTextField extends StatefulWidget {
  const BoundTextField({
    super.key,
    required this.value,
    required this.onChanged,
    this.hint,
    this.maxLines = 1,
    this.keyboardType,
    this.suggestions = const [],
    this.enabled = true,
  });
  final String value;
  final ValueChanged<String> onChanged;
  final String? hint;
  final int maxLines;
  final TextInputType? keyboardType;
  final List<String> suggestions;
  final bool enabled;

  @override
  State<BoundTextField> createState() => _BoundTextFieldState();
}

class _BoundTextFieldState extends State<BoundTextField> {
  late final _controller = TextEditingController(text: widget.value);
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (mounted) setState(() {});
    });
  }

  @override
  void didUpdateWidget(BoundTextField old) {
    super.didUpdateWidget(old);
    if (widget.value != old.value && widget.value != _controller.text) _controller.text = widget.value;
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final query = _controller.text.trim().toLowerCase();
    final matches = !_focus.hasFocus
        ? const <String>[]
        : widget.suggestions
            .where((s) => s.toLowerCase().contains(query) && s != _controller.text)
            .take(query.isEmpty ? 8 : 25)
            .toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      TextField(
        controller: _controller,
        focusNode: _focus,
        enabled: widget.enabled,
        maxLines: widget.maxLines,
        keyboardType: widget.keyboardType ?? (widget.maxLines > 1 ? TextInputType.multiline : null),
        decoration: InputDecoration(hintText: widget.hint),
        onChanged: (v) {
          widget.onChanged(v);
          setState(() {});
        },
      ),
      if (matches.isNotEmpty)
        TextFieldTapRegion(
          child: Container(
            constraints: const BoxConstraints(maxHeight: 200),
            margin: const EdgeInsets.only(top: 4),
            decoration: BoxDecoration(
                color: Colors.white,
                border: Border.all(color: AppColors.border),
                borderRadius: BorderRadius.circular(8)),
            child: ListView(shrinkWrap: true, padding: EdgeInsets.zero, children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                child: Text(t('expenses:form.recentValues.heading'),
                    style: TextStyle(color: AppColors.mutedForeground, fontSize: 12)),
              ),
              for (final s in matches)
                InkWell(
                  onTap: () {
                    _controller.text = s;
                    widget.onChanged(s);
                    _focus.unfocus();
                  },
                  child: Padding(padding: const EdgeInsets.all(12), child: Text(s)),
                ),
            ]),
          ),
        ),
    ]);
  }
}

/// Searchable select shown as a bottom sheet.
class SelectField extends StatelessWidget {
  const SelectField({
    super.key,
    required this.value,
    required this.options,
    required this.onChanged,
    required this.hint,
    this.recent,
    this.searchHint,
    this.emptyText,
    this.enabled = true,
  });
  final String value, hint;
  final List<String> options;
  final ValueChanged<String> onChanged;
  final Future<List<String>> Function()? recent;
  final String? searchHint, emptyText;
  final bool enabled;

  Future<void> _open(BuildContext context) async {
    FocusManager.instance.primaryFocus?.unfocus();
    final recents = recent == null ? Future.value(<String>[]) : recent!();
    final picked = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      useRootNavigator: true,
      builder: (ctx) {
        var query = '';
        return StatefulBuilder(
          builder: (ctx, setState) => FutureBuilder<List<String>>(
            future: recents,
            builder: (ctx, snap) {
              final q = query.toLowerCase();
              bool match(String o) => o.toLowerCase().contains(q);
              final top = (snap.data ?? const <String>[]).where(match).toList();
              final all = options.where(match).toList();
              Widget tile(String o) => ListTile(
                    title: Text(o),
                    trailing: o == value ? Icon(Icons.check, color: AppColors.primary) : null,
                    onTap: () => Navigator.pop(ctx, o),
                  );
              Widget heading(String s) => Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                    child: Text(s, style: TextStyle(color: AppColors.mutedForeground, fontSize: 12)),
                  );
              return Padding(
                padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
                child: SizedBox(
                  height: MediaQuery.sizeOf(ctx).height * 0.7,
                  child: Column(children: [
                    Padding(
                      padding: const EdgeInsets.all(12),
                      child: TextField(
                        decoration: InputDecoration(
                            hintText: searchHint ?? t('expenses:form.customFields.searchOptions'),
                            prefixIcon: const Icon(Icons.search)),
                        onChanged: (v) => setState(() => query = v),
                      ),
                    ),
                    Expanded(
                      child: ListView(children: [
                        if (all.isEmpty)
                          Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(emptyText ?? t('expenses:form.customFields.noOptionsFound'),
                                textAlign: TextAlign.center),
                          ),
                        if (top.isNotEmpty) ...[
                          heading(t('expenses:form.customFields.recentOptions')),
                          ...top.map(tile),
                          heading(t('expenses:form.customFields.allOptions')),
                        ],
                        ...all.map(tile),
                      ]),
                    ),
                  ]),
                ),
              );
            },
          ),
        );
      },
    );
    if (picked != null) onChanged(picked);
  }

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: enabled ? () => _open(context) : null,
        borderRadius: BorderRadius.circular(8),
        child: InputDecorator(
          decoration: InputDecoration(enabled: enabled, suffixIcon: const Icon(Icons.unfold_more)),
          child: Text(value.isEmpty ? hint : value,
              style: value.isEmpty ? TextStyle(color: AppColors.mutedForeground) : null),
        ),
      );
}

class CheckRow extends StatelessWidget {
  const CheckRow({super.key, required this.value, required this.label, required this.onChanged});
  final bool value;
  final String label;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => CheckboxListTile(
        value: value,
        title: Text(label),
        contentPadding: EdgeInsets.zero,
        controlAffinity: ListTileControlAffinity.leading,
        onChanged: (v) => onChanged(v == true),
      );
}

class _DateText extends StatelessWidget {
  const _DateText({super.key, required this.value, required this.onChanged});
  final String value;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: () async {
          final d = await showDatePicker(
            context: context,
            initialDate: DateTime.tryParse(value) ?? DateTime.now(),
            firstDate: DateTime(1900),
            lastDate: DateTime(2100),
          );
          if (d != null) {
            onChanged('${d.year}-${'${d.month}'.padLeft(2, '0')}-${'${d.day}'.padLeft(2, '0')}');
          }
        },
        child: InputDecorator(
          decoration: const InputDecoration(suffixIcon: Icon(Icons.calendar_today_outlined)),
          child: Text(value),
        ),
      );
}

/// One of the six built-in fields rendered with the organisation's input type.
class BaseInput extends StatelessWidget {
  const BaseInput({
    super.key,
    required this.config,
    required this.value,
    required this.onChanged,
    required this.customization,
    required this.org,
    required this.userId,
    this.hint,
    this.maxLines = 1,
    this.keyboardType,
    this.suggestions,
  });
  final BaseFieldConfig config;
  final String value, org, userId;
  final String? hint;
  final ValueChanged<String> onChanged;
  final bool customization;
  final int maxLines;
  final TextInputType? keyboardType;

  /// Non-null when field memory is on.
  final List<String>? suggestions;

  @override
  Widget build(BuildContext context) {
    final type = customization ? config.inputType : 'default';
    if (type == 'dropdown') {
      return SelectField(
        value: value,
        options: config.options,
        hint: hint ?? t('expenses:form.customFields.selectOption'),
        recent: () => recommendedOptions(org, userId, 'base', config.key, config.options),
        onChanged: onChanged,
      );
    }
    final memory = const {'title', 'destination', 'purpose'}.contains(config.key) && (type == 'default' || type == 'text');
    return BoundTextField(
      value: value,
      hint: hint,
      maxLines: type == 'default' ? maxLines : 1,
      keyboardType: type == 'number' ? const TextInputType.numberWithOptions(decimal: true) : (type == 'default' ? keyboardType : null),
      suggestions: memory ? suggestions ?? const [] : const [],
      onChanged: onChanged,
    );
  }
}

/// Renders the custom fields of [state] and the conditional fields under each selection.
class CustomFields extends StatelessWidget {
  const CustomFields({super.key, required this.state, required this.userId, this.recents});
  final FieldsState state;
  final String userId;
  final Map<String, List<String>>? recents;

  Widget _input({
    required String type,
    required String value,
    required String? placeholder,
    required List<String> options,
    required String checkLabel,
    required String selectHint,
    required String kind,
    required String id,
    required String identity,
    required ValueChanged<String> onChanged,
  }) {
    switch (type) {
      case 'select':
        return SelectField(
          key: ValueKey(id),
          value: value,
          options: options,
          hint: selectHint,
          recent: () => recommendedOptions(state.organizationId, userId, kind, id, options),
          onChanged: onChanged,
        );
      case 'checkbox':
        return CheckRow(
            key: ValueKey(id), value: value == 'true', label: checkLabel, onChanged: (v) => onChanged(v ? 'true' : 'false'));
      case 'date':
        return _DateText(key: ValueKey(id), value: value, onChanged: onChanged);
      default:
        return BoundTextField(
          key: ValueKey(id),
          value: value,
          hint: placeholder,
          maxLines: type == 'textarea' ? 3 : 1,
          keyboardType: type == 'number' ? const TextInputType.numberWithOptions(decimal: true, signed: true) : null,
          suggestions: type == 'text' || type == 'textarea' ? (recents?[identity]) ?? const [] : const [],
          onChanged: onChanged,
        );
    }
  }

  Widget _field(String name, bool required, String? help, Widget input) => Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          FieldLabel(name, required: required),
          input,
          if (help != null && help.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(help, style: TextStyle(color: AppColors.mutedForeground, fontSize: 12)),
            ),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final all = state.allowConditional ? state.loader.branches : <OptionBranch>[];
    final visible = visibleBranches(all, state.values, state.branchValues, state.allowNested);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final f in state.fields) ...[
        () {
          final tpl = f['template'] as Map;
          final id = tpl['id'] as String;
          final placeholder = tpl['placeholder'] as String?;
          final has = placeholder != null && placeholder.isNotEmpty;
          return _field(
            '${tpl['name']}',
            isFieldRequired(f),
            tpl['help_text'] as String?,
            _input(
              type: '${tpl['field_type']}',
              value: state.values[id] ?? '',
              placeholder: placeholder,
              options: _templateOptions(tpl['options']),
              checkLabel: has ? placeholder : t('expenses:form.customFields.checkBox'),
              selectHint: has ? placeholder : t('expenses:form.customFields.selectOption'),
              kind: 'template',
              id: id,
              identity: 'custom:$id',
              onChanged: (v) => state.setValue(id, v),
            ),
          );
        }(),
        if (state.allowConditional && state.loader.isLoadingFor(f['template']['id'] as String, state.values[f['template']['id']]))
          Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: Text(t('expenses:form.customFields.loadingAdditionalFields')),
          ),
        if (state.allowConditional && state.loader.hasErrorFor(f['template']['id'] as String, state.values[f['template']['id']]))
          Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, children: [
              Text(t('expenses:form.customFields.loadAdditionalFieldsError'),
                  style: TextStyle(color: AppColors.destructive)),
              TextButton(
                onPressed: () => state.loader.select(f['template']['id'] as String, state.values[f['template']['id']] ?? ''),
                child: Text(t('expenses:progress.retry')),
              ),
            ]),
          ),
        for (final v in visible.where((v) => branchUnderTemplate(v.branch, f['template']['id'] as String, all)))
          Padding(
            padding: EdgeInsets.only(left: 8.0 * v.depth),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (v.depth > 1)
                Text('Level ${v.depth}', style: TextStyle(color: AppColors.mutedForeground, fontSize: 11)),
              _field(
                v.branch.name,
                v.branch.required,
                v.branch.helpText,
                _input(
                  type: v.branch.fieldType,
                  value: state.branchValues[v.branch.id] ?? '',
                  placeholder: v.branch.placeholder,
                  options: v.branch.options,
                  checkLabel: (v.branch.placeholder ?? '').isNotEmpty ? v.branch.placeholder! : 'Yes',
                  selectHint: (v.branch.placeholder ?? '').isNotEmpty ? v.branch.placeholder! : 'Select an option',
                  kind: 'branch',
                  id: v.branch.id,
                  identity: 'branch:${v.branch.id}',
                  onChanged: (x) => state.setBranch(v.branch, x),
                ),
              ),
            ]),
          ),
      ],
    ]);
  }
}

String amountText(num v) => v == 0 ? '' : jsNumStr(v);
