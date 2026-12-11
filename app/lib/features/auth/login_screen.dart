import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/db.dart';
import '../../core/env.dart';
import '../../core/session.dart';
import '../../core/theme.dart';
import '../../widgets/turnstile.dart';
import '../../widgets/ui.dart';
import '../money/web_widgets.dart';

/// Website's Auth page. A phone has no subdomain, so the organisation's short
/// name is typed (like the website's local tenant box).
class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});
  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _org = TextEditingController();
  final _id = TextEditingController();
  final _password = TextEditingController();
  bool _busy = false;
  String _captcha = '';
  int _captchaRound = 0;
  bool _show = false;
  Map<String, dynamic>? _tenant;
  bool _employeeIdEnabled = false;
  String? _tenantError;
  bool _lookupFailed = false;

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((p) {
      final label = p.getString('tenant_label');
      if (label != null && label.isNotEmpty && mounted) {
        _org.text = label;
        _resolveTenant();
      }
    });
  }

  @override
  void dispose() {
    _org.dispose();
    _id.dispose();
    _password.dispose();
    super.dispose();
  }

  String get _label => _org.text.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9-]'), '');

  Future<void> _resolveTenant() async {
    final label = _label;
    (await SharedPreferences.getInstance()).setString('tenant_label', label);
    if (label.isEmpty) {
      setState(() {
        _tenant = null;
        _tenantError = null;
        _lookupFailed = false;
        _employeeIdEnabled = false;
      });
      return;
    }
    try {
      final data = await db.rpc('get_organization_by_subdomain', params: {'p_subdomain': label});
      final rows = List<Map<String, dynamic>>.from(data as List);
      var enabled = false;
      if (rows.isNotEmpty) {
        enabled = await db.rpc('get_organization_feature_enabled', params: {
              'p_organization_id': rows.first['id'],
              'p_feature_key': 'employee_id_login',
            }) ==
            true;
      }
      if (!mounted || label != _label) return;
      setState(() {
        _tenant = rows.isEmpty ? null : rows.first;
        _tenantError = rows.isEmpty ? t('auth:tenantNotConfigured') : null;
        _lookupFailed = false;
        _employeeIdEnabled = enabled;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _tenantError = t('auth:orgSettingsUnavailable');
          _lookupFailed = true;
        });
      }
    }
  }

  void _fail(String message, [String? title]) =>
      showToast(context, title ?? t('auth:signInFailed'), message: message, error: true);

  Future<void> _signIn() async {
    final id = _id.text.trim();
    final password = _password.text;
    if (id.isEmpty) return _fail(t('auth:identifierRequired'), t('auth:validationError'));
    if (password.length < 6) return _fail(t('auth:passwordMin'), t('auth:validationError'));
    if (TurnstileBox.enabled && _captcha.isEmpty) {
      return _fail('Security verification is required. Complete the CAPTCHA below and try again.');
    }
    setState(() => _busy = true);
    try {
      if (_label.isNotEmpty && _tenant == null) await _resolveTenant();
      if (_label.isNotEmpty && _tenant == null) throw Exception(_tenantError ?? t('auth:orgStillLoading'));

      var email = id.toLowerCase();
      if (id.contains('@')) {
        if (_tenant != null) {
          final allowed = await db.rpc('email_can_sign_in_on_tenant', params: {'p_email': id, 'p_organization_id': _tenant!['id']});
          if (allowed != true) throw Exception(t('auth:cannotSignInSubdomain'));
        }
      } else {
        if (_tenant == null || !_employeeIdEnabled) throw Exception(t('auth:enterEmailWithAt'));
        final data = await db.rpc('get_employee_auth_email', params: {'p_organization_id': _tenant!['id'], 'p_employee_id': id});
        email = data is String ? data.trim() : '';
        if (email.isEmpty) throw Exception(t('auth:invalidEmployeeId'));
      }

      await db.auth.signInWithPassword(email: email, password: password, captchaToken: _captcha.isEmpty ? null : _captcha);
      await session.load();
    } catch (e) {
      if (mounted) _fail(errorText(e));
    } finally {
      // A token works once: ask for a new one.
      if (mounted) {
        setState(() {
          _busy = false;
          _captcha = '';
          _captchaRound++;
        });
      }
    }
  }

  /// The legal pages live on the website.
  Widget _footer() {
    final site = Uri.tryParse(Env.turnstileOrigin);
    if (site == null || !site.hasScheme) return const SizedBox.shrink();
    final style = textXs.copyWith(color: AppColors.mutedForeground.withValues(alpha: 0.7));
    Widget link(String label, String path) => InkWell(
          onTap: () => launchUrl(site.resolve(path), mode: LaunchMode.externalApplication),
          child: Padding(padding: const EdgeInsets.symmetric(vertical: 4), child: Text(label, style: style)),
        );
    return Padding(
      padding: const EdgeInsets.only(top: 28),
      child: Wrap(
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 12,
        children: [
          link('Privacy Policy', '/privacy'),
          Text('·', style: style),
          link('Terms', '/toc'),
          Text('·', style: style),
          link('Data Rights', '/legal/data-rights'),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final label = _employeeIdEnabled ? t('auth:employeeIdOrEmail') : t('auth:email');
    final name = _tenant?['name'] as String?;
    final slug = _tenant?['slug'] as String?;
    final logo = '${_tenant?['logo_url'] ?? ''}'.trim();
    final logoUrl = logo.isEmpty || logo.startsWith('http') ? logo : db.storage.from('organization-logos').getPublicUrl(logo);
    final defaultLogo = Image.asset('assets/images/HERO.png', height: 64);
    final pad = cardPad(context);
    final tint = Color.alphaBlend(AppColors.primary.withValues(alpha: 0.1), AppColors.background);
    const input = TextStyle(fontSize: 16);
    const platform = TextStyle(fontSize: 24, height: 1.15, fontWeight: FontWeight.w600, letterSpacing: -0.6);
    return Scaffold(
      body: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
              begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [tint, AppColors.background, tint]),
        ),
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 448),
                child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  WebCard(
                    child: Padding(
                      padding: EdgeInsets.all(pad),
                      child: AutofillGroup(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                          Center(
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 240),
                              child: logoUrl.isEmpty
                                  ? defaultLogo
                                  : Image.network(logoUrl,
                                      height: 64, fit: BoxFit.contain, errorBuilder: (_, _, _) => defaultLogo),
                            ),
                          ),
                          const SizedBox(height: 22),
                          if (name != null) ...[
                            Text(name,
                                textAlign: TextAlign.center,
                                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: AppColors.primary)),
                            const SizedBox(height: 14),
                          ],
                          Text(
                            t('auth:platformTitle'),
                            textAlign: TextAlign.center,
                            style: platform.copyWith(color: name != null ? AppColors.mutedForeground : AppColors.foreground),
                          ),
                          const SizedBox(height: 6),
                          Text(t('auth:platformDescription'), textAlign: TextAlign.center, style: textSm),
                          if (slug != null && slug.isNotEmpty) ...[
                            const SizedBox(height: 4),
                            Text(t('auth:tenantLabel', {'slug': slug}),
                                textAlign: TextAlign.center, style: textXs.copyWith(fontFamily: 'monospace', fontSize: 11)),
                          ],
                          SizedBox(height: pad),
                          WebField(
                            t('nav:organization'),
                            child: Focus(
                              onFocusChange: (focused) {
                                if (!focused) _resolveTenant();
                              },
                              child: TextField(
                                controller: _org,
                                style: input,
                                autocorrect: false,
                                textInputAction: TextInputAction.next,
                                decoration: InputDecoration(
                                    hintText: 'e.g. ml or mistryandshah', errorText: _tenantError, errorMaxLines: 3),
                              ),
                            ),
                          ),
                          if (_lookupFailed) ...[
                            const SizedBox(height: 8),
                            Align(
                              alignment: Alignment.centerRight,
                              child: OutlinedButton(
                                  style: outlineStyle(small: true), onPressed: _resolveTenant, child: Text(t('auth:retry'))),
                            ),
                          ],
                          const SizedBox(height: 16),
                          WebField(
                            label,
                            child: TextField(
                              controller: _id,
                              style: input,
                              autocorrect: false,
                              keyboardType: _employeeIdEnabled ? TextInputType.text : TextInputType.emailAddress,
                              autofillHints: const [AutofillHints.username],
                              textInputAction: TextInputAction.next,
                              decoration: InputDecoration(
                                hintText: _employeeIdEnabled
                                    ? t('auth:employeeIdOrEmailPlaceholder')
                                    : t('auth:emailPlaceholder'),
                              ),
                            ),
                          ),
                          const SizedBox(height: 16),
                          WebField(
                            t('auth:password'),
                            child: TextField(
                              controller: _password,
                              style: input,
                              obscureText: !_show,
                              autofillHints: const [AutofillHints.password],
                              onSubmitted: (_) => _signIn(),
                              decoration: InputDecoration(
                                hintText: '••••••••',
                                suffixIconConstraints: const BoxConstraints(minWidth: 40, minHeight: 40),
                                suffixIcon: IconButton(
                                  tooltip: _show ? t('auth:hidePassword') : t('auth:showPassword'),
                                  visualDensity: VisualDensity.compact,
                                  color: AppColors.mutedForeground,
                                  iconSize: 16,
                                  icon: Icon(_show ? Icons.visibility_off_outlined : Icons.visibility_outlined),
                                  onPressed: () => setState(() => _show = !_show),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 16),
                          FilledButton(
                            style: primaryStyle(),
                            onPressed: _busy || (TurnstileBox.enabled && _captcha.isEmpty) ? null : _signIn,
                            child: Row(mainAxisAlignment: MainAxisAlignment.center, mainAxisSize: MainAxisSize.min, children: [
                              if (_busy) ...[const WebSpinner(color: Colors.white), const SizedBox(width: 8)],
                              Flexible(child: Text(t('auth:signIn'))),
                            ]),
                          ),
                        ]),
                      ),
                    ),
                  ),
                  _footer(),
                  // As on the website, the check sits under the footer links; Sign In still waits for it.
                  if (TurnstileBox.enabled) ...[
                    const SizedBox(height: 20),
                    Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 300),
                        child: TurnstileBox(key: ValueKey(_captchaRound), onToken: (token) => setState(() => _captcha = token)),
                      ),
                    ),
                  ],
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
