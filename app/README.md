# PesoWise Employee (Flutter)

Android port of the PesoWise website's employee portal. Same Supabase database.

Server settings live in `env.json` (not committed): SUPABASE_URL, SUPABASE_ANON_KEY, PWT_SYNC.

    flutter run --dart-define-from-file=env.json
    flutter build apk --release --dart-define-from-file=env.json

Sign-in and password change show a Cloudflare Turnstile check (TURNSTILE_SITE_KEY and TURNSTILE_ORIGIN in env.json).
