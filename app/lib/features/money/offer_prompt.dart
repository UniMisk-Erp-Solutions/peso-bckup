import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/db.dart';
import '../../core/session.dart';

import '../../core/theme.dart';
import '../../widgets/ui.dart';
import 'transfer_offers_screen.dart';
import 'web_widgets.dart';

typedef Json = Map<String, dynamic>;

_PromptGate? _gate;

/// TransferOfferPromptGate. Call once from the shell; it keeps watching (app
/// resume, 60 s poll, realtime) for as long as [context] stays mounted.
Future<void> maybeShowTransferOfferPrompt(BuildContext context) async {
  _gate?.dispose();
  final gate = _PromptGate(context);
  _gate = gate;
  await gate.sync();
}

class _PromptGate with WidgetsBindingObserver {
  _PromptGate(this.context) {
    WidgetsBinding.instance.addObserver(this);
    session.addListener(_onSession);
    _timer = Timer.periodic(const Duration(seconds: 60), (_) => sync());
  }

  final BuildContext context;
  final queue = ValueNotifier<List<Json>>([]);
  final Set<Object?> _seen = {};
  Timer? _timer;
  RealtimeChannel? _channel;
  bool _fetching = false;
  bool _open = false;
  bool _disposed = false;
  bool _wasRunning = false;

  bool get shouldRun =>
      session.signedIn &&
      session.hasFlag('transfer_recipient_acceptance') &&
      session.role != 'master_admin' &&
      !session.isAccountantCashier;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) sync();
  }

  void _onSession() {
    // Balance changes notify too; only react when eligibility changes.
    if (shouldRun != _wasRunning) sync();
  }

  void _subscribe() {
    if (_channel != null) return;
    final uid = session.userId;
    _channel = db.channel('transfer-offer-gate-$uid')
      ..onPostgresChanges(
        event: PostgresChangeEvent.insert,
        schema: 'public',
        table: 'balance_transfer_offers',
        callback: (p) {
          final row = p.newRecord;
          if (row['recipient_id'] != uid || row['status'] != 'pending' || _seen.contains(row['id'])) return;
          sync();
        },
      )
      ..onPostgresChanges(
        event: PostgresChangeEvent.update,
        schema: 'public',
        table: 'balance_transfer_offers',
        callback: (p) {
          if (p.newRecord['recipient_id'] != uid && p.newRecord['transferrer_id'] != uid) return;
          sync();
        },
      )
      ..subscribe();
  }

  void _unsubscribe() {
    if (_channel != null) db.removeChannel(_channel!);
    _channel = null;
  }

  Future<void> sync() async {
    if (_disposed) return;
    if (!context.mounted) return dispose();
    _wasRunning = shouldRun;
    if (!_wasRunning) {
      _unsubscribe();
      queue.value = [];
      return;
    }
    _subscribe();
    if (_fetching) return;
    _fetching = true;
    try {
      final offers = await fetchPendingOffers(session.userId);
      if (_disposed) return;
      final pendingIds = {for (final o in offers) o['id']};
      final prevIds = {for (final o in queue.value) o['id']};
      queue.value = [
        ...queue.value.where((o) => pendingIds.contains(o['id'])),
        ...offers.where((o) => !prevIds.contains(o['id'])),
      ];
      _seen.addAll(pendingIds);
      _show();
    } catch (e) {
      debugPrint('Transfer offer prompt: $e');
    } finally {
      _fetching = false;
    }
  }

  Future<void> _show() async {
    if (_open || _disposed || queue.value.isEmpty || !context.mounted) return;
    _open = true;
    await showDialog<void>(
        context: context, barrierDismissible: false, barrierColor: dialogBarrier, builder: (_) => _PromptDialog(this));
    _open = false;
  }

  void dispose() {
    if (_disposed) return;
    queue.value = [];
    _disposed = true;
    _timer?.cancel();
    _unsubscribe();
    session.removeListener(_onSession);
    WidgetsBinding.instance.removeObserver(this);
  }
}

class _PromptDialog extends StatefulWidget {
  const _PromptDialog(this.gate);
  final _PromptGate gate;

  @override
  State<_PromptDialog> createState() => _PromptDialogState();
}

class _PromptDialogState extends State<_PromptDialog> {
  bool _loading = false;
  bool _rejectStep = false;
  bool _closed = false;
  Object? _offerId;
  final _reason = TextEditingController();

  @override
  void initState() {
    super.initState();
    widget.gate.queue.addListener(_onQueue);
  }

  @override
  void dispose() {
    widget.gate.queue.removeListener(_onQueue);
    _reason.dispose();
    super.dispose();
  }

  void _onQueue() {
    if (!mounted || _closed) return;
    if (widget.gate.queue.value.isEmpty) {
      _closed = true;
      Navigator.of(context).pop();
    } else {
      setState(() {});
    }
  }

  void _removeCurrent() {
    _rejectStep = false;
    _reason.clear();
    final q = widget.gate.queue.value;
    if (q.isNotEmpty) widget.gate.queue.value = q.sublist(1);
  }

  // The offer stays pending, so the next poll or resume shows the popup again.
  void _reviewLater() {
    final shell = widget.gate.context;
    widget.gate.queue.value = [];
    if (shell.mounted) shell.go('/transfer-offers');
  }

  void _toast(String title, {String? message, bool error = false}) {
    final shell = widget.gate.context;
    if (shell.mounted) showToast(shell, title, message: message, error: error);
  }

  Future<void> _accept(Json offer) async {
    setState(() => _loading = true);
    try {
      await acceptOffer(offer);
      _toast(t('transfers:offerAccepted', null, 'Transfer accepted'),
          message: t('transfers:offerAcceptedHint', {'amount': formatINR(toNum(offer['amount']))}));
      session.refreshBalance();
      if (mounted) _removeCurrent();
    } catch (e) {
      debugPrint('Accept offer: $e');
      _toast(t('common:error', null, 'Error'), message: 'Failed to accept transfer', error: true);
    }
    widget.gate.sync();
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _reject(Json offer) async {
    if (_reason.text.trim().length < 3) {
      _toast(t('transfers:validation.rejectionReasonTooShort'), error: true);
      return;
    }
    setState(() => _loading = true);
    try {
      await rejectOffer(offer, _reason.text.trim());
      _toast(t('transfers:offerRejected', null, 'Transfer rejected'),
          message: t('transfers:offerRejectedHint', null, 'The transfer request has been declined.'));
      if (mounted) _removeCurrent();
    } catch (e) {
      debugPrint('Reject offer: $e');
      _toast(t('common:error', null, 'Error'), message: 'Failed to reject transfer', error: true);
    }
    widget.gate.sync();
    if (mounted) setState(() => _loading = false);
  }

  Widget _detail(String label, String value) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(flex: 2, child: Text(label, style: textSm)),
          const SizedBox(width: 16),
          Expanded(flex: 3, child: Text(value, textAlign: TextAlign.right, style: labelStyle)),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final queue = widget.gate.queue.value;
    if (queue.isEmpty) return const SizedBox.shrink();
    final offer = queue.first;
    if (_offerId != offer['id']) {
      _offerId = offer['id'];
      _rejectStep = false;
      _reason.clear();
    }
    final name = '${offer['transferrer_name'] ?? ''}';
    final bank = '${offer['source_bank_name_snapshot'] ?? ''}';
    final note = '${offer['note'] ?? ''}';

    return PopScope(
      canPop: false,
      child: WebDialog(
        margin: 16,
        maxWidth: MediaQuery.sizeOf(context).width >= 640 ? 448 : 384,
        onClose: () {
          if (!_loading) _reviewLater();
        },
        children: [
          Padding(
            padding: const EdgeInsets.only(right: 24),
            child: Row(children: [
              const Icon(Icons.toll_outlined, size: 20, color: Tw.amber600),
              const SizedBox(width: 8),
              Expanded(
                child: Text.rich(
                  TextSpan(text: t('transfers:promptGate.title', null, 'Transfer request'), children: [
                    if (queue.length > 1)
                      TextSpan(text: '  (${queue.length} pending)', style: textSm.copyWith(fontWeight: FontWeight.w400)),
                  ]),
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: AppColors.foreground),
                ),
              ),
            ]),
          ),
          const SizedBox(height: 6),
          Text(
            t('transfers:promptGate.description', null,
                'Accept this transfer to update your balance. Reject it if the amount or details are incorrect.'),
            textAlign: TextAlign.center,
            style: textSm,
          ),
          const SizedBox(height: 20),
          if (_rejectStep) ...[
            Text(t('transfers:rejectDescription', null, 'Please provide a reason for rejecting this transfer.'),
                style: textSm),
            const SizedBox(height: 16),
            WebField(
              t('transfers:rejectReasonLabel', null, 'Rejection reason'),
              child: TextField(
                controller: _reason,
                autofocus: true,
                style: const TextStyle(fontSize: 16),
                minLines: 3,
                maxLines: 5,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(hintText: t('transfers:rejectReasonPlaceholder'), hintMaxLines: 3),
              ),
            ),
            const SizedBox(height: 20),
            Wrap(alignment: WrapAlignment.end, spacing: 8, runSpacing: 8, children: [
              OutlinedButton(
                style: outlineStyle(),
                onPressed: _loading ? null : () => setState(() => _rejectStep = false),
                child: Text(t('common:cancel', null, 'Cancel')),
              ),
              FilledButton(
                style: destructiveStyle(),
                onPressed: _loading || _reason.text.trim().length < 3 ? null : () => _reject(offer),
                child: Text(_loading ? t('common:saving', null, 'Saving…') : t('transfers:rejectConfirm')),
              ),
            ]),
          ] else ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(
                color: Tw.amber50,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Tw.amber200),
              ),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(formatINR(toNum(offer['amount'])),
                    style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700, color: Tw.amber800)),
              ),
            ),
            const SizedBox(height: 16),
            _detail(t('transfers:from', null, 'From'), name.isEmpty ? '—' : name),
            _detail('Payment mode', offer['payment_mode'] == 'bank_transfer' ? 'Bank transfer' : 'Cash'),
            if (bank.isNotEmpty) _detail('Bank', bank),
            _detail(t('transfers:proposedAt', null, 'Proposed at'), offerDate(offer['proposed_at'], 'MMM d, h:mm a')),
            if (note.isNotEmpty) _detail(t('transfers:note', null, 'Note'), note),
            if (_loading) const Padding(padding: EdgeInsets.only(top: 8), child: LinearProgressIndicator()),
            const SizedBox(height: 20),
            Wrap(alignment: WrapAlignment.spaceBetween, spacing: 8, runSpacing: 8, children: [
              OutlinedButton(
                style: outlineStyle(
                    small: true,
                    foreground: AppColors.destructive,
                    border: AppColors.destructive.withValues(alpha: 0.4)),
                onPressed: _loading ? null : () => setState(() => _rejectStep = true),
                child: Text(t('transfers:reject', null, 'Reject')),
              ),
              Wrap(spacing: 8, runSpacing: 8, children: [
                TextButton(
                  style: ghostStyle(foreground: AppColors.mutedForeground),
                  onPressed: _loading ? null : _reviewLater,
                  child: Text(t('transfers:promptGate.reviewLater', null, 'Review later')),
                ),
                FilledButton(
                  style: primaryStyle(small: true),
                  onPressed: _loading ? null : () => _accept(offer),
                  child: Text(_loading
                      ? t('common:saving', null, 'Saving…')
                      : t('transfers:promptGate.acceptTransfer', null, 'Accept transfer')),
                ),
              ]),
            ]),
          ],
        ],
      ),
    );
  }
}
