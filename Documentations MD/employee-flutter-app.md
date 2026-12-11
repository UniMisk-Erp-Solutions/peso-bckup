# PesoWise Employee Android app (Flutter)

**Doc ID:** DOC-172  
**Status:** in progress  
**Last updated:** 2026-12-11  
**Owner / area:** Mobile app, employee portal  

---

## 1) Summary

`app/` holds an Android app for the employee portal. It uses the website's database through the
same public (anon) key and follows the website's phone view. The website code is not changed by it.

## 2) Features

- Sign-in with Cloudflare Turnstile, dashboard, expenses (single and batch), money and reports,
  notifications, settings, help, English / Hindi / Gujarati.
- App-only additions: floating glass bottom menu that hides while scrolling, notification count
  badges, and a notification menu with filter, sort and mark all as read.

## 3) Build

Create `app/env.json` (not committed) with `SUPABASE_URL`, `SUPABASE_ANON_KEY`, `PWT_SYNC`,
`TURNSTILE_SITE_KEY` and `TURNSTILE_ORIGIN`. Then, in `app/`:

    flutter test
    flutter build apk --release --dart-define-from-file=env.json

## 4) Limits

- The release build is signed with the debug key. A release key is needed before distribution.
- Android only. Not every screen has been checked on a phone after the latest layout changes.
- Text scaling is capped at 1.05 of the phone's setting.
- Notification filter and sort work on the latest 100 notifications.
