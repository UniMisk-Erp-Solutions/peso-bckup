// Port of src/components/ServerReportExportPanel.tsx (self scope).
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/db.dart';

import '../../core/theme.dart';
import '../../widgets/ui.dart';
import '../money/web_widgets.dart';
import 'report_jobs.dart';

typedef Json = Map<String, dynamic>;

const _historyPageSize = 5;
const _previewPageSize = 50;
const _pollEvery = Duration(seconds: 2);
const _pollTimeout = Duration(minutes: 10);

final _muted = textSm;
final _small = textXs;
TextStyle get _heading => TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: AppColors.foreground);

const _moneyColumns = {
  'Credit', 'Debit', 'Opening Balance', 'Closing Balance', 'Petrol Cost', 'Material Cost', 'Travelling Cost',
  'Phone Exp.', 'Hotel Exp.', 'Transport Exp', 'Contra Bill', 'Other Exp.', 'percent',
};

String _kind(String column) {
  if (column == 'Date' || column == 'Track Date') return 'date';
  return _moneyColumns.contains(column) ? 'money' : 'text';
}

String _count(Object? n) => NumberFormat.decimalPattern().format(toNum(n));

String _generatedAt(Object? iso) {
  final d = parseDate(iso);
  if (d == null) return '';
  return DateFormat('dd MMM yyyy, h:mm a').format(d).replaceAll('AM', 'am').replaceAll('PM', 'pm');
}

String _dMonY(String iso) {
  final d = parseDate(iso.length >= 10 ? iso.substring(0, 10) : iso);
  return d == null ? iso : DateFormat('dd MMM yyyy').format(d);
}

/// A history row's own frozen filters, never today's filter controls.
({String employee, String range, List<String> chips})? _summary(Json entry) {
  final params = entry['parameters'];
  if (params is! Map) return null;
  final employee = '${entry['employee_display'] ?? ''}';
  final from = params['date_from'];
  final to = params['date_to'];
  final category = params['category'] is String ? params['category'] as String : '';
  final week = '${params['week'] ?? ''}';
  final custom = params['custom_field_filters'];
  return (
    employee: employee.isEmpty ? 'All employees' : employee,
    range: from is String && from.isNotEmpty && to is String && to.isNotEmpty ? '${_dMonY(from)} – ${_dMonY(to)}' : 'All time',
    chips: [
      'Expense Type: ${category.isEmpty ? 'All' : category}',
      if (week.isNotEmpty) 'Week: $week',
      if (custom is Map)
        for (final e in custom.entries)
          if ('${e.value}'.isNotEmpty && e.value != 'all') '${e.key}: ${e.value}',
    ],
  );
}

class ReportExportPanel extends StatefulWidget {
  const ReportExportPanel({
    super.key,
    required this.organizationId,
    required this.userIds,
    this.reportType,
    this.dateFrom,
    this.dateTo,
    this.category = 'all',
    this.customFieldFilters = const {},
    this.year,
    this.month,
    this.week,
    this.disabled = false,
  });

  final String organizationId;
  final List<String> userIds;

  /// Null = the Daily Project Report.
  final String? reportType;
  final String? dateFrom, dateTo, year, month, week;
  final String category;
  final Map<String, String> customFieldFilters;
  final bool disabled;

  @override
  State<ReportExportPanel> createState() => _ReportExportPanelState();
}

class _ReportExportPanelState extends State<ReportExportPanel> {
  Json? _job;
  bool _starting = false;
  bool _downloading = false;
  String? _error;
  List<Json> _history = [];
  int _historyTotal = 0;
  int _historyOffset = 0;
  bool _historyLoading = false;
  Object? _historyBusy;
  Map<String, dynamic>? _preview;
  bool _previewLoading = false;
  String? _previewError;
  String? _activeId;
  Json? _activeEntry;
  String? _sortColumn;
  String _sortDirection = 'asc';
  Map<String, Map<String, Object>> _filters = {};
  Timer? _timer;
  bool _polling = false;
  DateTime _startedAt = DateTime.now();
  int _previewRequest = 0;
  final _previewKey = GlobalKey();

  String get _type => widget.reportType ?? 'daily_project_report';
  // Both employee report types store a preview.
  bool get _busy => _starting || (_job != null && !isTerminalStatus(_job!['status']));

  @override
  void initState() {
    super.initState();
    _restore();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _set(VoidCallback fn) {
    if (mounted) setState(fn);
  }

  /// A finished, failed or running report survives leaving the page.
  Future<void> _restore() async {
    try {
      final latest = await fetchLatestExportJob(widget.organizationId, _type);
      if (!mounted) return;
      if (latest != null) {
        final id = '${latest['id']}';
        setState(() => _job = latest);
        switch (latest['status']) {
          case 'completed':
            _activeId = id;
            _loadPreview(id, 1);
          case 'queued' || 'running':
            _poll(id);
          case 'failed':
            setState(() => _error = friendlyJobFailureMessage(latest['error_message_safe']));
          case 'cancelled':
            setState(() => _error = 'This report was cancelled.');
        }
      }
      await _loadHistory(0);
    } catch (e) {
      debugPrint('Latest report could not be restored: $e');
    }
  }

  Future<void> _loadHistory([int? offset]) async {
    if (!mounted) return;
    setState(() => _historyLoading = true);
    try {
      final data = await db.rpc('list_report_export_jobs_v4', params: {
        'p_organization_id': widget.organizationId,
        'p_report_type': _type,
        'p_offset': offset ?? _historyOffset,
        'p_limit': _historyPageSize,
      });
      if (!mounted) return;
      final payload = data is Map ? data : const {};
      _history = [for (final j in (payload['jobs'] as List?) ?? const []) Map<String, dynamic>.from(j as Map)];
      _historyTotal = toNum(payload['total_count']).toInt();
      _historyOffset = payload['offset'] == null ? (offset ?? _historyOffset) : toNum(payload['offset']).toInt();
      if (_activeId != null) {
        for (final h in _history) {
          if ('${h['id']}' == _activeId) _activeEntry = h;
        }
      }
    } catch (e) {
      debugPrint('Report history could not be loaded: $e');
    }
    _set(() => _historyLoading = false);
  }

  Future<void> _loadPreview(String jobId, int page) async {
    if (!mounted) return;
    final request = ++_previewRequest;
    setState(() {
      _previewLoading = true;
      _previewError = null;
    });
    try {
      final data = await db.rpc('get_report_export_job_preview_v3', params: {
        'p_job_id': jobId,
        'p_page': page,
        'p_page_size': _previewPageSize,
        'p_sort_column': _sortColumn,
        'p_sort_direction': _sortDirection,
        'p_column_filters': _filters.isEmpty ? null : _filters,
      });
      if (!mounted || request != _previewRequest) return;
      final p = Map<String, dynamic>.from(data is Map ? data : const {});
      p['page'] ??= page;
      _preview = p;
    } catch (e) {
      debugPrint('Report preview could not be loaded: $e');
      if (!mounted || request != _previewRequest) return;
      _preview = null;
      _previewError = classifyReportViewError(e);
    }
    setState(() => _previewLoading = false);
  }

  void _resetView() {
    _sortColumn = null;
    _sortDirection = 'asc';
    _filters = {};
  }

  void _clearPreview() {
    _previewRequest++;
    _previewLoading = false;
    _preview = null;
    _previewError = null;
    _activeId = null;
    _activeEntry = null;
    _resetView();
  }

  void _stopPolling() {
    _timer?.cancel();
    _timer = null;
  }

  void _poll(String jobId) {
    _stopPolling();
    _startedAt = DateTime.now();
    _timer = Timer.periodic(_pollEvery, (_) async {
      if (_polling) return;
      if (DateTime.now().difference(_startedAt) > _pollTimeout) {
        _stopPolling();
        _set(() => _error = 'Still generating. Reopen this page shortly to collect the file.');
        return;
      }
      _polling = true;
      try {
        final next = await fetchExportJob(jobId);
        if (next == null || !mounted) return;
        setState(() => _job = next);
        if (isTerminalStatus(next['status'])) {
          _stopPolling();
          _loadHistory(0);
          switch (next['status']) {
            case 'failed':
              setState(() => _error = friendlyJobFailureMessage(next['error_message_safe']));
            case 'cancelled':
              setState(() => _error = 'This report was cancelled.');
            case 'completed':
              _activeId = jobId;
              _resetView();
              _loadPreview(jobId, 1);
          }
        }
      } catch (e) {
        debugPrint('Report status poll failed: $e');
      } finally {
        _polling = false;
      }
    });
  }

  Future<void> _follow(String jobId) async {
    triggerExportWorker(jobId);
    final initial = await fetchExportJob(jobId);
    if (!mounted) return;
    if (initial != null) setState(() => _job = initial);
    _poll(jobId);
  }

  Future<void> _generate() async {
    setState(() {
      _starting = true;
      _error = null;
      _job = null;
      _clearPreview();
      _historyOffset = 0;
    });
    try {
      final id = await enqueueReport(
        organizationId: widget.organizationId,
        reportType: widget.reportType,
        dateFrom: widget.dateFrom,
        dateTo: widget.dateTo,
        userIds: widget.userIds,
        category: widget.category,
        customFieldFilters: widget.customFieldFilters,
        year: widget.year,
        month: widget.month,
        week: widget.week,
      );
      if (mounted) await _follow(id);
    } catch (e) {
      _set(() => _error = reportStartErrorMessage(e));
    }
    _set(() => _starting = false);
  }

  Future<void> _retry(Json entry) async {
    setState(() => _historyBusy = entry['id']);
    try {
      final params = entry['parameters'];
      final id = await retryReport(
        organizationId: widget.organizationId,
        reportType: _type,
        parameters: params is Map ? Map<String, dynamic>.from(params) : {},
      );
      if (!mounted) return;
      setState(() {
        _error = null;
        _clearPreview();
      });
      await _follow(id);
      _loadHistory(0);
    } catch (e) {
      if (mounted) showToast(context, 'Could not retry', message: errorText(e), error: true);
    }
    _set(() => _historyBusy = null);
  }

  Future<void> _download(String id, Object? filename, {bool fromHistory = false}) async {
    setState(() {
      if (fromHistory) {
        _historyBusy = id;
      } else {
        _downloading = true;
      }
    });
    try {
      await downloadExportJob(id, filename as String?);
    } catch (e) {
      debugPrint('Report download: $e');
      if (mounted) showToast(context, 'Download failed', message: reportDownloadErrorMessage(e), error: true);
      // The file may have just expired.
      if (fromHistory) _loadHistory();
    }
    _set(() {
      if (fromHistory) {
        _historyBusy = null;
      } else {
        _downloading = false;
      }
    });
  }

  bool get _viewingDifferent => _activeEntry != null && _activeEntry!['id'] != _job?['id'];

  /// What the main Download button points at.
  Json? get _target {
    if (_viewingDifferent) return _activeEntry;
    final job = _job;
    if (job == null || job['status'] != 'completed' || job['storage_path'] == null) return null;
    return job;
  }

  void _viewReport() {
    final target = (_viewingDifferent ? _activeEntry : _job)?['id'];
    if (target == null) return;
    if (_activeId != '$target' || _preview == null || _previewError != null) {
      _activeId = '$target';
      _loadPreview('$target', 1);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final c = _previewKey.currentContext;
      if (c != null && c.mounted) Scrollable.ensureVisible(c, duration: const Duration(milliseconds: 300));
    });
  }

  void _viewEntry(Json entry) {
    setState(() {
      _activeId = '${entry['id']}';
      _activeEntry = entry;
      _resetView();
    });
    _loadPreview(_activeId!, 1);
  }

  Widget _spinner() => const WebSpinner();

  /// rounded-lg border; p-4 for the panel, p-3 for its sections.
  Widget _box(Widget child, {Key? key, double padding = 12, bool shadow = true}) => Container(
        key: key,
        padding: EdgeInsets.all(isTight(context) ? padding - 4 : padding),
        decoration: BoxDecoration(
          color: Colors.white,
          border: Border.all(color: AppColors.border),
          borderRadius: BorderRadius.circular(8),
          boxShadow: shadow ? const [BoxShadow(color: Color(0x0D000000), blurRadius: 2, offset: Offset(0, 1))] : null,
        ),
        child: child,
      );

  /// Icon and text-sm semibold title of a section, with a rule under it.
  Widget _sectionHead(IconData icon, String title) => Container(
        padding: const EdgeInsets.only(bottom: 8),
        margin: const EdgeInsets.only(bottom: 8),
        decoration: BoxDecoration(border: Border(bottom: BorderSide(color: AppColors.border))),
        child: Row(children: [
          Icon(icon, size: 16, color: AppColors.mutedForeground),
          const SizedBox(width: 8),
          Expanded(child: Text(title, style: _heading)),
        ]),
      );

  Widget _errorBox(String message, [Widget? action]) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(color: AppColors.destructive.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(6)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(
                padding: EdgeInsets.only(top: 2),
                child: Icon(Icons.error_outline, size: 16, color: AppColors.destructive)),
            const SizedBox(width: 8),
            Expanded(child: Text(message, style: textSm.copyWith(color: AppColors.destructive))),
          ]),
          if (action != null) ...[const SizedBox(height: 8), action],
        ]),
      );

  Widget _pager(int page, int totalPages, bool disabled, void Function(int) go) {
    if (totalPages <= 1) return const SizedBox.shrink();
    return Wrap(
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 12,
        runSpacing: 8,
        children: [
          OutlinedButton.icon(
              style: outlineStyle(small: true),
              onPressed: disabled || page <= 1 ? null : () => go(page - 1),
              icon: const Icon(Icons.chevron_left),
              label: const Text('Previous')),
          Text('Page $page of $totalPages', style: _muted),
          OutlinedButton.icon(
              style: outlineStyle(small: true),
              onPressed: disabled || page >= totalPages ? null : () => go(page + 1),
              iconAlignment: IconAlignment.end,
              icon: const Icon(Icons.chevron_right),
              label: const Text('Next')),
        ]);
  }

  @override
  Widget build(BuildContext context) {
    final job = _job;
    final ready = job?['status'] == 'completed' && job?['storage_path'] != null;
    final target = _target;
    final rowCount = toNum(job?['progress_total'] ?? job?['progress_current'] ?? 0);

    return _box(padding: 16, shadow: false, Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Icon(Icons.description_outlined, size: 16, color: AppColors.mutedForeground),
        SizedBox(width: 8),
        Expanded(child: Text('Generate report', style: _heading)),
      ]),
      const SizedBox(height: 16),
      Text('The report is built on the server. When it is ready, download it as a CSV.', style: _muted),
      const SizedBox(height: 16),
      Wrap(spacing: 8, runSpacing: 8, children: [
        FilledButton.icon(
          style: primaryStyle(),
          onPressed: widget.disabled || _busy ? null : _generate,
          icon: _busy ? const WebSpinner(color: Colors.white) : null,
          label: Text(_busy ? 'Generating on server…' : 'Generate report'),
        ),
        if (target != null)
          OutlinedButton.icon(
            style: outlineStyle(),
            onPressed: _previewLoading ? null : _viewReport,
            icon: _previewLoading ? _spinner() : const Icon(Icons.visibility_outlined),
            label: const Text('View Report'),
          ),
        if (target != null)
          FilledButton.icon(
            style: primaryStyle(),
            onPressed: _downloading ? null : () => _download('${target['id']}', target['filename']),
            icon: _downloading ? _spinner() : const Icon(Icons.download),
            label: const Text('Download CSV'),
          ),
        if (job?['status'] == 'failed')
          OutlinedButton.icon(
              style: outlineStyle(), onPressed: _generate, icon: const Icon(Icons.rotate_right), label: const Text('Try again')),
      ]),
      if (_busy && job != null) ...[
        const SizedBox(height: 8),
        Text(
          job['status'] == 'queued'
              ? 'Queued — waiting to start…'
              : toNum(job['progress_total']) > 0
                  ? 'Generating… ${_count(job['progress_current'])} of ${_count(job['progress_total'])} rows'
                  : 'Generating…',
          style: _muted,
        ),
      ],
      if (ready) ...[
        const SizedBox(height: 8),
        Text(
            '${job!['filename'] ?? ''} · ${_count(rowCount)} rows'
            '${toNum(job['file_size_bytes']) > 0 ? ' · ${formatBytes(job['file_size_bytes'])}' : ''}',
            style: _muted),
        if (rowCount == 0) Text('Completed with 0 rows — no rows matched these filters.', style: _muted),
      ],
      if (_error != null) ...[const SizedBox(height: 8), _errorBox(_error!)],
      if (_activeId != null) ...[const SizedBox(height: 12), _previewSection()],
      const SizedBox(height: 12),
      _historySection(),
    ]));
  }

  Widget _previewSection() {
    final p = _preview;
    final job = _job;
    final isActiveJob = job != null && '${job['id']}' == _activeId;
    final filename = _activeEntry?['filename'] ?? (isActiveJob ? job['filename'] : null);
    final generated = _activeEntry != null
        ? (_activeEntry!['completed_at'] ?? _activeEntry!['created_at'])
        : (isActiveJob ? (job['completed_at'] ?? job['created_at']) : null);
    final summary = _activeEntry == null ? null : _summary(_activeEntry!);
    final changed = _sortColumn != null || _filters.isNotEmpty;
    final ready = p?['ready'] == true;
    final columns = [for (final c in (p?['columns'] as List?) ?? const []) '$c'];
    final rows = [for (final r in (p?['rows'] as List?) ?? const []) r as Map];
    final total = toNum(p?['total_count']);
    final filtered = toNum(p?['filtered_total_count'] ?? p?['total_count']).toInt();
    final page = toNum(p?['page'] ?? 1).toInt();
    final size = toNum(p?['page_size'] ?? _previewPageSize).toInt();
    final end = page * size < filtered ? page * size : filtered;

    return _box(
      key: _previewKey,
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _sectionHead(Icons.table_chart_outlined, 'Generated report'),
        if (changed || (ready && generated != null))
          Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              children: [
                if (changed)
                  TextButton.icon(
                    style: ghostStyle(),
                    onPressed: _previewLoading
                        ? null
                        : () {
                            _resetView();
                            _loadPreview(_activeId!, 1);
                          },
                    icon: const Icon(Icons.sync),
                    label: const Text('Reset view'),
                  ),
                if (ready && generated != null)
                  Text('${_count(total)} rows · Generated ${_generatedAt(generated)}', style: _small),
              ]),
        if (filename != null) Text('$filename', style: _small, maxLines: 1, overflow: TextOverflow.ellipsis),
        if (summary != null) Text([summary.employee, summary.range, ...summary.chips].join(' · '), style: _small),
        const SizedBox(height: 8),
        if (_previewLoading) const LinearProgressIndicator(),
        if (_previewLoading && p == null) Text('Loading report…', style: _muted),
        if (_previewError != null && !_previewLoading)
          _errorBox(
            reportViewErrorMessage(_previewError!),
            _previewError == 'failed'
                ? OutlinedButton(
                    style: outlineStyle(small: true),
                    onPressed: () => _loadPreview(_activeId!, 1),
                    child: const Text('Retry'))
                : null,
          ),
        if (p != null && !ready)
          Text(
            p['reason'] == 'no_preview_available'
                ? (_viewingDifferent
                    ? "Preview wasn't stored for this older report. Download the file to view it."
                    : 'File generated, but the on-page preview is unavailable. Download the file to view it.')
                : "Preview isn't ready yet.",
            style: _muted,
          ),
        if (ready && rows.isEmpty)
          Text(changed ? 'No rows match the current view filters.' : 'No rows match these report filters.', style: _muted),
        // Keep the headers reachable when a column filter matches nothing.
        if (ready && columns.isNotEmpty && (rows.isNotEmpty || changed))
          Container(
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(border: Border.all(color: AppColors.border), borderRadius: BorderRadius.circular(6)),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: DataTable(
                columnSpacing: 24,
                horizontalMargin: 12,
                headingRowColor: WidgetStatePropertyAll(AppColors.muted),
                headingRowHeight: MediaQuery.textScalerOf(context).scale(40),
                dataRowMinHeight: 36,
                dataRowMaxHeight: MediaQuery.textScalerOf(context).scale(40),
                border: TableBorder(verticalInside: BorderSide(color: AppColors.border.withValues(alpha: 0.6))),
                columns: [for (final c in columns) DataColumn(label: _header(c))],
                rows: [
                  for (final (i, r) in rows.indexed)
                    DataRow(
                      color: WidgetStatePropertyAll(i.isOdd ? AppColors.muted.withValues(alpha: 0.3) : Colors.white),
                      cells: [
                        for (final c in columns) DataCell(Text('${r[c] ?? ''}', style: const TextStyle(fontSize: 14))),
                      ],
                    ),
                ],
              ),
            ),
          ),
        if (ready && rows.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(
            'Showing ${(page - 1) * size + 1}–$end of ${_count(filtered)}'
            '${changed && filtered != total ? ' matching rows / ${_count(total)} rows in generated report' : ''}',
            textAlign: TextAlign.center,
            style: _small,
          ),
          if (_sortColumn != null)
            Text(
              _type == 'detailed_expense'
                  ? "Sorting changes the display order only — each row's own Opening/Closing Balance stays attached to it."
                  : 'Sorting changes the display order only — it never changes the report or the downloaded file.',
              textAlign: TextAlign.center,
              style: _small,
            ),
          const SizedBox(height: 6),
          _pager(page, filtered <= 0 ? 1 : (filtered / size).ceil(), _previewLoading, (n) => _loadPreview(_activeId!, n)),
        ],
      ]),
    );
  }

  Widget _header(String column) {
    final sorted = _sortColumn == column;
    final active = _filters.containsKey(column);
    return InkWell(
      onTap: _previewLoading ? null : () => _columnMenu(column),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Text(column, style: _heading),
        const SizedBox(width: 4),
        if (sorted) Icon(_sortDirection == 'asc' ? Icons.arrow_upward : Icons.arrow_downward, size: 14, color: AppColors.primary),
        Icon(active ? Icons.filter_alt : Icons.filter_alt_outlined,
            size: 16, color: active || sorted ? AppColors.primary : AppColors.mutedForeground),
      ]),
    );
  }

  Future<void> _columnMenu(String column) async {
    final spec = await showDialog<(String, Object?)>(
      context: context,
      barrierColor: Colors.black26,
      builder: (_) => _ColumnSheet(
        column: column,
        kind: _kind(column),
        filter: _filters[column],
        sortDirection: _sortColumn == column ? _sortDirection : null,
      ),
    );
    if (spec == null || !mounted || _activeId == null) return;
    final (action, value) = spec;
    if (action == 'sort') {
      _sortColumn = column;
      _sortDirection = value as String;
    } else {
      final next = {..._filters};
      if (value is Map<String, Object>) {
        next[column] = value;
      } else {
        next.remove(column);
      }
      _filters = next;
    }
    _loadPreview(_activeId!, 1);
  }

  Widget _historySection() {
    final totalPages = _historyTotal <= 0 ? 1 : (_historyTotal / _historyPageSize).ceil();
    return _box(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _sectionHead(Icons.history, 'Report history'),
      if (_history.isEmpty)
        Text('No reports generated yet. Generated reports appear here and stay downloadable until they expire.',
            style: _muted)
      else
        Container(
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(border: Border.all(color: AppColors.border), borderRadius: BorderRadius.circular(6)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            for (final (i, h) in _history.indexed) ...[if (i > 0) const Divider(height: 1), _historyRow(h)],
          ]),
        ),
      if (totalPages > 1) const SizedBox(height: 8),
      _pager((_historyOffset ~/ _historyPageSize) + 1, totalPages, _historyLoading,
          (n) => _loadHistory((n - 1) * _historyPageSize)),
    ]));
  }

  Widget _tag(String text,
          {Color? background, Color? foreground, Color? border}) =>
      WebBadge(text,
          background: background, foreground: foreground, border: border, weight: FontWeight.w400, fontSize: 10);

  Widget _historyRow(Json h) {
    final status = h['status'];
    final viewing = '${h['id']}' == _activeId;
    final busy = _historyBusy == h['id'] || _historyBusy == '${h['id']}';
    final summary = _summary(h);
    final progressTotal = toNum(h['progress_total']);

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
      decoration: BoxDecoration(
        color: viewing ? AppColors.primary.withValues(alpha: 0.1) : Colors.white,
        border: Border(left: BorderSide(color: viewing ? AppColors.primary : Colors.transparent, width: 4)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('${h['filename'] ?? 'report.csv'}', maxLines: 2, overflow: TextOverflow.ellipsis, style: labelStyle),
        Wrap(spacing: 6, runSpacing: 4, children: [
          if (viewing) _tag('Viewing'),
          switch (status) {
            'queued' => _tag('Queued', background: Colors.transparent, border: AppColors.border),
            'running' => _tag('Generating'),
            'failed' => _tag('Failed', background: AppColors.destructive, foreground: Colors.white),
            'cancelled' => _tag('Cancelled', background: Colors.transparent, border: AppColors.border),
            _ => _tag('Completed', background: AppColors.success, foreground: Colors.white),
          },
        ]),
        if (status == 'failed')
          Text(friendlyJobFailureMessage(h['error_message_safe']),
              style: textXs.copyWith(color: AppColors.destructive)),
        if (status == 'queued' || status == 'running')
          Text(
            status == 'queued'
                ? 'Waiting to start'
                : h['stale'] == true
                    ? 'Generating… worker has not responded recently; it will be recovered automatically.'
                    : progressTotal > 0
                        ? 'Generating… ${_count(h['progress_current'])} / ${_count(progressTotal)}'
                        : 'Generating…',
            style: _small,
          ),
        Text(
          '${_generatedAt(h['created_at'])} · ${h['requested_by_me'] == true ? 'You' : h['requested_by_name'] ?? ''}'
          '${toNum(h['row_count']) > 0 ? ' · ${_count(h['row_count'])} rows' : ''}'
          '${toNum(h['file_size_bytes']) > 0 ? ' · ${formatBytes(h['file_size_bytes'])}' : ''}',
          style: _small,
        ),
        if (summary != null) ...[
          const SizedBox(height: 4),
          Text(summary.employee, style: textXs.copyWith(fontWeight: FontWeight.w500, color: AppColors.foreground)),
          Text(summary.range, style: _small),
          if (summary.chips.isNotEmpty) Text(summary.chips.join(' · '), style: _small),
        ],
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          if (status == 'failed' || status == 'cancelled')
            OutlinedButton.icon(
              style: outlineStyle(small: true),
              onPressed: busy || _busy ? null : () => _retry(h),
              icon: const Icon(Icons.rotate_right),
              label: const Text('Retry'),
            ),
          if (status == 'completed')
            TextButton.icon(
              style: ghostStyle(),
              onPressed: viewing || _previewLoading ? null : () => _viewEntry(h),
              icon: const Icon(Icons.visibility_outlined),
              label: const Text('View'),
            ),
          if (status == 'completed' && h['downloadable'] == true)
            OutlinedButton.icon(
              style: outlineStyle(small: true),
              onPressed: busy ? null : () => _download('${h['id']}', h['filename'], fromHistory: true),
              icon: busy ? _spinner() : const Icon(Icons.download),
              label: const Text('Download'),
            )
          else if (status == 'completed')
            Text('File expired', style: _small),
        ]),
      ]),
    );
  }
}

/// Sort and filter controls of one preview column. Pops ('sort', direction) or
/// ('filter', spec-or-null).
class _ColumnSheet extends StatefulWidget {
  const _ColumnSheet({required this.column, required this.kind, this.filter, this.sortDirection});
  final String column, kind;
  final Map<String, Object>? filter;
  final String? sortDirection;

  @override
  State<_ColumnSheet> createState() => _ColumnSheetState();
}

class _ColumnSheetState extends State<_ColumnSheet> {
  late final _contains = TextEditingController(text: '${widget.filter?['contains'] ?? ''}');
  late final _min = TextEditingController(text: '${widget.filter?['min'] ?? ''}');
  late final _max = TextEditingController(text: '${widget.filter?['max'] ?? ''}');
  late String _from = '${widget.filter?['from'] ?? ''}';
  late String _to = '${widget.filter?['to'] ?? ''}';

  @override
  void dispose() {
    _contains.dispose();
    _min.dispose();
    _max.dispose();
    super.dispose();
  }

  void _apply() {
    final spec = <String, Object>{};
    if (widget.kind == 'text') {
      final v = _contains.text.trim();
      if (v.isNotEmpty) spec['contains'] = v;
    } else if (widget.kind == 'date') {
      if (_from.isNotEmpty) spec['from'] = _from;
      if (_to.isNotEmpty) spec['to'] = _to;
    } else {
      final min = num.tryParse(_min.text.trim());
      final max = num.tryParse(_max.text.trim());
      if (min != null) spec['min'] = min;
      if (max != null) spec['max'] = max;
    }
    Navigator.pop(context, ('filter', spec.isEmpty ? null : spec));
  }

  Widget _dateButton(String label, String value, ValueChanged<String> set) => OutlinedButton.icon(
        onPressed: () async {
          final d = await showDatePicker(
            context: context,
            initialDate: parseDate(value) ?? DateTime.now(),
            firstDate: DateTime(2000),
            lastDate: DateTime(2100),
          );
          if (d != null && mounted) setState(() => set(ymd(d)));
        },
        icon: const Icon(Icons.calendar_today, size: 16),
        label: Text(value.isEmpty ? label : '$label: $value'),
      );

  Widget _number(TextEditingController c, String label) => TextField(
        controller: c,
        keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
        decoration: InputDecoration(labelText: label),
        onSubmitted: (_) => _apply(),
      );

  Widget _caption(String text) => Text(text, style: textXs.copyWith(fontWeight: FontWeight.w600, letterSpacing: 0.3));

  Widget _sortButton(String dir, String label, IconData icon) {
    void pick() => Navigator.pop(context, ('sort', dir));
    return widget.sortDirection == dir
        ? FilledButton.icon(style: primaryStyle(small: true), onPressed: pick, icon: Icon(icon), label: Text(label))
        : OutlinedButton.icon(style: outlineStyle(small: true), onPressed: pick, icon: Icon(icon), label: Text(label));
  }

  @override
  Widget build(BuildContext context) => Dialog(
        insetPadding: const EdgeInsets.all(12),
        constraints: const BoxConstraints(minWidth: 256, maxWidth: 288),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
            _caption('SORT'),
            const SizedBox(height: 6),
            Wrap(spacing: 8, runSpacing: 8, children: [
              _sortButton('asc', 'Asc', Icons.arrow_upward),
              _sortButton('desc', 'Desc', Icons.arrow_downward),
            ]),
            const Divider(height: 25),
            _caption('FILTER'),
            const SizedBox(height: 6),
            if (widget.kind == 'text')
              TextField(
                controller: _contains,
                decoration: const InputDecoration(hintText: 'Contains…'),
                onSubmitted: (_) => _apply(),
              ),
            if (widget.kind == 'date') ...[
              _dateButton('From', _from, (v) => _from = v),
              const SizedBox(height: 8),
              _dateButton('To', _to, (v) => _to = v),
            ],
            if (widget.kind == 'money') ...[
              _number(_min, 'Min'),
              const SizedBox(height: 8),
              _number(_max, 'Max'),
            ],
            const SizedBox(height: 12),
            Wrap(alignment: WrapAlignment.spaceBetween, spacing: 8, runSpacing: 8, children: [
              OutlinedButton.icon(
                style: outlineStyle(small: true),
                onPressed: widget.filter == null ? null : () => Navigator.pop(context, ('filter', null)),
                icon: const Icon(Icons.close),
                label: const Text('Clear this filter'),
              ),
              FilledButton(style: primaryStyle(small: true), onPressed: _apply, child: const Text('Apply')),
            ]),
          ]),
        ),
      );
}
