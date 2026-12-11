// Ports of expenseAttachmentManifest.ts, receiptFinalization.ts, receiptFileUrl.ts,
// attachmentRemoval.ts, expenseAttachmentTempPaths.ts and expenseBatchAttachments.ts.
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/db.dart';
import '../../core/session.dart' show DbRow;
import 'util.dart';

const maxTotalBytes = 50 * 1024 * 1024;

class ReceiptMeta {
  ReceiptMeta(this.filename, this.fileSize, this.contentType);
  final String filename, contentType;
  final int fileSize;
}

/// One attachment as listed in the upload card.
class Attachment {
  Attachment(
      {required this.id,
      required this.filename,
      required this.contentType,
      required this.url,
      this.size = 0,
      this.storagePath});
  final String id, filename, contentType, url;
  final int size;
  final String? storagePath;
}

String publicReceiptUrl(String path) => db.storage.from('receipts').getPublicUrl(path);

/// Temp object names found in receipt URLs under temp/{userId}/.
Set<String> tempNamesFromUrls(String userId, Iterable<String> urls) {
  final pattern = RegExp('(?:/|^)temp/${RegExp.escape(userId)}/([^/?#]+)', caseSensitive: false);
  final out = <String>{};
  for (final url in urls) {
    final m = pattern.firstMatch(url);
    if (m == null) continue;
    var name = m.group(1)!;
    try {
      name = Uri.decodeComponent(name);
    } catch (_) {}
    out.add(name);
  }
  return out;
}

Set<String> tempNamesForUrl(String userId, String url, [Map<String, String>? pathByUrl]) {
  final mapped = pathByUrl?[url];
  return {?mapped, ...tempNamesFromUrls(userId, [url])};
}

/// What this form session has uploaded.
class ReceiptRegistry {
  final tempNames = <String>{};
  final meta = <String, ReceiptMeta>{};
  final pathByUrl = <String, String>{};
  final blobs = <String, Uint8List>{};

  void register(Attachment a, Uint8List? bytes, String userId) {
    tempNames.addAll(tempNamesForUrl(userId, a.url));
    final path = a.storagePath;
    if (path == null) return;
    tempNames.add(path);
    pathByUrl[a.url] = path;
    meta[path] = ReceiptMeta(a.filename, a.size, a.contentType.isEmpty ? 'image/jpeg' : a.contentType);
    if (bytes != null) blobs[path] = bytes;
  }

  void remove(Attachment a, String userId) {
    final stored = a.storagePath;
    final mapped = pathByUrl[a.url];
    final names = <String>{?stored, ?mapped, ...tempNamesForUrl(userId, a.url)};
    pathByUrl.remove(a.url);
    for (final n in names) {
      tempNames.remove(n);
      meta.remove(n);
      blobs.remove(n);
    }
  }

  void clear() {
    tempNames.clear();
    meta.clear();
    pathByUrl.clear();
    blobs.clear();
  }
}

List<String> finalizeManifest(
    String userId, List<String> visible, Set<String> persisted, Map<String, String> pathByUrl) {
  final out = <String>{};
  for (final url in visible) {
    if (url.isEmpty || persisted.contains(url)) continue;
    out.addAll(tempNamesForUrl(userId, url, pathByUrl));
  }
  return out.toList();
}

class _Finalized {
  _Finalized(this.filename, this.status, this.resolvedPath, this.fileUrl);
  final String filename, status;
  final String? resolvedPath, fileUrl;
}

Future<List<_Finalized>> _invokeFinalize(
    String expenseId, String userId, List<String> names, Map<String, ReceiptMeta> meta, Set<String> cached) async {
  Object? data;
  try {
    final res = await db.functions.invoke('finalize-expense-receipts', body: {
      'expenseId': expenseId,
      'receipts': [
        for (final n in names)
          {'filename': n, 'contentType': meta[n]?.contentType ?? 'image/jpeg', 'fileSize': meta[n]?.fileSize ?? 0},
      ],
    });
    data = res.data;
  } catch (e) {
    debugPrint('finalize-expense-receipts unavailable: $e');
  }
  if (data is! Map || data['ok'] == false || data['results'] is! List) {
    return [
      for (final n in names)
        cached.contains(n)
            ? _Finalized(n, 'temporary_fallback', 'temp/$userId/$n', publicReceiptUrl('temp/$userId/$n'))
            : _Finalized(n, 'failed', null, null),
    ];
  }
  return [
    for (final r in data['results'] as List)
      _Finalized('${r['filename']}', '${r['status']}', r['resolvedPath'] as String?, r['fileUrl'] as String?),
  ];
}

/// New rows use the public base URL, not the function's internal host.
String _canonicalUrl(String? fileUrl) {
  final url = (fileUrl ?? '').trim();
  final internal = RegExp(r'^https?://(?:supabase-kong|kong|localhost|127\.0\.0\.1|host\.docker\.internal)(?::\d+)?(?=/)',
      caseSensitive: false);
  if (url.isEmpty || !internal.hasMatch(url)) return url;
  return url.replaceFirst(internal, Uri.parse(publicReceiptUrl('x')).origin);
}

/// Inserts one attachment row per finalized file, two at a time. Returns (finalized, fallback).
Future<(int, int)> _insertRows(List<_Finalized> results, Future<void> Function(_Finalized) insert) async {
  var next = 0, finalized = 0, fallback = 0;
  Future<void> worker() async {
    while (next < results.length) {
      final r = results[next++];
      if (r.status == 'failed') continue;
      try {
        await insert(r);
      } on PostgrestException catch (e) {
        debugPrint('attachment insert error ${r.filename}: ${e.message}');
        continue;
      }
      if (r.status == 'finalized') finalized++;
      if (r.status == 'temporary_fallback') fallback++;
    }
  }

  await Future.wait([worker(), worker()]);
  return (finalized, fallback);
}

Map<String, dynamic> _row(String expenseId, String org, String userId, _Finalized r, ReceiptMeta? m, String url) => {
      'expense_id': expenseId,
      'organization_id': org,
      'file_url': url,
      'filename': m == null || m.filename.isEmpty ? r.filename : m.filename,
      'content_type': m?.contentType ?? 'image/jpeg',
      'uploaded_by': userId,
      'file_size': (m?.fileSize ?? 0) > 0 ? m!.fileSize : null,
      'storage_path': r.resolvedPath,
    };

/// finalizeAndLinkReceipts. Returns (finalized, temporary fallback).
Future<(int, int)> finalizeAndLink(
    {required String expenseId,
    required String org,
    required String userId,
    required List<String> manifest,
    required ReceiptRegistry registry}) async {
  final results =
      await _invokeFinalize(expenseId, userId, manifest, registry.meta, registry.blobs.keys.toSet());
  return _insertRows(results, (r) async {
    await db
        .from('attachments')
        .insert(_row(expenseId, org, userId, r, registry.meta[r.filename], _canonicalUrl(r.fileUrl)));
  });
}

Future<void> moveBatchTempFiles(
    String expenseId, String userId, String org, List<String> names, Map<String, ReceiptMeta> meta) async {
  if (names.isEmpty) return;
  final results = await _invokeFinalize(expenseId, userId, names, meta, const {});
  final (finalized, fallback) = await _insertRows(results, (r) async {
    await db.from('attachments').insert(_row(expenseId, org, userId, r, meta[r.filename], r.fileUrl ?? ''));
  });
  if (finalized == 0 && fallback == 0) {
    throw AppError('Failed to attach uploaded bill photos. Please re-upload and try again.');
  }
}

Future<void> copyAttachments(String sourceId, String targetId, String userId, String org) async {
  final rows = await soft(db
      .from('attachments')
      .select('filename, content_type, file_url, file_size')
      .eq('expense_id', sourceId)
      .eq('organization_id', org)
      .isFilter('deleted_at', null));
  if (rows == null || rows.isEmpty) throw AppError('Shared receipt could not be linked to this expense.');
  for (final row in rows) {
    final url = row['file_url'] as String;
    final base = (row['filename'] as String?) ?? 'receipt-${DateTime.now().millisecondsSinceEpoch}';
    var source = '$sourceId/$base';
    if (url.contains('/receipts/')) source = Uri.decodeComponent(url.split('/receipts/')[1].split('?').first);
    final dest = '$targetId/${DateTime.now().millisecondsSinceEpoch}-$base';
    try {
      await db.storage.from('receipts').copy(source, dest);
    } catch (e) {
      debugPrint('copyAttachments: $e');
      continue;
    }
    await soft(db.from('attachments').insert({
      'expense_id': targetId,
      'organization_id': org,
      'file_url': publicReceiptUrl(dest),
      'filename': row['filename'],
      'content_type': row['content_type'],
      'uploaded_by': userId,
      'file_size': row['file_size'],
    }));
  }
}

int _total(Iterable<DbRow> rows) => rows.fold(0, (s, r) => s + (int.tryParse('${r['file_size'] ?? 0}') ?? 0));

String _mb(int bytes) => (bytes / (1024 * 1024)).toStringAsFixed(2);

/// Batch version (counts removed rows too, as on the website).
Future<void> enforceBatchAttachmentSize(String expenseId, String org) async {
  final List<DbRow> data;
  try {
    data = await db.from('attachments').select('file_size').eq('expense_id', expenseId).eq('organization_id', org);
  } catch (_) {
    throw AppError('Failed to validate total attachment size.');
  }
  final total = _total(data);
  if (total > maxTotalBytes) throw AppError('Total attachment size is ${_mb(total)}MB, which exceeds the 50MB limit.');
}

/// Single-form version. Returns the number of live attachments.
Future<int> enforceAttachmentSize(String expenseId, String org) async {
  final List<DbRow> data;
  try {
    data = await db
        .from('attachments')
        .select('file_size, deleted_at')
        .eq('expense_id', expenseId)
        .eq('organization_id', org);
  } catch (_) {
    throw AppError('Failed to validate total attachment size. Please try again.');
  }
  final live = data.where((r) => r['deleted_at'] == null).toList();
  final total = _total(live);
  if (total > maxTotalBytes) {
    throw AppError(
        'Total attachment size is ${_mb(total)}MB, which exceeds the 50MB limit. Please remove some files and try again.');
  }
  return live.length;
}

/// Metadata-only removal; the stored file is never deleted.
Future<void> removeAttachmentSafely(String id, {String? reason, required String source}) async {
  if (id.isEmpty || id.startsWith('temp-')) return;
  try {
    await db.rpc('soft_delete_attachment', params: {'p_attachment_id': id, 'p_reason': reason, 'p_source': source});
  } on PostgrestException catch (e) {
    if (e.code != 'PGRST202' && !e.message.contains('soft_delete_attachment')) rethrow;
    await db.from('attachments').delete().eq('id', id);
  }
}

/// After an attach-first retry: unlink rows that are not in the submitted set.
Future<void> reconcileAttachments(String expenseId, String org, List<String> wanted) async {
  final data = await db.from('attachments').select('*').eq('expense_id', expenseId).eq('organization_id', org);
  final rows = data.where((r) => r['deleted_at'] == null).toList()
    ..sort((a, b) => '${a['created_at'] ?? ''}'.compareTo('${b['created_at'] ?? ''}'));
  final kept = <String>{};
  for (final r in rows) {
    final value = '${r['storage_path'] ?? r['file_url'] ?? ''}'.split('?').first.split('#').first;
    final segments = value.split('/').where((s) => s.isNotEmpty);
    if (segments.isEmpty) continue;
    var name = segments.last;
    try {
      name = Uri.decodeComponent(name);
    } catch (_) {}
    if (!wanted.contains(name) || !kept.add(name)) {
      await removeAttachmentSafely(r['id'] as String,
          reason: 'not_in_submitted_set', source: 'expense_form_reconcile');
    }
  }
}
