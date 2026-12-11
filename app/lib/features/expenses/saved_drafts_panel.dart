import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/db.dart';
import '../../core/session.dart' show session;
import '../../core/theme.dart';
import '../../widgets/ui.dart';
import 'common.dart';

class _Draft {
  _Draft(
      {required this.prefill,
      required this.savedAt,
      required this.expiresAt,
      this.status,
      this.expenseId,
      this.serverId,
      this.localRaw});
  final Json prefill;
  final DateTime savedAt, expiresAt;
  final String? status, expenseId, serverId;
  Json? localRaw;
}

String _tripStart(Object? raw) {
  final d = parseDate(raw);
  return d == null ? '' : ymd(d.toLocal());
}

Map<String, String> _stringMap(Object? v) =>
    v is Map ? {for (final e in v.entries) '${e.key}': '${e.value ?? ''}'} : <String, String>{};

class SavedDraftsPanel extends StatefulWidget {
  const SavedDraftsPanel({super.key, required this.knownExpenseIds, required this.onCountChange});
  final Set<String> knownExpenseIds;
  final ValueChanged<int> onCountChange;

  @override
  State<SavedDraftsPanel> createState() => _SavedDraftsPanelState();
}

class _SavedDraftsPanelState extends State<SavedDraftsPanel> {
  List<_Draft> _items = [];
  bool _loading = true;
  String? _error;

  String get _prefsKey => 'expense_backups:${session.userId}';

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<List<Json>> _localEntries() async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(_prefsKey);
      if (raw == null) return [];
      return [
        for (final e in jsonDecode(raw) as List)
          if (e is Map) Map<String, dynamic>.from(e)
      ];
    } catch (_) {
      return [];
    }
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
    final items = <_Draft>[];
    final byExpense = <String, _Draft>{};
    final byServerId = <String, _Draft>{};
    String? error;
    try {
      final rows = await db
          .from('expense_submission_drafts')
          .select('*')
          .eq('user_id', session.userId)
          .eq('organization_id', org)
          .isFilter('dismissed_at', null)
          .gt('expires_at', DateTime.now().toUtc().toIso8601String())
          .order('created_at', ascending: false)
          .limit(50);
      for (final row in rows) {
        final payload = row['payload'] is Map ? row['payload'] as Map : const {};
        final e = payload['expense'] is Map ? payload['expense'] as Map : const {};
        final item = _Draft(
          prefill: {
            'title': '${e['title'] ?? ''}',
            'destination': '${e['destination'] ?? ''}',
            'purpose': '${e['purpose'] ?? ''}',
            'category': '${e['category'] ?? ''}',
            'amount': '${e['amount'] ?? ''}',
            'tripStart': _tripStart(e['expense_date']),
            'customFields': _stringMap(payload['formFieldValues']),
            'draftId': '${row['id']}',
          },
          savedAt: parseDate(row['created_at']) ?? DateTime.now(),
          expiresAt: parseDate(row['expires_at']) ?? DateTime.now(),
          status: row['submission_status'] as String?,
          expenseId: row['source_expense_id'] as String?,
          serverId: '${row['id']}',
        );
        items.add(item);
        byServerId[item.serverId!] = item;
        if (item.expenseId != null) byExpense[item.expenseId!] = item;
      }
    } catch (e) {
      error = errorText(e);
    }

    for (final local in await _localEntries()) {
      final savedAt = parseDate(local['savedAt']);
      if (savedAt == null) continue;
      final expires = savedAt.add(const Duration(days: 7));
      if (DateTime.now().isAfter(expires)) continue;
      final linked = byExpense[local['expenseId']] ?? byServerId[local['draftId']];
      if (linked != null) {
        linked.localRaw = local;
        continue;
      }
      items.add(_Draft(
        prefill: {
          for (final k in const ['title', 'destination', 'purpose', 'category', 'amount', 'tripStart'])
            k: '${local[k] ?? ''}',
          'draftId': local['draftId'],
          'customFields': _stringMap(local['customFields']),
        },
        savedAt: savedAt,
        expiresAt: expires,
        status: local['submissionStatus'] as String?,
        expenseId: local['expenseId'] as String?,
        localRaw: local,
      ));
    }

    // A "submitted" entry is only a recovery copy, not a draft that needs action.
    items.removeWhere((i) => i.status == 'submitted');
    items.sort((a, b) => b.savedAt.compareTo(a.savedAt));
    if (!mounted) return;
    setState(() {
      _items = items;
      _error = error;
      _loading = false;
    });
    widget.onCountChange(items.length);
  }

  Future<void> _dismiss(_Draft item) async {
    if (item.localRaw != null) {
      final target = jsonEncode(item.localRaw);
      final rest = (await _localEntries()).where((e) => jsonEncode(e) != target).toList();
      await (await SharedPreferences.getInstance()).setString(_prefsKey, jsonEncode(rest));
    }
    if (item.serverId != null) {
      try {
        final now = DateTime.now().toUtc().toIso8601String();
        await db
            .from('expense_submission_drafts')
            .update({'dismissed_at': now, 'updated_at': now}).eq('id', item.serverId!);
      } catch (e) {
        debugPrint('Dismiss draft: $e');
      }
    }
    if (mounted) await _refresh();
  }

  static final _muted = TextStyle(color: AppColors.mutedForeground, fontSize: 13);

  @override
  Widget build(BuildContext context) {
    return AppCard(
      title: t('expenses:savedDrafts.tabTitle'),
      subtitle: t('expenses:savedDrafts.tabDescription'),
      child: _loading
          ? const LoadingView()
          : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (_items.isEmpty && _error != null) ...[
                Text(_error!, style: TextStyle(color: AppColors.destructive)),
                Text(t('expenses:savedDrafts.migrationHint'), style: _muted),
              ] else if (_items.isEmpty) ...[
                Text(t('expenses:savedDrafts.empty'), textAlign: TextAlign.center, style: _muted),
                const SizedBox(height: 6),
                Text(t('expenses:savedDrafts.emptyHint'), textAlign: TextAlign.center, style: _muted),
              ] else if (_error != null)
                Text(t('expenses:savedDrafts.migrationHint'), style: const TextStyle(color: Color(0xFFB45309))),
              for (final item in _items) _tile(item),
            ]),
    );
  }

  Widget _tile(_Draft item) {
    final p = item.prefill;
    final title = '${p['title'] ?? ''}';
    final destination = '${p['destination'] ?? ''}';
    final date = '${p['tripStart'] ?? ''}';
    final days = (item.expiresAt.difference(DateTime.now()).inSeconds / 86400).ceil();
    final both = item.serverId != null && item.localRaw != null;
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Divider(height: 1),
        const SizedBox(height: 10),
        Text(title.isEmpty ? t('expenses:localBackups.untitled') : title,
            style: const TextStyle(fontWeight: FontWeight.w600)),
        Text(destination.isEmpty ? '—' : destination, style: _muted),
        Text(formatINR(toNum(p['amount'])), style: const TextStyle(fontWeight: FontWeight.w600)),
        Text(formatDate(item.savedAt, 'MMM d, yyyy h:mm a'), style: _muted),
        Text(
            '${date.isEmpty ? '' : '${formatDate(date)} · '}${t('expenses:localBackups.expiresIn', {'days': days < 0 ? 0 : days})}',
            style: _muted),
        const SizedBox(height: 6),
        Wrap(spacing: 6, runSpacing: 4, children: [
          if ((item.expenseId ?? '').isNotEmpty && !widget.knownExpenseIds.contains(item.expenseId))
            Pill(t('expenses:localBackups.missingOnServer'), AppColors.destructive),
          if (item.status == 'draft') Pill(t('expenses:localBackups.savedAsDraft'), AppColors.mutedForeground),
          Pill(
            t('expenses:savedDrafts.${both ? 'both' : item.serverId != null ? 'cloud' : 'browser'}'),
            AppColors.mutedForeground,
            icon: item.serverId != null ? Icons.cloud_outlined : Icons.phone_android,
          ),
        ]),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 8, children: [
          FilledButton.icon(
            onPressed: () => context.go('/expenses/new', extra: Map<String, dynamic>.from(p)),
            icon: const Icon(Icons.replay, size: 18),
            label: Text(t('expenses:localBackups.submitAgain')),
          ),
          IconButton.outlined(
            tooltip: t('expenses:localBackups.dismiss'),
            onPressed: () => _dismiss(item),
            icon: const Icon(Icons.delete_outline),
          ),
        ]),
      ]),
    );
  }
}
