import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/db.dart';
import '../../core/session.dart';

import '../../core/theme.dart';
import '../../widgets/ui.dart';
import 'transfer_offers_screen.dart';
import 'web_widgets.dart';
import '../../core/debounce.dart';

typedef Json = Map<String, dynamic>;

/// DashboardPendingTransferOffers: shown whenever the feature is on, even when
/// there is nothing pending (as on the website).
class PendingTransferOffersCard extends StatefulWidget {
  const PendingTransferOffersCard({super.key});
  @override
  State<PendingTransferOffersCard> createState() => _PendingTransferOffersCardState();
}

class _PendingTransferOffersCardState extends State<PendingTransferOffersCard> {
  final _later = Debouncer();
  List<Json> _offers = [];
  bool _loading = false;
  RealtimeChannel? _channel;

  bool get _enabled => session.hasFlag('transfer_recipient_acceptance');

  @override
  void initState() {
    super.initState();
    if (!_enabled || !session.signedIn) return;
    _load();
    _channel = db.channel('dashboard-transfer-offers-${session.userId}')
      ..onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: 'public',
        table: 'balance_transfer_offers',
        filter: PostgresChangeFilter(type: PostgresChangeFilterType.eq, column: 'recipient_id', value: session.userId),
        callback: (_) => _later.run(_load),
      )
      ..subscribe();
  }

  @override
  void dispose() {
    _later.cancel();
    if (_channel != null) db.removeChannel(_channel!);
    super.dispose();
  }

  Future<void> _load() async {
    if (!mounted || !_enabled || !session.signedIn) return;
    setState(() => _loading = true);
    try {
      _offers = (await fetchPendingOffers(session.userId)).take(5).toList();
    } catch (e) {
      debugPrint('Pending offers: $e');
    }
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    if (!_enabled) return const SizedBox.shrink();
    final pad = isTight(context) ? 12.0 : 16.0; // px-4
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: WebCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: EdgeInsets.fromLTRB(pad, pad, pad, cardPad(context)),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              children: [
                Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                  Text(t('transfers:dashboardTitle'),
                      style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: AppColors.foreground)),
                  const SizedBox(height: 6),
                  Text(t('transfers:dashboardDescription'), style: textSm),
                ]),
                TextButton(
                  style: ghostStyle(foreground: AppColors.primary),
                  onPressed: () => context.go('/transfer-offers'),
                  child: Text(t('transfers:viewAll')),
                ),
              ],
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(pad, 0, pad, pad),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (_loading)
                Text('Loading…', style: textSm)
              else if (_offers.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  child: Text(t('transfers:noPending'), textAlign: TextAlign.center, style: textSm),
                )
              else
                for (final (i, o) in _offers.indexed)
                  Padding(
                    key: ValueKey(o['id']),
                    padding: EdgeInsets.only(top: i == 0 ? 0 : 12),
                    child: WebCard(
                      border: Tw.blue200,
                      child: Padding(
                        padding: EdgeInsets.all(pad),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                          Text(formatINR(toNum(o['amount'])),
                              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: Tw.blue700)),
                          Text('${t('transfers:from')} ${o['transferrer_name']}',
                              maxLines: 1, overflow: TextOverflow.ellipsis, style: textSm),
                          Text(offerDate(o['proposed_at'], 'MMM d, h:mm a'), style: textXs),
                          const SizedBox(height: 12),
                          TransferOfferActions(offer: o, onUpdated: _load),
                        ]),
                      ),
                    ),
                  ),
            ]),
          ),
        ]),
      ),
    );
  }
}
