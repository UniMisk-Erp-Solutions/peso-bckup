import 'package:flutter/material.dart';

import '../../core/db.dart';
import '../../core/session.dart' show session;
import '../../core/theme.dart';
import '../../widgets/ui.dart';
import 'common.dart';

class RecycleBinPanel extends StatefulWidget {
  const RecycleBinPanel({super.key, required this.onCountChange, required this.refreshToken});
  final ValueChanged<int> onCountChange;
  final int refreshToken;

  @override
  State<RecycleBinPanel> createState() => _RecycleBinPanelState();
}

class _RecycleBinPanelState extends State<RecycleBinPanel> {
  List<Json> _items = [];
  bool _loading = true;
  String? _error, _restoring;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void didUpdateWidget(RecycleBinPanel old) {
    super.didUpdateWidget(old);
    if (old.refreshToken != widget.refreshToken) _refresh();
  }

  Future<void> _refresh() async {
    final org = session.organizationId;
    if (org == null) {
      setState(() => _loading = false);
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    var items = <Json>[];
    String? error;
    try {
      final data = await db.rpc('list_trashed_expenses_v1', params: {'p_organization_id': org});
      if (data is List) items = [for (final r in data) Map<String, dynamic>.from(r as Map)];
    } catch (e) {
      error = errorText(e);
    }
    if (!mounted) return;
    setState(() {
      _items = items;
      _error = error;
      _loading = false;
    });
    widget.onCountChange(items.length);
  }

  Future<void> _restore(Json item) async {
    setState(() => _restoring = '${item['id']}');
    try {
      final data = await db.rpc('restore_trashed_expense_v1', params: {'p_expense_id': item['id']});
      if (data is! Map || data['ok'] != true) throw Exception('Failed to restore expense');
      if (!mounted) return;
      showToast(context, 'Expense Restored', message: '"${item['title'] ?? ''}" is back in your Drafts.');
      await _refresh();
    } catch (e) {
      if (mounted) showToast(context, 'Error', message: errorText(e), error: true);
    }
    if (mounted) setState(() => _restoring = null);
  }

  String _countdown(Object? purgeAfter) {
    final d = parseDate(purgeAfter);
    final days = d == null ? 0 : (d.difference(DateTime.now()).inMilliseconds / 86400000).ceil();
    if (days <= 0) return 'Deletes today';
    return days == 1 ? 'Deletes tomorrow' : '$days days remaining';
  }

  static final _muted = TextStyle(color: AppColors.mutedForeground, fontSize: 13);

  @override
  Widget build(BuildContext context) {
    return AppCard(
      title: 'Recycle Bin',
      subtitle:
          "Deleted expenses stay here for 30 days so you can restore them, then they're automatically removed for good.",
      child: _loading
          ? const LoadingView()
          : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (_error != null)
                Text(_error!, textAlign: TextAlign.center, style: TextStyle(color: AppColors.destructive))
              else if (_items.isEmpty) ...[
                Text('The Recycle Bin is empty.', textAlign: TextAlign.center, style: _muted),
                Text('Expenses you delete from Drafts appear here and can be restored for 30 days.',
                    textAlign: TextAlign.center, style: _muted),
              ],
              for (final item in _items)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Divider(height: 1),
                    const SizedBox(height: 10),
                    Text('${item['title'] ?? ''}', style: const TextStyle(fontWeight: FontWeight.w600)),
                    Text('${item['destination'] ?? ''}'.isEmpty ? '—' : '${item['destination']}', style: _muted),
                    Text(formatINR(toNum(item['total_amount'])), style: const TextStyle(fontWeight: FontWeight.w600)),
                    Text('Expense Date: ${formatDate(item['trip_start'])}', style: _muted),
                    Text('Deleted On: ${formatDate(item['deleted_at'], 'MMM d, yyyy h:mm a')}', style: _muted),
                    const SizedBox(height: 6),
                    Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                      Pill(_countdown(item['purge_after']), AppColors.mutedForeground),
                      FilledButton.icon(
                        onPressed: _restoring == '${item['id']}' ? null : () => _restore(item),
                        icon: const Icon(Icons.replay, size: 18),
                        label: Text(_restoring == '${item['id']}' ? 'Restoring…' : 'Restore'),
                      ),
                    ]),
                  ]),
                ),
            ]),
    );
  }
}
