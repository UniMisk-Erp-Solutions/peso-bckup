# Local dev tenant picker on hardened servers

**Doc ID:** DOC-171  
**Status:** in progress  
**Last updated:** 2026-12-10  
**Owner / area:** Auth, local development  

---

## 1) Summary

On `localhost`, the sign-in page has a developer-only tenant picker. Against a server with the
DOC-167 hardening it showed a red "Database function missing" error. It now explains that the
organization list is private and offers manual entry. Production builds are unaffected.

---

## 2) Problem / requirement

`list_organizations_for_dev_login` is revoked from `anon` and `authenticated` (DOC-167). The
"permission denied" message contains the function name, so the picker reported it as a missing
migration, which invited re-running SQL that would not help.

---

## 3) Solution

Error code `42501` now shows a neutral note, hides the dropdown and "Refresh list", and keeps
manual entry (plus a "Clear" action when a tenant is set). Other errors are shown as before.
The server permission is deliberately left unchanged.

---

## 4) Key files

```
src/components/DevTenantSelector.tsx
src/components/__tests__/DevTenantSelector.test.tsx
```

---

## 5) Database / migrations

None.

---

## 6) Test plan

- [x] Unit tests: private list offers manual entry; other errors still shown
- [x] On localhost against the backup server, no red message on the sign-in page

---

## 7) Related docs

- [Security hardening after pentest](./security-hardening-pentest-2026-11.md)

---

## Revision log

| Date | Revision | Author | Notes |
|------|----------|--------|-------|
| 2026-12-10 | 1.0 | Claude Code | Initial doc |
