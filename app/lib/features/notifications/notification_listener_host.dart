import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/db.dart';
import '../../core/session.dart';
import '../../widgets/ui.dart';
import '../../core/i18n.dart';
import 'notification_store.dart';

/// Realtime notification popups over the page, as the website's useNotificationManager.
class NotificationListenerHost extends StatefulWidget {
  const NotificationListenerHost({super.key, required this.child});
  final Widget child;

  @override
  State<NotificationListenerHost> createState() => _NotificationListenerHostState();
}

class _NotificationListenerHostState extends State<NotificationListenerHost> {
  final List<Map<String, dynamic>> _active = [];
  RealtimeChannel? _channel;
  String? _subscribedTo;

  @override
  void initState() {
    super.initState();
    session.addListener(_sync);
    _sync();
  }

  @override
  void dispose() {
    session.removeListener(_sync);
    _unsubscribe();
    super.dispose();
  }

  void _unsubscribe() {
    if (_channel != null) db.removeChannel(_channel!);
    _channel = null;
  }

  void _sync() {
    final user = session.user?.id;
    final org = session.organizationId;
    final key = user == null || org == null ? null : '$user-$org';
    if (key == _subscribedTo) return;
    _subscribedTo = key;
    _unsubscribe();
    _active.clear();
    if (user == null || org == null) return;
    loadNotificationSettings(user);
    requestNotificationPermission();
    _channel = db.channel('notification-popups-$key')
      ..onPostgresChanges(
        event: PostgresChangeEvent.insert,
        schema: 'public',
        table: 'notifications',
        filter: PostgresChangeFilter(type: PostgresChangeFilterType.eq, column: 'user_id', value: user),
        callback: (payload) => _received(payload.newRecord, org),
      )
      ..subscribe();
  }

  void _received(Map<String, dynamic> n, String org) {
    if (!mounted || '${n['organization_id'] ?? ''}' != org) return;
    final settings = notificationSettings.value;
    if (settings.popup && !_active.any((a) => a['id'] == n['id'])) setState(() => _active.add(n));
    if (settings.sound) SystemSound.play(SystemSoundType.alert);
    if (settings.desktop) {
      final expense = n['expense_id'] as String?;
      // The system notification shows the stored text, as the website does.
      showSystemNotification(
        id: '${n['id']}',
        title: '${n['title'] ?? ''}',
        body: '${n['message'] ?? ''}',
        payload: expense != null && expense.isNotEmpty ? '/expenses/$expense' : '/notifications',
        sound: settings.sound,
      );
    }
  }

  void _remove(Object? id) {
    if (mounted) setState(() => _active.removeWhere((n) => n['id'] == id));
  }

  void _open(Map<String, dynamic> n) {
    final expense = n['expense_id'] as String?;
    if ('${n['type']}'.startsWith('transfer_offer')) {
      context.go('/transfer-offers');
    } else if (expense != null && expense.isNotEmpty) {
      context.go('/expenses/$expense');
    } else {
      context.go('/notifications');
    }
  }

  @override
  Widget build(BuildContext context) => Stack(fit: StackFit.expand, children: [
        widget.child,
        if (_active.isNotEmpty)
          Positioned(
            left: 12,
            right: 12,
            top: 0,
            // Clear of the floating menu.
            bottom: 12 + MediaQuery.paddingOf(context).bottom,
            child: Align(
              alignment: Alignment.bottomRight,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 400),
                child: SingleChildScrollView(
                  reverse: true,
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    for (final n in _active.reversed)
                      _Popup(key: ValueKey(n['id']), notification: n, onClose: () => _remove(n['id']), onTap: () => _open(n)),
                  ]),
                ),
              ),
            ),
          ),
      ]);
}

class _Popup extends StatefulWidget {
  const _Popup({super.key, required this.notification, required this.onClose, required this.onTap});
  final Map<String, dynamic> notification;
  final VoidCallback onClose;
  final VoidCallback onTap;

  @override
  State<_Popup> createState() => _PopupState();
}

class _PopupState extends State<_Popup> {
  bool _visible = false;
  Timer? _auto;
  Timer? _removal;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _removal == null) setState(() => _visible = true);
    });
    _auto = Timer(const Duration(seconds: 5), _close);
  }

  @override
  void dispose() {
    _auto?.cancel();
    _removal?.cancel();
    super.dispose();
  }

  void _close() {
    if (!mounted || _removal != null) return;
    setState(() => _visible = false);
    _removal = Timer(const Duration(milliseconds: 300), widget.onClose);
  }

  @override
  Widget build(BuildContext context) {
    final n = widget.notification;
    final type = '${n['type']}';
    final display = translateNotification(type, '${n['title'] ?? ''}', '${n['message'] ?? ''}');
    const green = Color(0xFF16A34A), red = Color(0xFFDC2626), amber = Color(0xFFD97706);
    final (icon, color) = switch (type) {
      'expense_approved' => (Icons.check_circle_outline, green),
      'expense_rejected' || 'transfer_offer_rejected' => (Icons.cancel_outlined, red),
      'expense_submitted' || 'expense_assigned' => (Icons.schedule, const Color(0xFF2563EB)),
      'expense_verified' => (Icons.error_outline, const Color(0xFFCA8A04)),
      'balance_added' || 'transfer_offer_received' => (Icons.paid_outlined, amber),
      'transfer_offer_accepted' => (Icons.paid_outlined, green),
      'transfer_offer_cancelled' => (Icons.notifications_outlined, const Color(0xFF64748B)),
      _ => (Icons.notifications_outlined, const Color(0xFF4B5563)),
    };
    // bg-*-50 and border-*-200 of the popup card.
    final (background, border) = switch (type) {
      'expense_approved' || 'balance_added' || 'transfer_offer_accepted' => (const Color(0xFFF0FDF4), const Color(0xFFBBF7D0)),
      'expense_rejected' || 'transfer_offer_rejected' => (const Color(0xFFFEF2F2), const Color(0xFFFECACA)),
      'expense_submitted' || 'expense_assigned' => (const Color(0xFFEFF6FF), const Color(0xFFBFDBFE)),
      'expense_verified' => (const Color(0xFFFEFCE8), const Color(0xFFFEF08A)),
      'transfer_offer_received' => (const Color(0xFFFFFBEB), const Color(0xFFFDE68A)),
      'transfer_offer_cancelled' => (const Color(0xFFF8FAFC), const Color(0xFFE2E8F0)),
      _ => (Colors.white, const Color(0xFFE5E7EB)),
    };
    return AnimatedSlide(
      duration: const Duration(milliseconds: 300),
      offset: _visible ? Offset.zero : const Offset(1, 0),
      child: AnimatedOpacity(
        duration: const Duration(milliseconds: 300),
        opacity: _visible ? 1 : 0,
        child: Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Material(
            elevation: 6,
            color: background,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8), side: BorderSide(color: border, width: 2)),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () {
                widget.onTap();
                _close();
              },
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 8, 16),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Padding(padding: const EdgeInsets.only(top: 4), child: Icon(icon, size: 20, color: color)),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(display.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14, color: Color(0xFF111827))),
                        const SizedBox(height: 4),
                        Text(display.message, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, color: Color(0xFF4B5563))),
                        const SizedBox(height: 8),
                        Text(formatDate(n['created_at'], 'h:mm a'), style: const TextStyle(fontSize: 12, color: Color(0xFF9CA3AF))),
                      ]),
                    ),
                  ),
                  // No tooltip: the host sits inside the page, and a close icon is clear on its own.
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    onPressed: _close,
                    icon: Icon(Icons.close, size: 18, semanticLabel: t('notifications:popup.close')),
                  ),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
