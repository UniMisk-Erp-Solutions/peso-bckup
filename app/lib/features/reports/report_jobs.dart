// Port of src/lib/reportExportJobs.ts and reportViewMessages.ts.
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/db.dart';

import '../../widgets/ui.dart';

typedef Json = Map<String, dynamic>;

const _jobColumns =
    'id, status, progress_current, progress_total, filename, storage_path, file_size_bytes, error_message_safe, created_at, completed_at';

bool isTerminalStatus(Object? s) => s == 'completed' || s == 'failed' || s == 'cancelled';

String formatBytes(Object? value) {
  final bytes = toNum(value);
  if (bytes <= 0) return '';
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

/// [reportType] null = the Daily Project Report.
Future<String> enqueueReport({
  required String organizationId,
  String? reportType,
  String? dateFrom,
  String? dateTo,
  required List<String> userIds,
  String category = 'all',
  Map<String, String> customFieldFilters = const {},
  String? year,
  String? month,
  String? week,
}) async {
  final Object? data;
  if (reportType == null) {
    data = await db.rpc('create_daily_project_report_export_job_v1', params: {
      'p_organization_id': organizationId,
      'p_date_from': dateFrom,
      'p_date_to': dateTo,
      'p_user_id': null,
      'p_team_scoped': true,
      'p_user_ids': userIds,
      'p_format': 'csv',
    });
  } else {
    data = await db.rpc('create_expense_report_export_job_v1', params: {
      'p_organization_id': organizationId,
      'p_report_type': reportType,
      'p_filters': {
        if (category != 'all') 'category': category,
        if (userIds.isNotEmpty) 'user_ids': userIds,
        if (dateFrom != null) 'date_from': dateFrom,
        if (dateTo != null) 'date_to': dateTo,
        if (customFieldFilters.isNotEmpty) 'custom_field_filters': customFieldFilters,
        if (year != null && year.isNotEmpty) 'year': year,
        if (month != null && month != 'all') 'month': month,
        if (week != null && week != 'all') 'week': week,
      },
      'p_team_scoped': true,
      'p_format': 'csv',
    });
  }
  return '${(data as Map)['job_id']}';
}

/// Same frozen parameters as the original job.
Future<String> retryReport({required String organizationId, required String reportType, required Json parameters}) async {
  final Object? data;
  if (reportType == 'daily_project_report') {
    String? text(String k) => parameters[k] is String ? parameters[k] as String : null;
    data = await db.rpc('create_daily_project_report_export_job_v1', params: {
      'p_organization_id': organizationId,
      'p_date_from': text('date_from'),
      'p_date_to': text('date_to'),
      'p_user_id': text('user_id'),
      'p_team_scoped': true,
      'p_user_ids': parameters['user_ids'] is List ? parameters['user_ids'] : null,
      'p_format': 'csv',
    });
  } else {
    data = await db.rpc('create_expense_report_export_job_v1', params: {
      'p_organization_id': organizationId,
      'p_report_type': reportType,
      'p_filters': parameters,
      'p_team_scoped': true,
      'p_format': 'csv',
    });
  }
  return '${(data as Map)['job_id']}';
}

/// Best effort: a lost nudge leaves the job claimable by a later drain.
Future<void> triggerExportWorker(String jobId) async {
  try {
    await db.functions.invoke('run-report-export-job', body: {'job_id': jobId});
  } catch (e) {
    debugPrint('Export worker: $e');
  }
}

Future<Json?> fetchExportJob(String jobId) => db.from('report_export_jobs').select(_jobColumns).eq('id', jobId).maybeSingle();

Future<Json?> fetchLatestExportJob(String organizationId, String reportType) => db
    .from('report_export_jobs')
    .select(_jobColumns)
    .eq('organization_id', organizationId)
    .eq('report_type', reportType)
    .order('created_at', ascending: false)
    .limit(1)
    .maybeSingle();

/// Signs through the edge function, streams the CSV to a file and opens the
/// share sheet so it can be saved or sent.
Future<void> downloadExportJob(String jobId, String? filename) async {
  final Object? data;
  try {
    data = (await db.functions.invoke('get-report-export-download-url', body: {'job_id': jobId})).data;
  } on FunctionException {
    throw Exception('The report file is temporarily unavailable. Please try again in a moment.');
  }
  final map = data is Map ? data : const {};
  if (map['error'] != null) throw Exception('${map['error']}');
  final url = map['signedUrl'] as String?;
  if (url == null || url.isEmpty) throw Exception('Could not create a download link.');

  final name = ((map['filename'] ?? filename ?? 'daily-project-report.csv') as String).replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
  final client = http.Client();
  try {
    final response = await client.send(http.Request('GET', Uri.parse(url)));
    if (response.statusCode != 200) {
      throw Exception(response.statusCode == 404 || response.statusCode == 400 ? 'object not found' : 'download failed');
    }
    final file = File('${(await getTemporaryDirectory()).path}/$name');
    final sink = file.openWrite();
    try {
      await sink.addStream(response.stream);
    } finally {
      await sink.close();
    }
    await SharePlus.instance.share(ShareParams(files: [XFile(file.path, mimeType: 'text/csv')]));
  } finally {
    client.close();
  }
}

// ── Messages ────────────────────────────────────────────────────────────────

String classifyReportViewError(Object err) {
  final raw = errorText(err).toLowerCase();
  final code = err is PostgrestException ? (err.code ?? '') : '';
  if (RegExp(r'expired|no longer available|object not found|not found in storage|report not found|42704').hasMatch('$raw $code')) {
    return 'expired';
  }
  if (RegExp(r'not permitted|permission|42501|forbidden|not authori[sz]ed').hasMatch(raw)) return 'not_permitted';
  return 'failed';
}

String reportViewErrorMessage(String kind) => switch (kind) {
      'expired' => 'This report has expired. Generate it again to view or download it.',
      'not_permitted' => "You don't have access to view this report.",
      _ => 'Failed to load report. Please try again.',
    };

String reportDownloadErrorMessage(Object err) => classifyReportViewError(err) == 'expired'
    ? 'This report file has expired. Generate the report again to download it.'
    : 'The file could not be downloaded. Please try again.';

const _timeoutMessage =
    'Report generation took too long while processing a large data set. Please try again. If it continues, contact support.';
const _genericMessage = 'The report could not be generated. Please try again. If it continues, contact support.';

String friendlyJobFailureMessage(Object? raw) {
  final text = '${raw ?? ''}'.trim();
  if (text.isEmpty) return _genericMessage;
  final m = text.toLowerCase();
  if (m.contains('statement timeout') || m.contains('canceling statement') || m.contains('57014')) return _timeoutMessage;
  if (RegExp(r'^(timeline )?page \d+:').hasMatch(m) ||
      m.startsWith('plan:') ||
      m.contains('pgrst') ||
      m.contains('violates') ||
      m.contains('function public.') ||
      m.contains('syntax error')) {
    return _genericMessage;
  }
  return text;
}

String reportStartErrorMessage(Object err) => classifyReportViewError(err) == 'not_permitted'
    ? "You don't have access to generate this report."
    : friendlyJobFailureMessage(errorText(err));
