import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/db.dart';
import '../../widgets/ui.dart';

// Port of src/lib/attachmentPreview.ts (public `receipts` bucket).
String _publicUrl(String key) => db.storage.from('receipts').getPublicUrl(key).trim();

String normalizeReceiptPublicUrl(String url) {
  var raw = url.trim();
  if (raw.isEmpty) return raw;
  try {
    final origin = Uri.parse(_publicUrl('x')).origin;
    raw = raw.replaceAll(RegExp(r'https?://[a-z0-9-]+\.supabase\.co', caseSensitive: false), origin);
    if (raw.startsWith('http://') || raw.startsWith('https://')) {
      const receipts = '/storage/v1/object/public/receipts/';
      const legacy = '/storage/v1/object/public/expense-attachments/';
      if (raw.contains(receipts)) {
        final key = raw.split(receipts)[1].split('?').first;
        if (key.isNotEmpty) return _publicUrl(Uri.decodeComponent(key));
      }
      if (raw.contains(legacy)) return _publicUrl(raw.split(legacy)[1].split('?').first);
      final signed = RegExp(r'/storage/v1/object/sign/receipts/([^?]+)').firstMatch(raw);
      if (signed != null) return _publicUrl(Uri.decodeComponent(signed[1]!));
      return raw.split('?').first;
    }
    for (final prefix in const ['receipts/', 'expense-attachments/']) {
      if (raw.startsWith(prefix)) return _publicUrl(raw.substring(prefix.length).split('?').first);
    }
    return _publicUrl(raw.split('?').first);
  } catch (_) {
    return raw;
  }
}

String? _storagePath(String url) {
  final raw = url.trim();
  if (raw.isEmpty) return null;
  if (raw.startsWith('http://') || raw.startsWith('https://')) {
    for (final marker in const [
      '/object/public/receipts/',
      '/object/public/expense-attachments/',
      '/object/sign/receipts/',
    ]) {
      final i = raw.indexOf(marker);
      if (i >= 0) {
        final key = raw.substring(i + marker.length).split('?').first;
        try {
          return key.isEmpty ? null : Uri.decodeComponent(key);
        } catch (_) {
          return key;
        }
      }
    }
    return null;
  }
  for (final prefix in const ['receipts/', 'expense-attachments/']) {
    if (raw.startsWith(prefix)) return raw.substring(prefix.length).split('?').first;
  }
  return raw.contains('://') || raw.startsWith('/') ? null : raw.split('?').first;
}

Future<Uint8List?> _get(String url) async {
  try {
    final r = await http.get(Uri.parse(url));
    return r.statusCode >= 200 && r.statusCode < 300 && r.bodyBytes.isNotEmpty ? r.bodyBytes : null;
  } catch (_) {
    return null;
  }
}

class LoadedFile {
  LoadedFile(this.bytes, this.path);
  final Uint8List bytes;
  final String? path;
}

Future<LoadedFile?> loadAttachment(String url, {String? uploadedBy, String? expenseId}) async {
  final path = _storagePath(url);
  if (path == null) {
    if (!url.startsWith('http')) return null;
    final b = await _get(url);
    return b == null ? null : LoadedFile(b, null);
  }
  final name = path.split('/').where((s) => s.isNotEmpty).lastOrNull ?? path;
  final temp = path.startsWith('temp/');
  final candidates = {
    path,
    if (uploadedBy != null && uploadedBy.isNotEmpty && !temp) 'temp/$uploadedBy/$name',
    if (expenseId != null && expenseId.isNotEmpty && temp) '$expenseId/$name',
  };
  for (final candidate in candidates) {
    var bytes = await _get(_publicUrl(candidate));
    if (bytes == null) {
      try {
        bytes = await db.storage.from('receipts').download(candidate);
      } catch (_) {}
    }
    if (bytes == null) {
      try {
        bytes = await _get(await db.storage.from('receipts').createSignedUrl(candidate, 3600));
      } catch (_) {}
    }
    if (bytes != null) return LoadedFile(bytes, candidate);
  }
  return null;
}

bool isPdfAttachment(String url, String? contentType) =>
    (contentType ?? '').toLowerCase().contains('pdf') || url.split('?').first.toLowerCase().endsWith('.pdf');

/// Server-side rendition of an image the phone cannot decode (HEIC).
Future<Uint8List?> _rendition(String path) async {
  for (final ext in const ['jpg', 'webp']) {
    final b = await _get(_publicUrl('derived/$path.$ext'));
    if (b != null) return b;
  }
  try {
    final r = await db.functions.invoke('convert-heic', body: {'storage_path': path});
    final data = r.data;
    if (data is Map && data['ok'] == true) {
      var key = '${data['storage_path'] ?? ''}';
      if (!key.startsWith('derived/')) key = _storagePath('${data['public_url'] ?? ''}') ?? '';
      if (key.startsWith('derived/') && !key.contains('..')) return await _get(_publicUrl(key));
    }
  } catch (e) {
    debugPrint('convert-heic: $e');
  }
  return null;
}

Future<void> showAttachmentPreview(
  BuildContext context, {
  required String url,
  String? contentType,
  String? filename,
  String? title,
  String? uploadedBy,
  String? expenseId,
}) =>
    showDialog<void>(
      context: context,
      builder: (_) => _Preview(url, contentType, filename, title, uploadedBy, expenseId),
    );

class _Preview extends StatefulWidget {
  const _Preview(this.url, this.contentType, this.filename, this.title, this.uploadedBy, this.expenseId);
  final String url;
  final String? contentType, filename, title, uploadedBy, expenseId;

  @override
  State<_Preview> createState() => _PreviewState();
}

class _PreviewState extends State<_Preview> {
  late final Future<LoadedFile?> _file =
      loadAttachment(widget.url, uploadedBy: widget.uploadedBy, expenseId: widget.expenseId);

  Future<void> _download(Uint8List bytes) async {
    try {
      final name = (widget.filename ?? widget.url.split('?').first.split('/').last).replaceAll(RegExp(r'[\\/]'), '_');
      final file = File('${(await getTemporaryDirectory()).path}/$name');
      await file.writeAsBytes(bytes);
      await SharePlus.instance.share(ShareParams(files: [XFile(file.path, mimeType: widget.contentType)]));
    } catch (e) {
      if (mounted) showToast(context, t('common:error'), message: errorText(e), error: true);
    }
  }

  Widget _message(String text, String hint) => Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.broken_image_outlined, size: 40),
            const SizedBox(height: 8),
            Text(text, textAlign: TextAlign.center),
            const SizedBox(height: 6),
            Text(hint, textAlign: TextAlign.center, style: const TextStyle(fontSize: 12)),
          ]),
        ),
      );

  Widget _unsupported() => _message(
        t('common:attachmentPreview.formatUnsupported', null, "This image format can't be displayed."),
        t('common:attachmentPreview.formatUnsupportedHint', null,
            'The file is intact. Open it externally or download it to view.'),
      );

  Widget _image(LoadedFile file) => InteractiveViewer(
        maxScale: 4,
        minScale: 0.5,
        child: Center(
          child: Image.memory(
            file.bytes,
            fit: BoxFit.contain,
            errorBuilder: (_, _, _) => file.path == null
                ? _unsupported()
                : FutureBuilder<Uint8List?>(
                    future: _rendition(file.path!),
                    builder: (_, r) => r.connectionState != ConnectionState.done
                        ? const LoadingView()
                        : r.data == null
                            ? _unsupported()
                            : Image.memory(r.data!, errorBuilder: (_, _, _) => _unsupported()),
                  ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final pdf = isPdfAttachment(widget.url, widget.contentType);
    return Dialog(
      insetPadding: const EdgeInsets.all(12),
      child: FutureBuilder<LoadedFile?>(
        future: _file,
        builder: (context, snap) {
          final file = snap.data;
          Widget body;
          if (snap.connectionState != ConnectionState.done) {
            body = LoadingView(
                label: pdf ? t('common:attachmentPreview.pdfLoading') : t('common:attachmentPreview.imageLoading'));
          } else if (file == null) {
            body = _message(t('common:attachmentPreview.fileUnavailable'),
                t('common:attachmentPreview.fileUnavailableHint'));
          } else if (pdf) {
            body = PdfPreview(
              build: (_) async => file.bytes,
              useActions: false,
              canChangePageFormat: false,
              canChangeOrientation: false,
              canDebug: false,
            );
          } else {
            body = _image(file);
          }
          return SizedBox(
            width: 720,
            height: MediaQuery.sizeOf(context).height * 0.85,
            child: Column(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 4, 4),
                child: Row(children: [
                  Expanded(
                    child: Text(widget.title ?? t('common:attachmentPreview.title'),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                  ),
                  IconButton(onPressed: () => Navigator.pop(context), icon: const Icon(Icons.close)),
                ]),
              ),
              Expanded(child: body),
              if (file != null)
                // Stacked buttons scroll on a short screen so the file keeps its room.
                ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.3),
                  child: SingleChildScrollView(
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: Wrap(spacing: 8, runSpacing: 8, children: [
                        OutlinedButton.icon(
                          onPressed: () => launchUrl(Uri.parse(file.path == null ? widget.url : _publicUrl(file.path!)),
                              mode: LaunchMode.externalApplication),
                          icon: const Icon(Icons.open_in_new),
                          label: Text(t('common:attachmentPreview.openInNewTab')),
                        ),
                        OutlinedButton.icon(
                          onPressed: () => _download(file.bytes),
                          icon: const Icon(Icons.download),
                          label: Text(t('common:attachmentPreview.download')),
                        ),
                      ]),
                    ),
                  ),
                ),
            ]),
          );
        },
      ),
    );
  }
}
