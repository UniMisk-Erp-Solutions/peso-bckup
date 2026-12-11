import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/db.dart';
import '../../core/i18n.dart';
import '../../core/session.dart';
import '../../core/theme.dart';
import '../../widgets/turnstile.dart';
import '../../widgets/ui.dart';
import 'web_widgets.dart';

/// The website's Edit Profile drawer (components/Layout.tsx), full screen on phones.
Future<void> showProfileSheet(BuildContext context) => Navigator.of(context, rootNavigator: true)
    .push(MaterialPageRoute<void>(fullscreenDialog: true, builder: (_) => const ScaffoldMessenger(child: _ProfileSheet())));

class _ProfileSheet extends StatefulWidget {
  const _ProfileSheet();
  @override
  State<_ProfileSheet> createState() => _ProfileSheetState();
}

class _ProfileSheetState extends State<_ProfileSheet> {
  final _name = TextEditingController(text: session.profile?['name'] as String? ?? '');
  final _current = TextEditingController();
  final _new = TextEditingController();
  final _confirm = TextEditingController();
  final _shown = <TextEditingController>{};
  // A context below the sheet's own ScaffoldMessenger, so messages show on top.
  final _body = GlobalKey();
  bool _savingName = false;
  bool _changing = false;
  String _captcha = '';
  int _captchaRound = 0;

  @override
  void dispose() {
    for (final c in [_name, _current, _new, _confirm]) {
      c.dispose();
    }
    super.dispose();
  }

  void _toast(String title, String message, {bool error = false}) {
    final c = _body.currentContext;
    if (c != null) showToast(c, title, message: message, error: error);
  }

  Future<void> _saveName() async {
    final name = _name.text.trim();
    setState(() => _savingName = true);
    try {
      await db.from('profiles').update({'name': name}).eq('user_id', session.userId);
      session.profile?['name'] = name;
      await session.refreshBalance(); // also tells listeners to redraw the name
      _toast(t('nav:profileUpdated'), t('nav:nameUpdatedDescription'));
    } catch (e) {
      debugPrint('Name update: $e');
      _toast(t('common:error'), errorText(e), error: true);
    }
    if (mounted) setState(() => _savingName = false);
  }

  Future<void> _changePassword() async {
    final email = session.user?.email;
    if (email == null) return;
    setState(() => _changing = true);
    try {
      // Verify the current password by signing in again.
      try {
        await db.auth.signInWithPassword(email: email, password: _current.text, captchaToken: _captcha.isEmpty ? null : _captcha);
      } catch (_) {
        throw Exception(t('nav:currentPasswordIncorrect'));
      }
      try {
        await db.rpc('register_my_account_audit_context_v1', params: {'p_source': 'account_settings', 'p_method': 'self_service'});
      } catch (_) {
        // Recorded as unattributed rather than blocking the change.
      }
      await db.auth.updateUser(UserAttributes(password: _new.text));
      _toast(t('nav:passwordChanged'), t('nav:passwordChangedDescription'));
      if (mounted) {
        _current.clear();
        _new.clear();
        _confirm.clear();
      }
    } catch (e) {
      debugPrint('Password change failed');
      _toast(t('common:error'), errorText(e), error: true);
    }
    if (mounted) {
      setState(() {
        _changing = false;
        _captcha = '';
        _captchaRound++;
      });
    }
  }

  Widget _label(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text(text, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: Color(0xFF374151))),
      );

  Widget _password(String labelKey, TextEditingController c, {bool valid = false, bool invalid = false, String? error}) {
    final shown = _shown.contains(c);
    final red = OutlineInputBorder(borderRadius: BorderRadius.circular(6), borderSide: const BorderSide(color: Color(0xFFFCA5A5)));
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const SizedBox(height: 16),
      _label(t('nav:$labelKey')),
      TextField(
        controller: c,
        obscureText: !shown,
        autocorrect: false,
        enableSuggestions: false,
        onChanged: (_) => setState(() {}),
        decoration: InputDecoration(
          hintText: t('nav:${labelKey}Placeholder'),
          enabledBorder: invalid ? red : null,
          suffixIcon: c.text.isEmpty
              ? null
              : Row(mainAxisSize: MainAxisSize.min, children: [
                  if (valid) const Icon(Icons.check_circle_outline, size: 16, color: Color(0xFF22C55E)),
                  IconButton(
                    tooltip: t('nav:${shown ? 'hidePassword' : 'showPassword'}'),
                    icon: Icon(shown ? Icons.visibility_off_outlined : Icons.visibility_outlined, size: 16, color: const Color(0xFF9CA3AF)),
                    onPressed: () => setState(() => shown ? _shown.remove(c) : _shown.add(c)),
                  ),
                ]),
        ),
      ),
      if (error != null)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Row(children: [
            const Icon(Icons.error_outline, size: 12, color: Color(0xFFEF4444)),
            const SizedBox(width: 4),
            Expanded(child: Text(error, style: const TextStyle(fontSize: 12, color: Color(0xFFEF4444)))),
          ]),
        ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final next = _new.text, confirm = _confirm.text;
    final long = next.length >= 8;
    final short = next.isNotEmpty && !long;
    final mismatch = confirm.isNotEmpty && next.isNotEmpty && confirm != next;
    return Scaffold(
      backgroundColor: Colors.white,
      body: SafeArea(
        child: Stack(children: [
          SingleChildScrollView(
            key: _body,
            padding: const EdgeInsets.all(24),
            child: Center(
              child: ConstrainedBox(
                // The website's drawer is at most sm:max-w-md wide.
                constraints: const BoxConstraints(maxWidth: 400),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: Text(t('nav:editProfileTitle'), textAlign: TextAlign.center, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
                  ),
                  const SizedBox(height: 8),
                  Text(t('nav:editProfileDescription'), textAlign: TextAlign.center, style: mutedSm),
                  const SizedBox(height: 16),
                  _label(t('nav:fullName')),
                  TextField(
                    controller: _name,
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(hintText: t('nav:yourName')),
                  ),
                  const Divider(height: 49),
                  Text(t('nav:changePassword'), style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: Color(0xFF374151))),
                  const SizedBox(height: 4),
                  Text(t('nav:editProfileDescription'), style: const TextStyle(fontSize: 12, color: Color(0xFF6B7280))),
                  _password('currentPassword', _current),
                  _password('newPassword', _new, valid: long, invalid: short, error: short ? t('nav:passwordMin8') : null),
                  _password('confirmPassword', _confirm,
                      valid: confirm.isNotEmpty && confirm == next && long, invalid: mismatch, error: mismatch ? t('nav:passwordMismatch') : null),
                  const SizedBox(height: 40),
                  Row(children: [
                    Expanded(child: OutlinedButton(onPressed: () => Navigator.pop(context), child: Text(t('common:cancel'), textAlign: TextAlign.center))),
                    const SizedBox(width: 8),
                    Expanded(
                      child: FilledButton(
                        onPressed: _savingName || _changing || _name.text.trim().isEmpty ? null : _saveName,
                        child: Text(_savingName ? t('common:saving') : t('nav:saveName'), textAlign: TextAlign.center),
                      ),
                    ),
                  ]),
                  if (_current.text.isNotEmpty || next.isNotEmpty || confirm.isNotEmpty) ...[
                    const SizedBox(height: 24),
                    if (TurnstileBox.enabled) ...[
                      TurnstileBox(key: ValueKey(_captchaRound), onToken: (token) => setState(() => _captcha = token)),
                      const SizedBox(height: 24),
                    ],
                    FilledButton(
                      onPressed: (TurnstileBox.enabled && _captcha.isEmpty) || _changing || _current.text.isEmpty || confirm.isEmpty || !long || next != confirm
                          ? null
                          : _changePassword,
                      child: Text(_changing ? t('nav:changingPassword') : t('nav:changePassword'), textAlign: TextAlign.center),
                    ),
                  ],
                ]),
              ),
            ),
          ),
          Positioned(
            top: 4,
            right: 4,
            child: IconButton(
              tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
              icon: Icon(Icons.close, size: 16, color: AppColors.mutedForeground),
              onPressed: () => Navigator.pop(context),
            ),
          ),
        ]),
      ),
    );
  }
}
