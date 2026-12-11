import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Reads the website's own translation files, so keys are `namespace:path.to.key`.
class I18n extends ChangeNotifier {
  I18n._();
  static final I18n instance = I18n._();

  static const languages = {'en': 'English', 'hi': 'हिन्दी', 'gu': 'ગુજરાતી'};
  static const _namespaces = [
    'analytics', 'auth', 'balances', 'common', 'dashboard', 'expenses', 'help', 'nav',
    'notifications', 'reports', 'settings', 'transfers', 'validation',
  ];

  final Map<String, Map<String, dynamic>> _data = {};
  String _lang = 'en';
  String get lang => _lang;

  Future<void> init() async {
    for (final l in languages.keys) {
      final map = <String, dynamic>{};
      for (final ns in _namespaces) {
        try {
          map[ns] = jsonDecode(await rootBundle.loadString('assets/locales/$l/$ns.json'));
        } catch (_) {
          // A language may not have every file; English is the fallback.
        }
      }
      _data[l] = map;
    }
    final prefs = await SharedPreferences.getInstance();
    _lang = prefs.getString('language') ?? 'en';
  }

  Future<void> setLanguage(String code) async {
    final next = languages.containsKey(code) ? code : 'en';
    if (next == _lang) return;
    _lang = next;
    (await SharedPreferences.getInstance()).setString('language', next);
    notifyListeners();
  }

  /// Raw JSON node (string, list or map); falls back to English.
  dynamic node(String key) {
    final parts = key.split(':');
    final ns = parts.length > 1 ? parts.first : 'common';
    final path = parts.last.split('.');
    dynamic walk(String l) {
      dynamic cur = _data[l]?[ns];
      for (final p in path) {
        if (cur is! Map) return null;
        cur = cur[p];
      }
      return cur;
    }

    return walk(_lang) ?? walk('en');
  }

  String translate(String key, [Map<String, Object?>? vars, String? fallback]) {
    dynamic value;
    final count = vars?['count'];
    if (count is num) value = node('${key}_${count == 1 ? 'one' : 'other'}');
    value ??= node(key);
    var text = value is String ? value : (fallback ?? key.split(':').last);
    vars?.forEach((k, v) => text = text.replaceAll('{{$k}}', '${v ?? ''}'));
    return text;
  }
}

/// `t('dashboard:currentBalance')`, `t('dashboard:x', {'date': d}, 'English fallback')`.
String t(String key, [Map<String, Object?>? vars, String? fallback]) =>
    I18n.instance.translate(key, vars, fallback);
