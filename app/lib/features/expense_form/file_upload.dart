// Port of src/components/FileUpload.tsx.
import 'dart:async';
import 'dart:math';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show FileOptions;

import '../../core/db.dart';
import '../../core/i18n.dart';
import '../../core/session.dart' show session;
import '../../core/theme.dart';
import '../../widgets/ui.dart' show isTight, showToast;
import '../expenses/attachments.dart';
import '../expenses/web_ui.dart';
import 'receipts.dart';
import 'util.dart';

const _maxFileBytes = 10 * 1024 * 1024;
const _mimeByExtension = {
  'png': 'image/png',
  'jpg': 'image/jpeg',
  'jpeg': 'image/jpeg',
  'heic': 'image/heic',
  'heif': 'image/heif',
  'pdf': 'application/pdf',
};

String formatFileSize(int bytes) {
  if (bytes <= 0) return '0 Bytes';
  const sizes = ['Bytes', 'KB', 'MB', 'GB'];
  final i = min((log(bytes) / log(1024)).floor(), 3);
  var s = (bytes / pow(1024, i)).toStringAsFixed(2);
  s = s.replaceFirst(RegExp(r'\.?0+$'), '');
  return '$s ${sizes[i]}';
}

class _Picked {
  _Picked(this.name, this.length, this.read);
  final String name;
  final int? length;
  final Future<Uint8List> Function() read;
}

class _Failed {
  _Failed(this.name, this.bytes, this.contentType, this.error);
  final String name, contentType, error;
  final Uint8List? bytes;
}

class FileUploadCard extends StatefulWidget {
  const FileUploadCard({
    super.key,
    required this.expenseId,
    required this.items,
    required this.onUploaded,
    required this.onRemoved,
    this.onBeforePick,
    this.onBusy,
    this.required = false,
  });

  /// A bill is needed to submit.
  final bool required;

  /// Null for a new expense (files go to temp/{userId}/).
  final String? expenseId;
  final List<Attachment> items;
  final void Function(Attachment attachment, Uint8List bytes) onUploaded;
  final void Function(Attachment attachment) onRemoved;
  final VoidCallback? onBeforePick;
  final ValueChanged<bool>? onBusy;

  @override
  State<FileUploadCard> createState() => _FileUploadCardState();
}

class _FileUploadCardState extends State<FileUploadCard> with AutomaticKeepAliveClientMixin {
  // Uploads and their failures must survive scrolling off screen.
  @override
  bool get wantKeepAlive => true;

  bool _busy = false;
  bool _cancelled = false;
  String _phase = '';
  final _failed = <_Failed>[];

  void _setBusy(bool v) {
    if (mounted) setState(() => _busy = v);
    widget.onBusy?.call(v);
  }

  void _toast(String title, [String? message, bool error = false]) {
    if (mounted) showToast(context, title, message: message, error: error);
  }

  Future<void> _pick(String source) async {
    widget.onBeforePick?.call();
    try {
      final List<_Picked> picked;
      if (source == 'files') {
        final files = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: _mimeByExtension.keys.toList());
        picked = [for (final f in files) _Picked(f.name, f.lengthSync(), f.readAsBytes)];
      } else {
        final picker = ImagePicker();
        final List<XFile> images;
        if (source == 'camera') {
          final shot = await picker.pickImage(source: ImageSource.camera, maxWidth: 2560, maxHeight: 2560, imageQuality: 85);
          images = [?shot];
        } else {
          images = await picker.pickMultiImage(maxWidth: 2560, maxHeight: 2560, imageQuality: 85);
        }
        picked = [for (final x in images) _Picked(x.name, null, x.readAsBytes)];
      }
      if (picked.isEmpty) return;
      await _uploadAll(picked);
    } catch (e) {
      _toast(t('common:uploadFile.failed'), messageOf(e), true);
    }
  }

  Future<void> _uploadAll(List<_Picked> files) async {
    final userId = session.userId;
    if (userId.isEmpty) return _toast(t('common:uploadFile.failed'), t('common:uploadFile.mustLogin'), true);
    _cancelled = false;
    _setBusy(true);
    var total = widget.items.fold<int>(0, (s, a) => s + a.size);
    for (final f in files) {
      if (_cancelled) break;
      Uint8List? bytes;
      var contentType = 'image/jpeg';
      var name = f.name;
      try {
        if (mounted) setState(() => _phase = t('common:uploadFile.preparing'));
        final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
        if (ext.isNotEmpty && !_mimeByExtension.containsKey(ext)) {
          throw AppError('Only PNG/JPG/HEIC image files and PDF files are allowed for bill uploads');
        }
        contentType = _mimeByExtension[ext] ?? 'image/jpeg';
        final tooBig = contentType == 'application/pdf';
        if (f.length != null && f.length! > 150 * 1024 * 1024) {
          throw AppError(
              'This file is far larger than any phone photo. Please take the photo again.');
        }
        bytes = await f.read();
        if (!name.contains('.') || name == 'image') {
          name = 'receipt-${DateTime.now().millisecondsSinceEpoch}.${contentType == 'application/pdf' ? 'pdf' : 'jpg'}';
        }
        if (bytes.length > _maxFileBytes) {
          throw AppError(tooBig
              ? 'This file is ${(bytes.length / (1024 * 1024)).toStringAsFixed(1)} MB. PDF bills can be up to 10 MB - please use a smaller PDF, or photograph the bill instead.'
              : 'This photo could not be reduced enough to upload. Please retake it with the bill filling the frame.');
        }
        if (total + bytes.length > maxTotalBytes) {
          throw AppError('Bills attached to this expense are too large in total (limit 50 MB). Remove one and try again.');
        }
        await _upload(userId, name, contentType, bytes);
        total += bytes.length;
      } catch (e) {
        final message = messageOf(e);
        _failed.add(_Failed(name, bytes, contentType, message));
        _toast(t('common:uploadFile.failed'), message, true);
      }
    }
    _setBusy(false);
  }

  Future<void> _upload(String userId, String name, String contentType, Uint8List bytes) async {
    if (mounted) setState(() => _phase = t('common:uploadFile.uploading'));
    final slow = Timer(const Duration(seconds: 20), () {
      if (mounted) setState(() => _phase = t('common:uploadFile.slow', null, _phase));
    });
    try {
      final ms = DateTime.now().millisecondsSinceEpoch;
      final random = Random().nextInt(1 << 32).toRadixString(36);
      final fileName = '$ms-$random.${name.split('.').last}';
      final existing = widget.expenseId;
      final path = existing == null ? 'temp/$userId/$fileName' : '$existing/$fileName';
      try {
        await db.storage.from('receipts').uploadBinary(path, bytes,
            fileOptions: FileOptions(cacheControl: '3600', upsert: true, contentType: contentType));
      } catch (e) {
        throw AppError('Failed to upload file: ${messageOf(e)}');
      }
      final url = publicReceiptUrl(path);
      var id = 'temp-$ms-$fileName';
      if (existing != null) {
        final row = await db
            .from('attachments')
            .insert({
              'expense_id': existing,
              'organization_id': session.organizationId,
              'file_url': url,
              'filename': name,
              'content_type': contentType,
              'uploaded_by': userId,
              'file_size': bytes.length,
              'storage_path': path,
            })
            .select()
            .single();
        id = row['id'] as String;
      }
      widget.onUploaded(
        Attachment(id: id, filename: name, contentType: contentType, url: url, size: bytes.length, storagePath: fileName),
        bytes,
      );
      _toast(t('common:uploadFile.success'), '$name uploaded (${formatFileSize(bytes.length)})');
    } finally {
      slow.cancel();
    }
  }

  Future<void> _retry(_Failed f) async {
    setState(() => _failed.remove(f));
    final bytes = f.bytes;
    if (bytes == null) return;
    await _uploadAll([_Picked(f.name, bytes.length, () async => bytes)]);
  }

  Future<void> _remove(Attachment a) async {
    try {
      await removeAttachmentSafely(a.id, source: 'file_upload_component');
      widget.onRemoved(a);
      _toast(t('common:uploadFile.deleted'), t('common:uploadFile.deletedHint', {'name': a.filename}));
    } catch (e) {
      final message = messageOf(e);
      _toast(t('common:uploadFile.deleteFailed'),
          message.isEmpty ? t('common:uploadFile.deleteFailedHint') : message, true);
    }
  }

  /// The phone browser's file chooser offers the photo library and files.
  Future<void> _choose() async {
    final source = await showModalBottomSheet<String>(
      context: context,
      useRootNavigator: true,
      builder: (ctx) => SafeArea(
        child: Material(
          type: MaterialType.transparency,
          child: ListView(shrinkWrap: true, children: [
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: Text(t('common:uploadFile.photos', null, 'Photos')),
              onTap: () => Navigator.pop(ctx, 'gallery'),
            ),
            ListTile(
              leading: const Icon(Icons.insert_drive_file_outlined),
              title: Text(t('common:uploadFile.files', null, 'Files')),
              onTap: () => Navigator.pop(ctx, 'files'),
            ),
          ]),
        ),
      ),
    );
    if (source != null && mounted) await _pick(source);
  }

  Widget _row({required Widget child, Color? border, Color? color}) => Container(
        margin: const EdgeInsets.only(top: 8),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
            color: color, border: Border.all(color: border ?? AppColors.border), borderRadius: BorderRadius.circular(8)),
        child: child,
      );

  Widget _name(String name, String detail, {Color? color}) => Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: twSmMedium),
          if (detail.isNotEmpty) Text(detail, style: twXs.copyWith(color: color ?? AppColors.mutedForeground)),
        ]),
      );

  Widget _action(IconData icon, String tooltip, VoidCallback? onPressed) => IconButton(
      tooltip: tooltip, visualDensity: VisualDensity.compact, icon: Icon(icon, size: 16), onPressed: onPressed);

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final max = formatFileSize(maxTotalBytes);
    return WebCard(
      title: t('common:uploadFile.cardTitle'),
      titleSize: 18,
      titleLeading: const Icon(Icons.file_upload_outlined, size: 20),
      description: t('common:uploadFile.cardDescription'),
      gap: 0,
      headerGap: 16,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        CustomPaint(
          painter: const _DashedBorder(),
          child: Padding(
            padding: EdgeInsets.all(isTight(context) ? 12 : 16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Icon(Icons.file_upload_outlined, size: 32, color: AppColors.mutedForeground),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                style: const ButtonStyle(minimumSize: WidgetStatePropertyAll(Size(40, 44))),
                onPressed: _busy ? null : _choose,
                icon: const Icon(Icons.file_upload_outlined, size: 16),
                label: Text(t('common:uploadFile.chooseFiles')),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                    backgroundColor: Tw.blue50, side: const BorderSide(color: Tw.blue300), minimumSize: const Size(40, 44)),
                onPressed: _busy ? null : () => _pick('camera'),
                icon: const Icon(Icons.photo_camera_outlined, size: 16),
                label: Text(t('common:uploadFile.takePhoto')),
              ),
              const SizedBox(height: 8),
              Text(t('common:uploadFile.dropHintMobile'), textAlign: TextAlign.center, style: twSmMuted),
              const SizedBox(height: 8),
              Text.rich(
                TextSpan(style: twXsMuted, children: [
                  TextSpan(text: t('common:uploadFile.fileTypesHint')),
                  if (widget.required)
                    TextSpan(
                        text: ' * ${t('common:uploadFile.requiredForSubmission')}',
                        style: const TextStyle(color: Tw.red500, fontWeight: FontWeight.w500)),
                ]),
                textAlign: TextAlign.center,
              ),
              if (_busy) ...[
                const SizedBox(height: 16),
                const LinearProgressIndicator(),
                const SizedBox(height: 8),
                Text(_phase, textAlign: TextAlign.center, style: twSmMuted),
                TextButton(
                  onPressed: () => _cancelled = true,
                  child: Text(t('common:cancel', null, 'Cancel')),
                ),
              ],
            ]),
          ),
        ),
        if (_failed.isNotEmpty) ...[
          const SizedBox(height: 16),
          Text('Failed uploads', style: twSmMedium.copyWith(color: AppColors.destructive)),
          for (final f in _failed)
            _row(
              border: AppColors.destructive.withValues(alpha: 0.3),
              color: AppColors.destructive.withValues(alpha: 0.05),
              child: Row(children: [
                Icon(Icons.description_outlined, size: 16, color: AppColors.destructive),
                const SizedBox(width: 12),
                _name(f.name, f.error, color: AppColors.destructive),
                f.bytes == null
                    ? _action(Icons.close, 'Remove', () => setState(() => _failed.remove(f)))
                    : TextButton(onPressed: _busy ? null : () => _retry(f), child: const Text('Retry')),
              ]),
            ),
        ],
        if (widget.items.isNotEmpty) ...[
          const SizedBox(height: 16),
          Wrap(alignment: WrapAlignment.spaceBetween, spacing: 8, children: [
            Text(t('common:uploadFile.uploadedFiles'), style: const TextStyle(fontWeight: FontWeight.w500)),
            Text(
                t('common:uploadFile.totalSize',
                    {'current': formatFileSize(widget.items.fold<int>(0, (s, a) => s + a.size)), 'max': max}),
                style: twXsMuted),
          ]),
          for (final a in widget.items)
            _row(
              child: Row(children: [
                Icon(a.contentType.startsWith('image/') ? Icons.image_outlined : Icons.description_outlined, size: 16),
                const SizedBox(width: 12),
                _name(
                    a.filename,
                    [if (a.contentType.isNotEmpty) a.contentType, if (a.size > 0) formatFileSize(a.size)].join(' • ')),
                _action(
                    Icons.visibility_outlined,
                    'View',
                    () => showAttachmentPreview(context,
                        url: a.url,
                        contentType: a.contentType,
                        filename: a.filename,
                        uploadedBy: session.userId,
                        expenseId: widget.expenseId)),
                _action(Icons.close, 'Remove', _busy ? null : () => _remove(a)),
              ]),
            ),
        ],
      ]),
    );
  }
}

/// The upload area's dashed outline.
class _DashedBorder extends CustomPainter {
  const _DashedBorder();

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = AppColors.mutedForeground.withValues(alpha: 0.25)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    final path = Path()..addRRect(RRect.fromRectAndRadius((Offset.zero & size).deflate(1), const Radius.circular(8)));
    for (final metric in path.computeMetrics()) {
      for (var d = 0.0; d < metric.length; d += 10) {
        canvas.drawPath(metric.extractPath(d, d + 6), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DashedBorder oldDelegate) => false;
}
