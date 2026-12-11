import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'db.dart';
import 'i18n.dart';


typedef DbRow = Map<String, dynamic>;

/// Port of the website's AuthContext for the employee portal.
class Session extends ChangeNotifier {
  Session._();
  static final Session instance = Session._();

  User? user;
  Map<String, dynamic>? profile; // id, name, email, organization_id, preferred_language, balance
  Map<String, dynamic>? organization; // id, name, slug, plan, logo_url, strategy_slug, subdomain
  String? role;
  String? organizationId;
  bool isAccountantCashier = false;
  Map<String, bool> featureFlags = {};
  String? blockMessage;
  num? balance;
  String roleLabel = 'Employee'; // organisation's own name for the role
  bool loading = true;
  String? loadError;

  RealtimeChannel? _balanceChannel;
  RealtimeChannel? _flagsChannel;
  StreamSubscription<AuthState>? _sub;

  String get userId => user!.id;
  String get userName => (profile?['name'] as String?) ?? user?.email ?? '';
  bool get signedIn => user != null;
  bool get isEmployee => role == 'employee';
  bool hasFlag(String key) => featureFlags[key] == true;
  bool get orgBlocked => hasFlag('org_blocked');

  Future<void> init() async {
    user = db.auth.currentUser;
    _sub = db.auth.onAuthStateChange.listen((state) {
      if (state.event == AuthChangeEvent.signedOut) _clear();
    });
    if (user != null) {
      await load();
    } else {
      loading = false;
    }
  }

  Future<void> load() async {
    user = db.auth.currentUser;
    if (user == null) return _clear();
    loading = true;
    loadError = null;
    notifyListeners();
    try {
      final id = user!.id;
      final p = await db
          .from('profiles')
          .select('id, name, email, organization_id, preferred_language, balance, is_master_admin')
          .eq('user_id', id)
          .maybeSingle();
      profile = p;
      balance = p?['balance'] as num?;
      final language = p?['preferred_language'] as String?;
      if (language != null) await I18n.instance.setLanguage(language);

      final memberships = List<Map<String, dynamic>>.from(await db
          .from('organization_memberships')
          .select('organization_id, role, is_accountant_cashier')
          .eq('user_id', id)
          .eq('is_active', true));
      // Prefer the membership of the profile's current organization.
      final current = memberships.where((m) => m['organization_id'] == p?['organization_id']);
      final m = current.isNotEmpty ? current.first : (memberships.isNotEmpty ? memberships.first : null);
      role = p?['is_master_admin'] == true ? 'master_admin' : m?['role'] as String?;
      isAccountantCashier = m?['is_accountant_cashier'] == true;
      organizationId = (m?['organization_id'] ?? p?['organization_id']) as String?;

      if (organizationId != null) {
        organization = await db
            .from('organizations')
            .select('id, name, slug, plan, logo_url, strategy_slug, subdomain')
            .eq('id', organizationId!)
            .maybeSingle();
        await refreshFlags(notify: false);
        try {
          final s = await db
              .from('organization_settings')
              .select('approval_hierarchy_role_labels')
              .eq('organization_id', organizationId!)
              .maybeSingle();
          final labels = s?['approval_hierarchy_role_labels'];
          final label = labels is Map ? '${labels['employee'] ?? ''}'.trim() : '';
          roleLabel = label.isEmpty ? 'Employee' : label;
        } catch (e) {
          debugPrint('Role label: $e');
        }
      }
      _subscribe();
    } catch (e) {
      debugPrint('Session load failed: $e');
      loadError = '$e';
    }
    loading = false;
    notifyListeners();
  }

  Future<void> refreshFlags({bool notify = true}) async {
    final org = organizationId;
    if (org == null) return;
    try {
      final rows = await db.from('organization_features').select('feature_key, enabled').eq('organization_id', org);
      featureFlags = {for (final r in rows) r['feature_key'] as String: r['enabled'] == true};
      if (orgBlocked) {
        try {
          final o = await db.from('organizations').select('block_message').eq('id', org).maybeSingle();
          blockMessage = o?['block_message'] as String?;
        } catch (_) {}
      }
    } catch (e) {
      debugPrint('Feature flags refresh failed: $e');
    }
    if (notify) notifyListeners();
  }

  Future<void> refreshBalance() async {
    if (user == null) return;
    try {
      final r = await db.from('profiles').select('balance').eq('user_id', userId).maybeSingle();
      balance = (r?['balance'] as num?) ?? 0;
      notifyListeners();
    } catch (e) {
      debugPrint('Balance refresh failed: $e');
    }
  }

  void _subscribe() {
    _unsubscribe();
    _balanceChannel = db.channel('auth-balance-$userId')
      ..onPostgresChanges(
        event: PostgresChangeEvent.update,
        schema: 'public',
        table: 'profiles',
        filter: PostgresChangeFilter(type: PostgresChangeFilterType.eq, column: 'user_id', value: userId),
        callback: (payload) {
          final b = payload.newRecord['balance'];
          if (b is num) {
            balance = b;
            notifyListeners();
          } else {
            refreshBalance();
          }
        },
      )
      ..subscribe();
    final org = organizationId;
    if (org == null) return;
    _flagsChannel = db.channel('auth-org-features-$org')
      ..onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: 'public',
        table: 'organization_features',
        filter: PostgresChangeFilter(type: PostgresChangeFilterType.eq, column: 'organization_id', value: org),
        callback: (_) => refreshFlags(),
      )
      ..subscribe();
  }

  void _unsubscribe() {
    for (final c in [_balanceChannel, _flagsChannel]) {
      if (c != null) db.removeChannel(c);
    }
    _balanceChannel = null;
    _flagsChannel = null;
  }

  Future<void> signOut() async {
    try {
      await db.auth.signOut(scope: SignOutScope.local);
    } catch (e) {
      debugPrint('Sign out: $e');
    }
    _clear();
    (await SharedPreferences.getInstance()).remove('tenant_session');
  }

  void _clear() {
    _unsubscribe();
    user = null;
    profile = null;
    organization = null;
    role = null;
    organizationId = null;
    isAccountantCashier = false;
    featureFlags = {};
    blockMessage = null;
    balance = null;
    roleLabel = 'Employee';
    loading = false;
    notifyListeners();
  }

  @override
  void dispose() {
    _sub?.cancel();
    _unsubscribe();
    super.dispose();
  }
}

Session get session => Session.instance;
