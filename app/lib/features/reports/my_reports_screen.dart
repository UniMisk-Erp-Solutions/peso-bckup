// Port of src/pages/MyReports.tsx (Reports with teamScoped + selfOnly).
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/db.dart';
import '../../core/session.dart';
import '../../core/theme.dart';
import '../../widgets/ui.dart';
import '../money/web_widgets.dart';
import 'export_panel.dart';
import 'report_filters.dart';

class MyReportsScreen extends StatefulWidget {
  const MyReportsScreen({super.key});
  @override
  State<MyReportsScreen> createState() => _MyReportsScreenState();
}

class _MyReportsScreenState extends State<MyReportsScreen> {
  String _tab = 'detailed';
  String _category = 'all';
  late String _year = '${DateTime.now().year}';
  String _month = 'all';
  String _week = 'all';

  bool _allTime = true;
  String _from = '${DateTime.now().year}-${DateTime.now().month.toString().padLeft(2, '0')}-01';
  String _to = DateTime.now().toUtc().toIso8601String().substring(0, 10);

  List<String> _categories = [];
  List<String> _userIds = [];
  FilterFields _definitions = {};
  Map<String, Set<String>> _filled = {};
  bool _loadingFilled = false;
  int _filledRequest = 0;
  final Map<String, String> _custom = {};
  bool _dailyReady = false;
  bool _started = false;

  String? get _org => session.organizationId;
  bool get _canView => session.hasFlag('teams_enabled') && session.isEmployee && _org != null;
  bool get _dailyEnabled => session.hasFlag('daily_project_expense_report');

  @override
  void initState() {
    super.initState();
    session.addListener(_onSession);
    _start();
  }

  @override
  void dispose() {
    session.removeListener(_onSession);
    super.dispose();
  }

  void _onSession() {
    if (!mounted) return;
    setState(() {});
    _start();
  }

  void _start() {
    if (_started || !_canView) return;
    _started = true;
    _loadScope();
    _loadCategories();
    _loadDefinitions();
    _loadFilled();
    if (_dailyEnabled) _loadDailyConfig();
  }

  Future<void> _loadScope() async {
    List<String> ids;
    try {
      final data = await db.rpc('get_my_report_scope_v1', params: {'p_organization_id': _org});
      ids = {for (final id in data as List) '$id'}.toList();
    } catch (e) {
      debugPrint('Report scope: $e');
      ids = [session.userId];
    }
    if (mounted) setState(() => _userIds = ids);
  }

  Future<void> _loadCategories() async {
    // Legacy databases use `active`, newer ones `is_active`.
    for (final column in ['active', 'is_active', null]) {
      try {
        var q = db.from('expense_categories').select('name').eq('organization_id', _org!);
        if (column != null) q = q.eq(column, true);
        final rows = await q.order('name', ascending: true);
        if (mounted) {
          setState(() => _categories = {for (final r in rows) '${r['name'] ?? ''}'}.where((n) => n.isNotEmpty).toList());
        }
        return;
      } catch (e) {
        debugPrint('Categories: $e');
      }
    }
  }

  Future<void> _loadDefinitions() async {
    final fields = await fetchFilterFields(_org!);
    if (mounted) {
      setState(() {
        _definitions = fields;
        _custom.clear();
      });
    }
  }

  Future<void> _loadFilled() async {
    final request = ++_filledRequest;
    setState(() => _loadingFilled = true);
    Map<String, Set<String>> filled = {};
    try {
      filled = await fetchFilledValues(_org!, year: _year, month: _month, category: _category);
    } catch (e) {
      debugPrint('Custom field filter options: $e');
    }
    if (!mounted || request != _filledRequest) return;
    setState(() {
      _filled = filled;
      _loadingFilled = false;
    });
  }

  Future<void> _loadDailyConfig() async {
    try {
      final row = await db
          .from('organization_settings')
          .select('daily_expense_report_config')
          .eq('organization_id', _org!)
          .maybeSingle();
      final config = row?['daily_expense_report_config'];
      final mappings = config is Map ? config['fieldMappings'] : null;
      bool mapped(String key) =>
          mappings is Map &&
          ('${mappings[key] ?? ''}'.trim().isNotEmpty || '${mappings['${key}TemplateId'] ?? ''}'.trim().isNotEmpty);
      if (mounted) setState(() => _dailyReady = mapped('projectId') && mapped('projectName'));
    } catch (e) {
      debugPrint('Daily report config: $e');
    }
  }

  void _period(VoidCallback change) {
    setState(change);
    _loadFilled();
  }

  void _clear() => _period(() {
        _category = 'all';
        _year = '${DateTime.now().year}';
        _month = 'all';
        _week = 'all';
        _custom.clear();
      });

  FilterFields get _fields {
    final merged = {for (final e in _definitions.entries) e.key: {...e.value}};
    for (final e in _filled.entries) {
      final choices = merged.putIfAbsent(e.key, () => {});
      for (final v in e.value) {
        choices.putIfAbsent(v, () => v);
      }
    }
    final keys = merged.keys.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return {for (final k in keys) k: merged[k]!};
  }

  /// A labelled SelectTrigger: h-11, bordered, chevron at the right.
  Widget _select(String? label, String value, Map<String, String> items, ValueChanged<String> onChanged,
      {TextStyle? style}) {
    final all = {...items, if (!items.containsKey(value)) value: value};
    final itemText = TextStyle(fontSize: 16, color: AppColors.foreground);
    final box = Container(
      constraints: const BoxConstraints(minHeight: 44),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      alignment: Alignment.center,
      decoration: BoxDecoration(
          color: Colors.white, border: Border.all(color: AppColors.border), borderRadius: BorderRadius.circular(6)),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: value,
          isDense: !isTight(context),
          isExpanded: true,
          itemHeight: null,
          icon: Icon(Icons.keyboard_arrow_down, size: 16, color: AppColors.mutedForeground),
          items: [
            for (final e in all.entries)
              DropdownMenuItem(
                  value: e.key,
                  child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8), child: Text(e.value, style: itemText))),
          ],
          selectedItemBuilder: (_) => [
            for (final e in all.entries)
              Align(
                alignment: Alignment.centerLeft,
                child: Text(e.value,
                    style: itemText,
                    maxLines: isTight(context) ? null : 1,
                    overflow: isTight(context) ? null : TextOverflow.ellipsis),
              ),
          ],
          onChanged: (v) {
            if (v != null && v != value) onChanged(v);
          },
        ),
      ),
    );
    return label == null ? box : WebField(label, style: style ?? labelStyle, child: box);
  }

  Widget _dateField(String label, String value, ValueChanged<String> onChanged) => WebField(
        label,
        child: InkWell(
          onTap: () async {
            final d = await showDatePicker(
              context: context,
              initialDate: parseDate(value) ?? DateTime.now(),
              firstDate: DateTime(2000),
              lastDate: DateTime(2100),
            );
            if (d != null && mounted) onChanged(ymd(d));
          },
          child: InputDecorator(
            decoration: InputDecoration(
              suffixIcon: value.isEmpty
                  ? const Icon(Icons.calendar_today_outlined, size: 16)
                  : IconButton(tooltip: 'Clear', icon: const Icon(Icons.close, size: 16), onPressed: () => onChanged('')),
            ),
            child: Text(value.isEmpty ? 'dd-mm-yyyy' : formatDate(value), style: const TextStyle(fontSize: 16)),
          ),
        ),
      );

  static const _gap = SizedBox(height: 16);

  /// Card with CardHeader (text-2xl title) and CardContent.
  Widget _card(String title, String description, List<Widget> children) {
    final pad = cardPad(context);
    return WebCard(
      child: Padding(
        padding: EdgeInsets.all(pad),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(title,
              style: TextStyle(
                  fontSize: 24, height: 1.15, fontWeight: FontWeight.w600, letterSpacing: -0.6, color: AppColors.foreground)),
          const SizedBox(height: 6),
          Text(description, style: textSm),
          SizedBox(height: pad),
          ...children,
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_canView) {
      return AppPage(children: [
        SizedBox(
          height: 256,
          child: Center(
            child: Text('My Reports is not enabled for your organization.',
                textAlign: TextAlign.center, style: textSm.copyWith(fontSize: 16, color: Tw.slate500)),
          ),
        ),
      ]);
    }
    final dailyTab = _dailyEnabled && _tab == 'daily';
    return AppPage(children: [
      // The page's own p-6 inside the app's padding.
      Padding(
        padding: EdgeInsets.zero,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('Scope: My expenses. You can only see your own expense records.',
              textAlign: TextAlign.center, style: textSm.copyWith(color: Tw.slate600)),
          const SizedBox(height: 24),
          _select(
            null,
            dailyTab ? 'daily' : 'detailed',
            {'detailed': 'Detailed Expense Report', if (_dailyEnabled) 'daily': t('reports:daily.tabTitle')},
            (v) => setState(() => _tab = v),
          ),
          const SizedBox(height: 8),
          if (dailyTab) _daily() else _detailed(),
        ]),
      ),
    ]);
  }

  Widget _detailed() {
    final now = DateTime.now().year;
    final range = detailedDateRange(_year, _month, _week);
    final fields = _fields;
    final section = TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: AppColors.foreground);
    return _card('Detailed Expense Report', 'Approved expenses only, with balance tracking', [
      Text('FILTERS', style: section),
      _gap,
      _select('Employee', 'all', const {'all': 'My expenses'}, (_) {}),
      const SizedBox(height: 8),
      Text('Leave as All employees to filter across everyone. Select one employee for wallet balance tracking.',
          style: textXs),
      _gap,
      _select('Expense Type', _category, {'all': 'All categories', for (final c in _categories) c: c},
          (v) => _period(() => _category = v)),
      _gap,
      _select('Year', _year, {for (var i = 0; i < 5; i++) '${now - i}': '${now - i}'}, (v) => _period(() => _year = v)),
      _gap,
      _select(
          'Month',
          _month,
          {'all': 'All months', for (var i = 1; i <= 12; i++) '$i': DateFormat('MMMM').format(DateTime(2000, i, 1))},
          (v) => _period(() => _month = v)),
      _gap,
      _select('Week', _week, {'all': 'All weeks', for (var i = 1; i <= 52; i++) '$i': 'Week $i'},
          (v) => setState(() => _week = v)),
      const SizedBox(height: 20),
      Text('Custom form fields', style: section),
      const SizedBox(height: 4),
      if (fields.isEmpty)
        Text('No dropdown or checkbox custom fields are configured yet. Add them under Categories → Form fields.',
            style: textXs),
      for (final f in fields.entries) ...[
        const SizedBox(height: 12),
        _select(f.key, _custom[f.key] ?? 'all', {'all': 'All', ...f.value}, (v) => setState(() => _custom[f.key] = v),
            style: textXs.copyWith(fontWeight: FontWeight.w500)),
      ],
      if (_loadingFilled) ...[_gap, Text('Loading custom field options…', style: textXs)],
      const SizedBox(height: 20),
      Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton(style: outlineStyle(), onPressed: _clear, child: const Text('Clear'))),
      _gap,
      Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(color: Tw.slate50, borderRadius: BorderRadius.circular(8)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('All employees',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: AppColors.foreground)),
          const SizedBox(height: 8),
          Text('Year : ${_year.substring(_year.length - 2)}', style: textSm.copyWith(color: Tw.slate600)),
        ]),
      ),
      _gap,
      ReportExportPanel(
        key: const ValueKey('detailed'),
        organizationId: _org!,
        userIds: _userIds,
        reportType: 'detailed_expense',
        dateFrom: range.from,
        dateTo: range.to,
        category: _category,
        customFieldFilters: {
          for (final e in _custom.entries)
            if (e.value != 'all' && e.value.isNotEmpty) e.key: e.value
        },
        year: _year,
        month: _month,
        week: _week,
      ),
    ]);
  }

  Widget _daily() => _card(t('reports:daily.title'), t('reports:daily.description'), [
        if (!_dailyReady) ...[
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              color: Tw.amber50,
              border: Border.all(color: Tw.amber200),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(t('reports:daily.configRequiredHint'), style: textSm.copyWith(color: Tw.amber950)),
          ),
          _gap,
        ],
        Text(t('reports:daily.filters'),
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: AppColors.foreground)),
        const SizedBox(height: 8),
        _select('Period', _allTime ? 'all_time' : 'custom', const {'all_time': 'All time', 'custom': 'Date range'},
            (v) => setState(() => _allTime = v == 'all_time')),
        if (!_allTime) ...[
          _gap,
          _dateField(t('reports:from'), _from, (v) => setState(() => _from = v)),
          _gap,
          _dateField(t('reports:to'), _to, (v) => setState(() => _to = v)),
        ],
        _gap,
        _select('Employee', 'all', const {'all': 'My expenses'}, (_) {}),
        _gap,
        ReportExportPanel(
          key: const ValueKey('daily'),
          organizationId: _org!,
          userIds: _userIds,
          dateFrom: _allTime || _from.isEmpty ? null : _from,
          dateTo: _allTime || _to.isEmpty ? null : _to,
          disabled: !_dailyReady,
        ),
      ]);
}
