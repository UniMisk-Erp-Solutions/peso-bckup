import 'package:flutter/material.dart';

import '../../core/i18n.dart';
import '../../core/session.dart';
import '../../core/theme.dart';
import '../../widgets/ui.dart';
import '../settings/web_widgets.dart';
import 'notification_store.dart';

class NotificationSettingsScreen extends StatefulWidget {
  const NotificationSettingsScreen({super.key});
  @override
  State<NotificationSettingsScreen> createState() => _NotificationSettingsScreenState();
}

class _NotificationSettingsScreenState extends State<NotificationSettingsScreen> {
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    loadNotificationSettings(session.userId).whenComplete(() {
      if (mounted) setState(() => _loading = false);
    });
  }

  Future<void> _save(NotificationSettings next) async {
    await saveNotificationSettings(session.userId, next);
    if (mounted) showToast(context, t('settings:notificationsPage.saved'), message: t('settings:notificationsPage.savedHint'));
  }

  Future<void> _desktop(NotificationSettings s, bool on) async {
    if (on && !await requestNotificationPermission()) {
      if (mounted) {
        showToast(context, t('settings:notificationsPage.permissionDenied'), message: t('settings:notificationsPage.permissionDeniedHint'), error: true);
      }
      return;
    }
    await _save(s.copyWith(desktop: on));
  }

  Widget _switch(String key, bool value, ValueChanged<bool> onChanged, {IconData? icon}) => SwitchRow(
        title: t('settings:notificationsPage.${key}Label'),
        hint: t('settings:notificationsPage.${key}Hint'),
        value: value,
        onChanged: onChanged,
        icon: icon,
        iconSize: 16,
        titleSize: 16,
        hintStyle: mutedSm,
      );

  @override
  Widget build(BuildContext context) => AppPage(children: [
        
        Text(t('settings:notificationsPage.${_loading ? 'loadingDescription' : 'description'}'),
            style: TextStyle(fontSize: 16, color: AppColors.mutedForeground)),
        const SizedBox(height: 32),
        if (_loading)
          const Center(child: Padding(padding: EdgeInsets.symmetric(vertical: 32), child: SizedBox(width: 32, height: 32, child: CircularProgressIndicator(strokeWidth: 2))))
        else
          ValueListenableBuilder(
            valueListenable: notificationSettings,
            builder: (context, s, _) => WebCard(
              title: t('settings:notificationsPage.preferencesTitle'),
              titleSize: 18,
              icon: Icons.notifications_outlined,
              iconSize: 20,
              description: t('settings:notificationsPage.preferencesDescription'),
              descriptionStyle: mutedSm,
              headerBottom: 24,
              child: Column(children: [
                _switch('popup', s.popup, (v) => _save(s.copyWith(popup: v))),
                const SizedBox(height: 24),
                _switch('sound', s.sound, (v) => _save(s.copyWith(sound: v)), icon: s.sound ? Icons.volume_up_outlined : Icons.volume_off_outlined),
                const SizedBox(height: 24),
                _switch('desktop', s.desktop, (v) => _desktop(s, v)),
              ]),
            ),
          ),
      ]);
}
