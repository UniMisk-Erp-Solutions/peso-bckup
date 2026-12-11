import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/db.dart';
import '../../core/session.dart';
import '../../core/theme.dart';
import '../../widgets/ui.dart';
import '../../core/i18n.dart';
import 'notification_menu.dart';
import 'notification_store.dart';
import 'notification_view.dart';
import '../../core/debounce.dart';

/// The website's phone Notifications page (MobileNotificationsView).
class NotificationsScreen extends StatefulWidget {
  const NotificationsScreen({super.key});
  @override
  State<NotificationsScreen> createState() => _NotificationsScreenState();
}

class _NotificationsScreenState extends State<NotificationsScreen> {
  final _later = Debouncer();
  List<Map<String, dynamic>> _items = [];
  bool _loading = true;
  NoteView _view = const NoteView();
  RealtimeChannel? _channel;

  int get _unread => _items.where((n) => n['read'] != true).length;

  @override
  void initState() {
    super.initState();
    _load();
    final user = PostgresChangeFilter(type: PostgresChangeFilterType.eq, column: 'user_id', value: session.userId);
    final org = session.organizationId;
    bool matches(Map<String, dynamic> row) => org == null || '${row['organization_id'] ?? ''}' == org;
    _channel = db.channel('notifications-${session.userId}')
      ..onPostgresChanges(
        event: PostgresChangeEvent.insert,
        schema: 'public',
        table: 'notifications',
        filter: user,
        callback: (payload) {
          final n = payload.newRecord;
          if (!mounted || !matches(n)) return;
          final title = '${n['title'] ?? ''}';
          final message = '${n['message'] ?? ''}';
          final display = translateNotification('${n['type']}', title, message);
          showToast(context, title.isEmpty ? t('notifications:newNotification') : display.title,
              message: message.isEmpty ? t('notifications:newNotificationHint') : display.message);
          _load();
        },
      )
      ..onPostgresChanges(
        event: PostgresChangeEvent.update,
        schema: 'public',
        table: 'notifications',
        filter: user,
        callback: (payload) {
          if (matches(payload.newRecord)) _later.run(_load);
        },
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
    if (!mounted) return;
    setState(() => _loading = true);
    try {
      final org = session.organizationId;
      if (org == null) throw Exception('Organization not found');
      final rows = await db
          .from('notifications')
          .select()
          .eq('user_id', session.userId)
          .eq('organization_id', org)
          .order('created_at', ascending: false)
          .limit(100);
      if (mounted) setState(() => _items = rows);
    } catch (e) {
      debugPrint('Notifications: $e');
      if (mounted) showToast(context, t('common:error'), message: t('notifications:loadFailed'), error: true);
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _markRead(Map<String, dynamic> n) async {
    try {
      await db.from('notifications').update({'read': true}).eq('id', n['id'] as Object);
      if (mounted) setState(() => n['read'] = true);
    } catch (e) {
      debugPrint('Mark read: $e');
    }
  }

  Future<void> _markAllRead() async {
    try {
      await db.from('notifications').update({'read': true}).eq('user_id', session.userId).eq('read', false);
      if (mounted) {
        setState(() {
          for (final n in _items) {
            n['read'] = true;
          }
        });
      }
    } catch (e) {
      debugPrint('Mark all read: $e');
    }
  }

  void _tap(Map<String, dynamic> n) {
    _markRead(n);
    final expense = n['expense_id'] as String?;
    if (expense != null && expense.isNotEmpty) {
      context.go('/expenses/$expense');
    } else if ('${n['type']}'.startsWith('transfer_offer_')) {
      context.go('/transfer-offers');
    }
  }

  @override
  Widget build(BuildContext context) {
    final unread = _unread;
    final shown = _view.apply(_items);
    return AppPage(onRefresh: _load, children: [
      _toolbar(unread, shown.length),
      const Divider(height: 1),
          if (_loading && _items.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 40),
              child: Center(child: SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2))),
            )
          else if (_items.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 48, horizontal: 16),
              child: Column(children: [
                Icon(Icons.notifications_outlined, size: 40, color: AppColors.mutedForeground.withValues(alpha: 0.3)),
                const SizedBox(height: 8),
                Text(t('notifications:noNotifications', null, 'No notifications'),
                    textAlign: TextAlign.center, style: TextStyle(fontSize: 14, color: AppColors.mutedForeground)),
              ]),
            )
          else if (shown.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 48, horizontal: 16),
              child: Column(children: [
                Text('No notifications match this filter.', textAlign: TextAlign.center, style: TextStyle(fontSize: 14, color: AppColors.mutedForeground)),
                const SizedBox(height: 12),
                OutlinedButton(onPressed: () => setState(() => _view = NoteView(sort: _view.sort)), child: const Text('Clear filter')),
              ]),
            )
          else
            for (final (i, n) in shown.indexed) ...[
              if (i > 0) const Divider(height: 1),
              _tile(n),
            ],
    ]);
  }

  /// What is on screen, and the one menu that changes it.
  Widget _toolbar(int unread, int shown) => Padding(
        padding: const EdgeInsets.only(left: 4, bottom: 8),
        child: Row(children: [
          Expanded(
            child: Wrap(spacing: 8, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
              Text(_view.filtered ? '$shown of ${_items.length}' : '${_items.length} notifications', style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
              if (unread > 0) _pill('$unread unread', AppColors.destructive, Colors.white, horizontal: 8, vertical: 2),
              if (_view.sort != NoteSort.newest) _pill(_view.sort.label, null, AppColors.foreground, horizontal: 8, vertical: 2),
              if (_view.filtered) _pill('Filtered', null, AppColors.primary, horizontal: 8, vertical: 2),
            ]),
          ),
          NotificationMenu(
            view: _view,
            types: {for (final n in _items) '${n['type']}'}.toList()..sort(),
            canMarkAll: unread > 0,
            onView: (v) {
              if (mounted) setState(() => _view = v);
            },
            onMarkAll: _markAllRead,
          ),
        ]),
      );

  Widget _pill(String text, Color? background, Color color, {double horizontal = 4, double vertical = 0}) => Container(
        padding: EdgeInsets.symmetric(horizontal: horizontal, vertical: vertical),
        decoration: BoxDecoration(
          color: background,
          border: background == null ? Border.all(color: AppColors.border) : null,
          borderRadius: BorderRadius.circular(99),
        ),
        child: Text(text, style: TextStyle(fontSize: 12, height: 1.3, fontWeight: FontWeight.w600, color: color)),
      );

  Widget _tile(Map<String, dynamic> n) {
    final read = n['read'] == true;
    final type = '${n['type']}';
    // The page's getNotificationIcon and getNotificationBadgeVariant.
    final (icon, color) = switch (type) {
      'expense_approved' || 'balance_added' => (Icons.check_circle_outline, const Color(0xFF16A34A)),
      'expense_rejected' => (Icons.cancel_outlined, const Color(0xFFDC2626)),
      'expense_submitted' || 'expense_assigned' => (Icons.schedule, const Color(0xFF2563EB)),
      'expense_verified' => (Icons.error_outline, const Color(0xFFCA8A04)),
      _ => (Icons.notifications_outlined, const Color(0xFF4B5563)),
    };
    final (Color? badge, Color badgeText) = switch (type) {
      'expense_approved' => (AppColors.success, Colors.white),
      'expense_rejected' => (AppColors.destructive, Colors.white),
      'expense_submitted' || 'expense_assigned' => (AppColors.primary, Colors.white),
      'expense_verified' => (AppColors.secondary, AppColors.foreground),
      _ => (null, AppColors.foreground),
    };
    final created = parseDate(n['created_at']);
    return Material(
      color: read ? Colors.white : const Color(0xFFEFF6FF),
      child: InkWell(
        onTap: () => _tap(n),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Container(
              margin: const EdgeInsets.only(top: 2),
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(color: read ? AppColors.muted : AppColors.primary.withValues(alpha: 0.1), shape: BoxShape.circle),
              child: Icon(icon, size: 20, color: color),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Flexible(child: Text('${n['title'] ?? ''}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500))),
                  if (!read)
                    const Padding(padding: EdgeInsets.only(left: 6), child: CircleAvatar(radius: 3, backgroundColor: Color(0xFF3B82F6))),
                ]),
                const SizedBox(height: 6),
                Text('${n['message'] ?? ''}', maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: AppColors.mutedForeground)),
                const SizedBox(height: 10),
                Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  _pill(type.replaceAll('_', ' '), badge, badgeText),
                  if (created != null) Text(DateFormat('MMM d, h:mm a', 'en_US').format(created), style: TextStyle(fontSize: 12, color: AppColors.mutedForeground)),
                ]),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}
