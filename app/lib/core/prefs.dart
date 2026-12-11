import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Device-level choices. Dashboard theme is 'default' or 'old-money', as on the website.
final dashboardTheme = ValueNotifier<String>('default');

Future<void> loadPrefs() async {
  final p = await SharedPreferences.getInstance();
  dashboardTheme.value = p.getString('dashboard_theme') ?? 'default';
}

Future<void> setDashboardTheme(String value) async {
  dashboardTheme.value = value;
  (await SharedPreferences.getInstance()).setString('dashboard_theme', value);
}
