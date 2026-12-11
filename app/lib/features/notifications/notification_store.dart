/// Port of lib/notificationSettings.ts and translateNotification.ts, plus the
/// Android notification plugin standing in for the browser's Notification API.
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/db.dart';
import '../../core/i18n.dart';
import '../../router.dart';

class NotificationSettings {
  const NotificationSettings({this.popup = true, this.sound = true, this.desktop = false});
  final bool popup, sound, desktop;

  factory NotificationSettings.fromJson(Object? raw) {
    final m = raw is Map ? raw : const {};
    bool read(String k, bool fallback) => m[k] is bool ? m[k] as bool : fallback;
    return NotificationSettings(popup: read('popup_enabled', true), sound: read('sound_enabled', true), desktop: read('desktop_enabled', false));
  }

  Map<String, bool> toJson() => {'popup_enabled': popup, 'sound_enabled': sound, 'desktop_enabled': desktop};

  NotificationSettings copyWith({bool? popup, bool? sound, bool? desktop}) =>
      NotificationSettings(popup: popup ?? this.popup, sound: sound ?? this.sound, desktop: desktop ?? this.desktop);
}

/// One shared copy of the signed-in user's preferences.
final notificationSettings = ValueNotifier<NotificationSettings>(const NotificationSettings());

String? _loadedFor;
Future<void>? _inflight;
String? _inflightFor;
bool _columnUnsupported = false;

bool _missingColumn(PostgrestException e) =>
    e.code == '42703' || e.code == 'PGRST204' || (e.message.contains('notification_settings') && e.message.contains('column'));

Future<void> loadNotificationSettings(String userId) {
  if (_loadedFor == userId) return Future.value();
  if (_inflight != null && _inflightFor == userId) return _inflight!;
  _inflightFor = userId;
  return _inflight = _load(userId).whenComplete(() => _inflight = null);
}

Future<void> _load(String userId) async {
  var fallback = const NotificationSettings();
  try {
    final raw = (await SharedPreferences.getInstance()).getString('notification_settings_$userId');
    if (raw != null) fallback = NotificationSettings.fromJson(jsonDecode(raw));
  } catch (_) {}
  notificationSettings.value = fallback;
  if (_columnUnsupported) {
    _loadedFor = userId;
    return;
  }
  try {
    final row = await db.from('profiles').select('notification_settings').eq('user_id', userId).maybeSingle();
    final stored = row?['notification_settings'];
    notificationSettings.value = stored != null ? NotificationSettings.fromJson(stored) : fallback;
    await _writeLocal(userId, notificationSettings.value);
    _loadedFor = userId;
  } on PostgrestException catch (e) {
    if (_missingColumn(e)) {
      _columnUnsupported = true;
      _loadedFor = userId;
    }
  } catch (e) {
    debugPrint('Notification settings: $e');
  }
}

Future<void> _writeLocal(String userId, NotificationSettings s) async =>
    (await SharedPreferences.getInstance()).setString('notification_settings_$userId', jsonEncode(s.toJson()));

/// Saves on the device first, then to the profile. Returns whether the server stored it.
Future<bool> saveNotificationSettings(String userId, NotificationSettings next) async {
  _loadedFor = userId;
  notificationSettings.value = next;
  await _writeLocal(userId, next);
  if (_columnUnsupported) return false;
  try {
    await db.from('profiles').update({'notification_settings': next.toJson()}).eq('user_id', userId);
    return true;
  } on PostgrestException catch (e) {
    if (_missingColumn(e)) _columnUnsupported = true;
    return false;
  } catch (_) {
    return false;
  }
}

// ── System notifications ──────────────────────────────────────────────────

final _plugin = FlutterLocalNotificationsPlugin();
Future<Object?>? _ready;

AndroidFlutterLocalNotificationsPlugin? get _android =>
    _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();

Future<Object?> _init() => _ready ??= _plugin.initialize(
      settings: const InitializationSettings(android: AndroidInitializationSettings('app_icon')),
      onDidReceiveNotificationResponse: (response) {
        final path = response.payload;
        if (path != null && path.isNotEmpty) router.go(path);
      },
    );

/// Asks for the Android 13+ permission when it has not been given yet.
Future<bool> requestNotificationPermission() async {
  try {
    await _init();
    return await _android?.requestNotificationsPermission() ?? false;
  } catch (e) {
    debugPrint('Notification permission: $e');
    return false;
  }
}

Future<void> showSystemNotification({required String id, required String title, required String body, required String payload, required bool sound}) async {
  try {
    await _init();
    if (await _android?.areNotificationsEnabled() != true) return;
    await _plugin.show(
      id: id.hashCode & 0x7fffffff,
      title: title,
      body: body,
      payload: payload,
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          // A channel's sound cannot change once created, so there is one for each choice.
          sound ? 'pesowise_updates' : 'pesowise_updates_silent',
          sound ? 'Updates' : 'Updates (silent)',
          importance: Importance.high,
          priority: Priority.high,
          playSound: sound,
          silent: !sound,
          timeoutAfter: 5000,
        ),
      ),
    );
  } catch (e) {
    debugPrint('System notification: $e');
  }
}

// ── Translation of the English text stored in the database ────────────────

({String title, String message}) translateNotification(String type, String title, String message) {
  ({String title, String message}) build(String key, Map<String, Object?> vars, [String messageKey = 'message']) =>
      (title: t('notifications:templates.$key.title'), message: t('notifications:templates.$key.$messageKey', vars));
  RegExpMatch? m(String pattern) => RegExp(pattern).firstMatch(message);

  var x = m(r'^Your expense "([^"]+)" \(([^)]+)\) has been approved by (.+)$');
  if (x != null) return build('expenseApproved', {'expenseTitle': x[1], 'amount': x[2], 'actor': x[3]});
  x = m(r'^Your expense "([^"]+)" has been verified by (.+)$');
  if (x != null) return build('expenseVerified', {'expenseTitle': x[1], 'actor': x[2]});
  x = m(r'^(.+) offered you (.+)\. Accept or reject with a reason\.$');
  if (x != null) return build('transferOfferReceived', {'sender': x[1], 'amount': x[2]});
  x = m(r'^(.+) accepted your transfer offer of (.+)\.$');
  if (x != null) return build('transferOfferAccepted', {'recipient': x[1], 'amount': x[2]});
  x = m(r'^(.+) rejected your transfer offer of (.+)\. Reason: (.+)$');
  if (x != null) return build('transferOfferRejected', {'recipient': x[1], 'amount': x[2], 'reason': x[3]});
  x = m(r'^(.+) cancelled the transfer offer of (.+)\.$');
  if (x != null) return build('transferOfferCancelled', {'sender': x[1], 'amount': x[2]});
  x = m(r'^Your balance has been updated\. (.+) has been added to your account by (.+)$');
  if (x != null) return build('balanceUpdated', {'amount': x[1], 'actor': x[2]});
  x = m(r'^Your expense "([^"]+)" has been rejected by (.+?)(?:\. Reason: (.+))?$');
  if (x != null) {
    return build('expenseRejected', {'expenseTitle': x[1], 'actor': x[2], 'reason': x[3]}, x[3] == null ? 'message' : 'messageWithReason');
  }
  x = m(r'^(.+?) has submitted a new expense: "([^"]+)"$');
  if (x != null) return build('newExpenseClaim', {'employee': x[1], 'expenseTitle': x[2]});
  if (m(r'^Your expense "([^"]+)" has been submitted and is awaiting (.+) review\.$') != null) {
    return (title: title, message: message);
  }
  x = m(r'^Expense "([^"]+)" from (.+?) is now awaiting (.+?) review\.$');
  if (x != null) return build('expenseForwarded', {'expenseTitle': x[1], 'employee': x[2], 'reviewer': x[3]});
  x = m(r'^(.+?) has verified "([^"]+)" \(([^)]+)\) from (.+?)\. Please review and approve\.$');
  if (x != null) return build('expenseVerifiedAwaiting', {'engineer': x[1], 'expenseTitle': x[2], 'amount': x[3], 'employee': x[4]});
  if (m(r'^Your expense "([^"]+)" was corrected by (.+?) and marked as adjusted(?:\. Reason: (.+))?\.$') != null) {
    return (title: title, message: message);
  }
  if (title.contains('Awaiting Approval')) {
    return (title: t('notifications:templates.expenseVerifiedAwaiting.title'), message: message);
  }
  final key = const {
    'expense_approved': 'expenseApproved',
    'expense_verified': 'expenseVerified',
    'expense_rejected': 'expenseRejected',
    'expense_submitted': 'newExpenseClaim',
    'balance_added': 'balanceUpdated',
    'transfer_offer_received': 'transferOfferReceived',
    'transfer_offer_accepted': 'transferOfferAccepted',
    'transfer_offer_rejected': 'transferOfferRejected',
    'transfer_offer_cancelled': 'transferOfferCancelled',
  }[type];
  return (title: key == null ? title : t('notifications:templates.$key.title'), message: message);
}
