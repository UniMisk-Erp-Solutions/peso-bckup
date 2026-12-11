import 'package:flutter/material.dart';

import '../../core/db.dart';
import '../../core/i18n.dart';
import '../../core/prefs.dart';
import '../../core/session.dart';
import '../../core/theme.dart';
import '../../widgets/ui.dart';
import '../notifications/notification_store.dart';
import 'web_widgets.dart';

/// The employee sections of the website's phone settings (MobileSettingsView).
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});
  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  bool _loadingNotifications = true;
  bool _savingLanguage = false;

  @override
  void initState() {
    super.initState();
    loadNotificationSettings(session.userId).whenComplete(() {
      if (mounted) setState(() => _loadingNotifications = false);
    });
  }

  Future<void> _setLanguage(String code) async {
    if (code == I18n.instance.lang) return;
    setState(() => _savingLanguage = true);
    try {
      await db.from('profiles').update({'preferred_language': code}).eq('user_id', session.userId);
      session.profile?['preferred_language'] = code;
      await I18n.instance.setLanguage(code);
      if (mounted) showToast(context, t('common:languageSaved'));
    } catch (e) {
      debugPrint('Language: $e');
      if (mounted) showToast(context, t('common:languageSaveFailed'), error: true);
    }
    if (mounted) setState(() => _savingLanguage = false);
  }

  Future<void> _save(NotificationSettings next) async {
    final persisted = await saveNotificationSettings(session.userId, next);
    if (!mounted) return;
    showToast(context, 'Settings saved',
        message: persisted
            ? 'Your notification preferences have been updated'
            : 'Saved on this device. They will sync to your account once the server supports it.');
  }

  Future<void> _desktop(NotificationSettings s, bool on) async {
    if (!on) return _save(s.copyWith(desktop: false));
    final granted = await requestNotificationPermission();
    if (!mounted) return;
    await _save(s.copyWith(desktop: granted));
    if (!mounted) return;
    if (granted) {
      showToast(context, 'Notifications enabled', message: "You'll receive desktop notifications for new updates");
    } else {
      showToast(context, 'Permission denied', message: 'Please enable notifications in your phone settings', error: true);
    }
  }

  Widget _themeOption(String id, String title, String description) {
    final active = dashboardTheme.value == id;
    const emerald = Color(0xFF047857);
    return Container(
      // ring-2 ring-emerald-700/30
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        boxShadow: active ? [BoxShadow(color: emerald.withValues(alpha: 0.3), spreadRadius: 2)] : null,
      ),
      child: Material(
        color: active ? Color.alphaBlend(const Color(0xFFECFDF5).withValues(alpha: 0.6), Colors.white) : Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: BorderSide(color: active ? emerald : AppColors.border)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => setDashboardTheme(id),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, children: [
                Text(title, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                if (active) const Text('ACTIVE', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, letterSpacing: 0.5, color: emerald)),
              ]),
              const SizedBox(height: 4),
              Text(description, style: mutedXs),
            ]),
          ),
        ),
      ),
    );
  }

  /// A row of the Notifications card, divided from the one above.
  Widget _row(String title, String hint, bool value, ValueChanged<bool> onChanged, {IconData? icon, bool first = false}) => Container(
        constraints: const BoxConstraints(minHeight: 56),
        padding: const EdgeInsets.symmetric(vertical: 12),
        decoration: first ? null : BoxDecoration(border: Border(top: BorderSide(color: AppColors.border))),
        child: SwitchRow(title: title, hint: hint, value: value, onChanged: onChanged, icon: icon),
      );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([I18n.instance, dashboardTheme, notificationSettings]),
        builder: (context, _) {
          final s = notificationSettings.value;
          return AppPage(children: [
            WebCard(
              title: 'Dashboard Appearance',
              description: 'Visual theme only — data and features are unchanged.',
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                _themeOption('default', 'Legacy', 'The original PesoWise dashboard.'),
                const SizedBox(height: 8),
                _themeOption('old-money', 'Old Money', 'A private-banking aesthetic — ivory, emerald & brass.'),
              ]),
            ),
            const SizedBox(height: 16),
            WebCard(
              title: 'Language',
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                DropdownButtonFormField<String>(
                  key: ValueKey(I18n.instance.lang),
                  initialValue: I18n.instance.lang,
                  isExpanded: true,
                  icon: Icon(Icons.keyboard_arrow_down, size: 16, color: AppColors.mutedForeground),
                  items: [for (final e in I18n.languages.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
                  onChanged: _savingLanguage ? null : (v) => _setLanguage(v!),
                ),
                const SizedBox(height: 8),
                Text(t('common:languageDescription'), style: mutedXs),
              ]),
            ),
            const SizedBox(height: 16),
            // The website shows this card when it runs as an installed app.
            WebCard(
              title: t('settings:pwa.installedTitle'),
              titleSize: 18,
              icon: Icons.check_circle_outline,
              iconSize: 20,
              iconColor: const Color(0xFF16A34A),
              description: t('settings:pwa.installedDescription'),
              descriptionStyle: mutedSm,
            ),
            const SizedBox(height: 16),
            WebCard(
              title: 'Notifications',
              icon: Icons.notifications_outlined,
              child: _loadingNotifications
                  ? Text(t('common:loading'), style: mutedSm)
                  : Column(children: [
                      _row('Popup Notifications', 'Show popup when new notifications arrive', s.popup, (v) => _save(s.copyWith(popup: v)), first: true),
                      _row('Sound', 'Play a sound on new notifications', s.sound, (v) => _save(s.copyWith(sound: v)),
                          icon: s.sound ? Icons.volume_up_outlined : Icons.volume_off_outlined),
                      _row('Desktop Notifications', 'Native OS notification center', s.desktop, (v) => _desktop(s, v)),
                    ]),
            ),
          ]);
        },
      );
}
