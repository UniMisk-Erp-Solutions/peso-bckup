/// Values come from `--dart-define-from-file=env.json`. Public anon key only.
class Env {
  static const supabaseUrl = String.fromEnvironment('SUPABASE_URL');
  static const supabaseAnonKey = String.fromEnvironment('SUPABASE_ANON_KEY');
  static const pwtSync = String.fromEnvironment('PWT_SYNC') == '1';

  /// Cloudflare Turnstile, as on the website. Empty key = no check shown.
  static const turnstileSiteKey = String.fromEnvironment('TURNSTILE_SITE_KEY');

  /// A website address that the Turnstile widget lists under its hostnames.
  static const turnstileOrigin = String.fromEnvironment('TURNSTILE_ORIGIN');
}
