import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/db.dart';
import '../../core/session.dart';
import '../../core/debounce.dart';

/// Counts shown on the website's menu: unread notifications
/// (useUnreadNotifications) and transfer offers waiting for me
/// (usePendingTransferOfferCount).
class Badges extends ChangeNotifier {
  final _later = Debouncer();
  int unread = 0;
  int offers = 0;
  RealtimeChannel? _channel;
  bool _disposed = false;

  void start() {
    final id = session.userId;
    PostgresChangeFilter mine(String column) => PostgresChangeFilter(type: PostgresChangeFilterType.eq, column: column, value: id);
    _channel = db.channel('menu-badges-$id')
      ..onPostgresChanges(event: PostgresChangeEvent.all, schema: 'public', table: 'notifications', filter: mine('user_id'), callback: (_) => _later.run(refresh))
      ..onPostgresChanges(event: PostgresChangeEvent.all, schema: 'public', table: 'balance_transfer_offers', filter: mine('recipient_id'), callback: (_) => _later.run(refresh))
      ..subscribe();
    refresh();
  }

  Future<void> refresh() async {
    final org = session.organizationId;
    if (org == null) return;
    var u = 0, o = 0;
    try {
      u = (await db.from('notifications').select('id').eq('user_id', session.userId).eq('organization_id', org).eq('read', false)).length;
    } catch (e) {
      debugPrint('Unread count: $e');
    }
    if (session.hasFlag('transfer_recipient_acceptance')) {
      try {
        o = (await db.from('balance_transfer_offers').select('id').eq('recipient_id', session.userId).eq('status', 'pending')).length;
      } catch (e) {
        debugPrint('Offer count: $e');
      }
    }
    if (_disposed || (u == unread && o == offers)) return;
    unread = u;
    offers = o;
    notifyListeners();
  }

  @override
  void dispose() {
    _later.cancel();
    _disposed = true;
    if (_channel != null) db.removeChannel(_channel!);
    super.dispose();
  }
}

/// Red count pill, "99+" above 99, nothing at zero.
class CountBadge extends StatelessWidget {
  const CountBadge(this.count, {super.key, required this.child});
  final int count;
  final Widget child;

  @override
  Widget build(BuildContext context) => Badge(
        isLabelVisible: count > 0,
        backgroundColor: const Color(0xFFEF4343),
        textColor: Colors.white,
        label: Text(count > 99 ? '99+' : '$count', textScaler: TextScaler.noScaling),
        child: child,
      );
}
