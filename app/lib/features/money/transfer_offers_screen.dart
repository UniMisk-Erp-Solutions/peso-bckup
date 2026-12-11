import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/db.dart';
import '../../core/session.dart';

import '../../core/theme.dart';
import '../../widgets/ui.dart';
import 'web_widgets.dart';
import '../../core/debounce.dart';

typedef Json = Map<String, dynamic>;

// ── BalanceTransferOfferService ─────────────────────────────────────────────

Future<List<Json>> _attachNames(List<Json> offers) async {
  final ids = <String>{
    for (final o in offers) ...['${o['transferrer_id']}', '${o['recipient_id']}']
  };
  if (ids.isEmpty) return offers;
  final names = <String, String>{};
  try {
    final rows = await db.from('profiles').select('user_id, name').inFilter('user_id', ids.toList());
    for (final p in rows) {
      names['${p['user_id']}'] = (p['name'] as String?) ?? '';
    }
  } catch (e) {
    debugPrint('Offer names: $e');
  }
  return [
    for (final o in offers)
      {...o, 'transferrer_name': names['${o['transferrer_id']}'] ?? '', 'recipient_name': names['${o['recipient_id']}'] ?? ''}
  ];
}

Future<List<Json>> fetchPendingOffers(String userId) async {
  final rows = await db
      .from('balance_transfer_offers')
      .select('*')
      .eq('recipient_id', userId)
      .eq('status', 'pending')
      .order('proposed_at', ascending: false);
  return _attachNames(List<Json>.from(rows));
}

Future<List<Json>> _fetchOfferHistory(String userId) async {
  final rows = await db
      .from('balance_transfer_offers')
      .select('*')
      .or('recipient_id.eq.$userId,transferrer_id.eq.$userId')
      .neq('status', 'pending')
      .order('responded_at', ascending: false);
  return _attachNames(List<Json>.from(rows));
}

/// Notifications are non-critical; failures are only logged.
Future<void> _notify(String userId, String type, String title, String message) async {
  try {
    final m = await db
        .from('organization_memberships')
        .select('organization_id')
        .eq('user_id', userId)
        .eq('is_active', true)
        .maybeSingle();
    final org = m?['organization_id'];
    if (org == null) return;
    await db.from('notifications').insert({
      'user_id': userId,
      'organization_id': org,
      'type': type,
      'title': title,
      'message': message,
      'expense_id': null,
    });
  } catch (e) {
    debugPrint('Error creating notification: $e');
  }
}

String _recipientName(Json o) {
  final n = (o['recipient_name'] as String?) ?? '';
  return n.isEmpty ? 'Recipient' : n;
}

Future<void> acceptOffer(Json offer) async {
  await db.rpc('accept_balance_transfer_offer_v2', params: {'p_offer_id': offer['id']});
  await _notify('${offer['transferrer_id']}', 'transfer_offer_accepted', 'Transfer offer accepted',
      '${_recipientName(offer)} accepted your transfer offer of ${formatINR(toNum(offer['amount']))}.');
}

Future<void> rejectOffer(Json offer, String reason) async {
  await db.rpc('reject_balance_transfer_offer', params: {'p_offer_id': offer['id'], 'p_reason': reason.trim()});
  await _notify('${offer['transferrer_id']}', 'transfer_offer_rejected', 'Transfer offer denied',
      '${_recipientName(offer)} rejected your transfer offer of ${formatINR(toNum(offer['amount']))}. Reason: ${reason.trim()}');
}

String offerDate(Object? v, [String pattern = 'MMM d, yyyy h:mm a']) {
  final d = parseDate(v);
  return d == null ? '—' : DateFormat(pattern).format(d);
}

String offerStatusLabel(String status) => switch (status) {
      'pending' => t('transfers:statusPending'),
      'accepted' => t('transfers:statusAccepted'),
      'rejected' => t('transfers:statusRejected'),
      'cancelled' => t('transfers:statusCancelled'),
      _ => status,
    };

class OfferStatusBadge extends StatelessWidget {
  const OfferStatusBadge(this.status, {super.key});
  final String status;

  @override
  Widget build(BuildContext context) {
    final (border, background, foreground) = switch (status) {
      'pending' => (Tw.amber300, Tw.amber50, Tw.amber800),
      'accepted' => (Tw.green300, Tw.green50, Tw.green800),
      'rejected' => (Tw.red300, Tw.red50, Tw.red800),
      _ => (Tw.slate300, Tw.slate100, Tw.slate600),
    };
    return WebBadge(offerStatusLabel(status),
        border: border, background: background, foreground: foreground, weight: FontWeight.w500);
  }
}

// ── TransferOfferActions ────────────────────────────────────────────────────

class TransferOfferActions extends StatefulWidget {
  const TransferOfferActions({super.key, required this.offer, required this.onUpdated});
  final Json offer;
  final VoidCallback onUpdated;

  @override
  State<TransferOfferActions> createState() => _TransferOfferActionsState();
}

class _TransferOfferActionsState extends State<TransferOfferActions> {
  bool _loading = false;
  final _reason = TextEditingController();

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  // The website only shows a database message for real Error objects, which the
  // RPC errors are not, so its fixed fallback text is what appears.
  Future<void> _accept() async {
    setState(() => _loading = true);
    try {
      await acceptOffer(widget.offer);
      if (mounted) {
        showToast(context, t('transfers:offerAccepted'),
            message: t('transfers:offerAcceptedHint', {'amount': formatINR(toNum(widget.offer['amount']))}));
      }
      widget.onUpdated();
    } catch (e) {
      debugPrint('Accept offer: $e');
      if (mounted) showToast(context, 'Error', message: 'Failed to accept offer', error: true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _openReject() async {
    var busy = false;
    await showDialog<void>(
      context: context,
      barrierColor: dialogBarrier,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialog) => WebDialog(children: [
          WebDialogHeader(t('transfers:rejectTitle'), t('transfers:rejectDescription')),
          const SizedBox(height: 24),
          WebField(
            t('transfers:rejectReasonLabel'),
            child: TextField(
              controller: _reason,
              style: const TextStyle(fontSize: 16),
              minLines: 4,
              maxLines: 6,
              decoration: InputDecoration(hintText: t('transfers:rejectReasonPlaceholder'), hintMaxLines: 3),
            ),
          ),
          const SizedBox(height: 24),
          FilledButton(
            style: destructiveStyle(),
            onPressed: busy
                ? null
                : () async {
                    if (_reason.text.trim().length < 3) {
                      showToast(context, 'Error', message: t('transfers:validation.rejectionReasonTooShort'), error: true);
                      return;
                    }
                    setDialog(() => busy = true);
                    if (mounted) setState(() => _loading = true);
                    try {
                      await rejectOffer(widget.offer, _reason.text);
                      if (mounted) {
                        showToast(context, t('transfers:offerRejected'), message: t('transfers:offerRejectedHint'));
                      }
                      if (ctx.mounted) Navigator.pop(ctx);
                      if (mounted) _reason.clear();
                      widget.onUpdated();
                    } catch (e) {
                      debugPrint('Reject offer: $e');
                      if (mounted) showToast(context, 'Error', message: 'Failed to reject offer', error: true);
                      if (ctx.mounted) setDialog(() => busy = false);
                    } finally {
                      if (mounted) setState(() => _loading = false);
                    }
                  },
            child: Text(t('transfers:rejectConfirm')),
          ),
          OutlinedButton(style: outlineStyle(), onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Wrap(spacing: 8, runSpacing: 8, children: [
        OutlinedButton.icon(
          style: outlineStyle(small: true),
          onPressed: _loading ? null : _openReject,
          icon: const Icon(Icons.cancel_outlined),
          label: Text(t('transfers:reject')),
        ),
        FilledButton.icon(
          style: primaryStyle(small: true),
          onPressed: _loading ? null : _accept,
          icon: const Icon(Icons.check_circle_outline),
          label: Text(t('transfers:accept')),
        ),
      ]);
}

// ── Screen ──────────────────────────────────────────────────────────────────

class TransferOffersScreen extends StatefulWidget {
  const TransferOffersScreen({super.key});
  @override
  State<TransferOffersScreen> createState() => _TransferOffersScreenState();
}

class _TransferOffersScreenState extends State<TransferOffersScreen> {
  final _later = Debouncer();
  List<Json> _pending = [];
  List<Json> _history = [];
  bool _loading = true;
  bool _historyTab = false;
  bool _redirected = false;
  RealtimeChannel? _channel;

  bool get _enabled => session.hasFlag('transfer_recipient_acceptance');

  @override
  void initState() {
    super.initState();
    session.addListener(_onSession);
    _onSession();
    if (_enabled && session.signedIn) {
      _load();
      _channel = db.channel('transfer-offers-page-${session.userId}')
        ..onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'balance_transfer_offers',
          callback: (_) => _later.run(_load),
        )
        ..subscribe();
    }
  }

  void _onSession() {
    if (_enabled || _redirected || !session.signedIn) return;
    _redirected = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) context.go('/dashboard');
    });
  }

  @override
  void dispose() {
    _later.cancel();
    session.removeListener(_onSession);
    if (_channel != null) db.removeChannel(_channel!);
    super.dispose();
  }

  Future<void> _load() async {
    if (!mounted || !session.signedIn || !_enabled) return;
    setState(() => _loading = true);
    try {
      final r = await Future.wait([fetchPendingOffers(session.userId), _fetchOfferHistory(session.userId)]);
      _pending = r[0];
      _history = r[1];
    } catch (e) {
      debugPrint('Transfer offers: $e');
    }
    if (mounted) setState(() => _loading = false);
  }

  /// TabsList: a grey strip with the chosen tab white.
  Widget _tab(String label, bool history) {
    final on = _historyTab == history;
    return Expanded(
      child: Semantics(
        button: true,
        selected: on,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => setState(() => _historyTab = history),
          child: Container(
            alignment: Alignment.center,
            constraints: const BoxConstraints(minHeight: 32),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            decoration: BoxDecoration(
              color: on ? Colors.white : null,
              borderRadius: BorderRadius.circular(4),
              boxShadow: on ? const [BoxShadow(color: Color(0x0D000000), blurRadius: 2, offset: Offset(0, 1))] : null,
            ),
            child: Text(label,
                textAlign: TextAlign.center,
                style: labelStyle.copyWith(color: on ? AppColors.foreground : AppColors.mutedForeground)),
          ),
        ),
      ),
    );
  }

  Widget _emptyCard(String text) => WebCard(
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: cardPad(context), vertical: 32),
          child: Text(text, textAlign: TextAlign.center, style: textSm),
        ),
      );

  @override
  Widget build(BuildContext context) {
    if (!_enabled) return const SizedBox.shrink();
    final cards = <Widget>[
      if (_loading)
        const Padding(padding: EdgeInsets.symmetric(vertical: 32), child: Center(child: WebSpinner(size: 20)))
      else if (!_historyTab) ...[
        if (_pending.isEmpty) _emptyCard(t('transfers:noPending', null, 'No pending offers')),
        for (final o in _pending) _pendingCard(o),
      ] else ...[
        if (_history.isEmpty) _emptyCard(t('transfers:noHistory', null, 'No history')),
        for (final o in _history) _historyCard(o),
      ],
    ];
    return AppPage(onRefresh: _load, children: [
      // The website's phone view has its own px-4 py-4 inside the page padding.
      Padding(
        padding: EdgeInsets.symmetric(horizontal: isTight(context) ? 0 : 16, vertical: 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(
            t('transfers:promptGate.pageHint', null,
                'Pending transfer requests also appear as a popup when you log in or open the app.'),
            style: textXs,
          ),
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(color: AppColors.muted, borderRadius: BorderRadius.circular(6)),
            child: Row(children: [
              _tab('${t('transfers:pendingTab', null, 'Pending')}${_pending.isNotEmpty ? ' (${_pending.length})' : ''}', false),
              _tab(t('transfers:historyTab', null, 'History'), true),
            ]),
          ),
          const SizedBox(height: 16),
          for (final (i, c) in cards.indexed) ...[if (i > 0) const SizedBox(height: 12), c],
        ]),
      ),
    ]);
  }

  /// Amount and who it is from or to, with the status pill at the right.
  Widget _head(String status, Widget text) => Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.start,
        spacing: 8,
        runSpacing: 8,
        children: [text, OfferStatusBadge(status)],
      );

  Widget _amount(Json o) => Text(formatINR(toNum(o['amount'])),
      style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: AppColors.foreground));

  bool _has(Object? v) => v != null && '$v'.isNotEmpty;

  Widget _pendingCard(Json o) {
    final name = '${o['transferrer_name'] ?? ''}';
    return WebCard(
      key: ValueKey(o['id']),
      border: Tw.blue200,
      child: Padding(
        padding: EdgeInsets.all(cardPad(context)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _head(
            'pending',
            Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              _amount(o),
              const SizedBox(height: 6),
              Text('${t('transfers:from', null, 'From')} ${name.isEmpty ? '—' : name} · ${offerDate(o['proposed_at'])}',
                  style: textSm),
            ]),
          ),
          const SizedBox(height: 8),
          if (_has(o['note'])) ...[
            Text('${t('transfers:note', null, 'Note')}: ${o['note']}', style: textSm),
            const SizedBox(height: 12),
          ],
          TransferOfferActions(offer: o, onUpdated: _load),
        ]),
      ),
    );
  }

  Widget _stamp(String label, String value) => Text.rich(
        TextSpan(children: [
          TextSpan(text: '$label:', style: TextStyle(fontWeight: FontWeight.w500, color: AppColors.foreground)),
          TextSpan(text: ' $value'),
        ]),
        style: textXs,
      );

  Widget _historyCard(Json o) {
    final mine = o['recipient_id'] == session.userId;
    final status = '${o['status']}';
    return WebCard(
      border: switch (status) {
        'accepted' => Tw.green200,
        'rejected' => Tw.red200,
        'cancelled' => Tw.slate200,
        _ => AppColors.border,
      },
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: cardPad(context), vertical: 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _head(
            status,
            Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              _amount(o),
              const SizedBox(height: 2),
              Text(
                  mine
                      ? '${t('transfers:from', null, 'From')} ${o['transferrer_name']}'
                      : '${t('transfers:to', null, 'To')} ${o['recipient_name']}',
                  style: textSm),
            ]),
          ),
          const SizedBox(height: 8),
          _stamp(t('transfers:proposedAt', null, 'Proposed'), offerDate(o['proposed_at'])),
          if (_has(o['responded_at'])) ...[
            const SizedBox(height: 2),
            _stamp(t('transfers:respondedAt', null, 'Responded'), offerDate(o['responded_at'])),
          ],
          if (_has(o['note'])) ...[
            const SizedBox(height: 8),
            Text('${t('transfers:note', null, 'Note')}: ${o['note']}', style: textXs),
          ],
          if (_has(o['rejection_reason'])) ...[
            const SizedBox(height: 8),
            Text('${t('transfers:rejectionReason', null, 'Rejection reason')}: ${o['rejection_reason']}',
                style: textXs.copyWith(color: AppColors.destructive)),
          ],
        ]),
      ),
    );
  }
}
