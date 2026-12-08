# Financial integrity ledger (tamper detection) — PesoBackup

**Doc ID:** DOC-169  
**Status:** deployed (PesoBackup only; **not** applied to main PesoWise)  
**Last updated:** 2026-12-08  
**Owner / area:** Security, Supabase, Server operations

---

## 1) Summary

Every change to a financial record on PesoBackup is now written to a hash-chained, append-only
ledger inside the database. A verifier running outside the database signs checkpoints with an
Ed25519 key, compares the live data and receipt files with the ledger, and alerts admins when
something does not match. It detects and reports. It never changes a financial record.

It is not a blockchain: there is one operator and one copy of the data. It gives tamper
**evidence**, not tamper prevention.

Main PesoWise production was not migrated, deployed to or tested against. Applying this there
needs the owner's explicit approval.

---

## 2) Problem / requirement

Anyone with database access, or a stolen privileged key, could change an amount, a balance or a
receipt and nothing would show it. Requested: SHA-256 hashing, hash chaining, append-only
history, Ed25519 signatures with the key outside the database, receipt integrity, independent
verification, alerts, and a baseline of existing records, without changing existing behaviour.

---

## 3) Architecture

```
app / RPC / edge function / Tally / import / psql
        |  (any write to a watched table)
        v
  AFTER trigger zzz_integrity_capture (ENABLE ALWAYS)
        v
  integrity.pending  --(at commit, same transaction)-->  integrity.events  (hash chain per organization)
                                                              |
                        host: /usr/local/sbin/pesowise-integrity (verifier)
                        key  /etc/pesowise-integrity/ed25519.pem   (root, 0600; never in the DB or repo)
                        log  /var/lib/pesowise-integrity/checkpoints.jsonl (append-only attribute, mirrored)
                                                              |
                        alerts: in-app notification + e-mail + findings.jsonl
```

- **Central coverage.** Capture is a database trigger, so it applies to all current and future
  users, organizations and roles, whatever the write path. `ENABLE ALWAYS` is required because
  imports that use `session_replication_role = replica` would skip ordinary triggers.
- **Atomicity.** The ledger entry is written in the business transaction. A rollback leaves no
  entry. If capture fails, the business write fails.
- **Concurrency.** Chaining happens at commit time under a per-organization advisory lock, after
  all row locks are held.
- **Isolation.** One chain per organization. `anon`, `authenticated` and `service_role` have no
  access to the `integrity` schema. Alerts go to that organization's admins only (master admins
  for platform-level findings) and contain no amounts or names.
- **Independence.** The verifier recomputes hashes with its own SQL and does not call the
  `integrity.*` hash functions. Signed checkpoints record each chain head, the trigger set and the
  ledger function definitions, so recalculating hashes inside the database does not go unnoticed.

### What is watched

`expenses`, `expense_line_items`, `expense_form_field_values`, `profiles` (identity, balance,
active and master-admin flags), `balance_ledger`, `expense_balance_deductions`,
`money_assignments`, `money_return_requests`, `balance_transfer_offers`,
`cash_transfer_history`, `balance_historical_anchors`, `balance_import_batches`,
`balance_import_rows`, `report_historical_reconciliation_events`, `organization_payments`,
`organization_memberships`, `attachments`, `pwt_registry`, `pwt_vouchers`,
`pwt_inbound_payments`, `pwt_deletion_jobs`, `storage.objects` (receipts bucket).

The covered columns are fixed at install time and stored in `integrity.watched`.

### Findings

| Kind | Meaning |
|---|---|
| `row_modified_outside_ledger`, `row_deleted_outside_ledger`, `unrecorded_row` | Data differs from the ledger (capture was bypassed) |
| `chain_broken`, `checkpoint_mismatch`, `ledger_truncated` | The ledger was altered, recalculated, cut or rolled back |
| `capture_disabled`, `append_only_disabled`, `integrity_config_changed`, `database_replaced` | The protection itself was changed |
| `checkpoint_log_tampered`, `verifier_failed` | Verifier evidence damaged, or it could not check |
| `direct_database_write` | A write from a database session instead of the application |
| `unexplained_balance_change` | A balance moved with no money record in the same transaction |
| `approved_amount_changed`, `financial_history_rewritten`, `table_truncated` | Suspicious change to settled money |
| `receipt_content_altered`, `receipt_missing`, `receipt_replaced`, `columns_not_covered` | Receipt files or schema drift |

Detection time: about 1 minute for changes recorded in the ledger (`quick`, every minute);
up to about 15 minutes when capture was bypassed (`full`, every 15 minutes). Each receipt file is
re-read about once a day.

---

## 4) Key files

```
supabase/migrations/20261207100000_financial_integrity_ledger_v1.sql
supabase/rollbacks/20261207100000_financial_integrity_ledger_v1_rollback.sql
scripts/integrity/verifier.py
scripts/integrity/install-pesobackup.sh
scripts/integrity/pesowise-integrity-{quick,full}.{service,timer}
scripts/integrity/baseline-reconciliation.sql
scripts/integrity/offhost-verify.mjs
scripts/integrity/test/e2e.py
```

No application (`src/`) or edge function code changed. The existing Notifications page shows the
new `integrity_alert` type with its generic style.

---

## 5) Database / migrations

`20261207100000_financial_integrity_ledger_v1.sql` was applied to PesoBackup on 2026-12-07 as
`supabase_admin`. It adds the `integrity` schema and triggers only. No row, policy, grant or
function in `public` changed. Writes to watched tables wait while it runs. No PostgREST reload.

---

## 6) Deployment and operating

Public verification key (Ed25519, SPKI):
`MCowBQYDK2VwAyEAoWA4/O5CjjAA9mxcmHR3M8zo8MSLIWmXt10Gii/eZII=`

Install order for a rebuild: back up and test the restore, run `install-pesobackup.sh`, apply the
migration, `pesowise-integrity init`, `pesowise-integrity files-baseline`, enable both timers.

```
sudo pesowise-integrity status
sudo pesowise-integrity test-alert
sudo journalctl -u pesowise-integrity-quick -u pesowise-integrity-full --since today
```

- On an alert, investigate. Do not "fix" data until the cause is known.
- Maintenance SQL that changes financial rows will raise `direct_database_write`. Expected.
- A migration that adds a column to a watched table raises `columns_not_covered`. One that renames,
  drops or retypes a covered column needs a rollback, migrate and re-apply (new baseline).
- After any other reviewed change to the ledger objects: `sudo pesowise-integrity accept-config`.
- `offhost-verify.mjs` keeps a verified copy of the signed checkpoints on a second machine. It is
  not scheduled by this change.

---

## 7) Baseline

The baseline proves nothing changed after 2026-12-07. It does not prove that earlier history was
right. `baseline-reconciliation.sql` lists pre-existing inconsistencies (read-only); review them
separately. Results are not recorded in this repository.

---

## 8) Test plan and results (2026-12-07)

All destructive tests ran on a throwaway container (no network) restored from the PesoBackup
backup: `sudo python3 e2e.py all --migration ... --rollback ... --verifier ...`.
**83 tests, 83 passed.** Output: `scripts/integrity/test/results-2026-12-07.txt`.

- [x] 46 application steps (approvals, credits, adjustment, transfer, returns, expense and
      attachment changes, Tally payment import, 4 refusals) behave identically without and with
      the ledger; balances and money history identical
- [x] No false alarm after that activity
- [x] 16 attack scenarios detected, including deleted transactions, manipulated balances,
      recalculated hashes, truncation and disabled triggers; verifier changed no financial row
- [x] Receipt altered, removed or replaced detected
- [x] Append-only refused even for the superuser; checkpoint log edits detected
- [x] 2,000 concurrent credits (20 clients), 2,000 inserts, 960 overlapping transactions: no
      failure, no deadlock, no chain gap
- [x] Backup with ledger restores and verifies; restoring an older state is detected
- [x] Rollback and re-apply
- [x] Failed alert e-mail is retried (4 checks); off-server checkpoint copy detects removed,
      rewritten and forged history (3 checks)

Not tested: signed-in web workflows and a real TallyPrime connector run (database-level Tally
import was part of the 83 tests).

### Performance (throwaway copy, median of 3 × 10 s)

| Operation | Clients | Without ms | With ms |
|---|---|---|---|
| Add funds RPC | 1 | 3.49 | 6.13 |
| Add funds RPC | 10 | 25.39 | 41.86 |
| Expense insert | 1 | 2.38 | 3.42 |
| Expense insert | 10 | 7.13 | 20.84 |
| 2,000-row bulk update | 1 | 14,678 | 16,560 |

Writes to one organization queue briefly at commit, which is why 10-client inserts slow most.
A full verification takes about 60–70 s of one core.

---

## 9) Limitations

1. The verifier, key and checkpoints run on the same server as the database. Protection holds
   against database-level attackers, not against root on that server.
2. A database superuser can disguise a session as the application. The change is still recorded.
3. Changes made through the application with valid privileged credentials are recorded, and
   alerted only where a money rule applies.
4. Replica-mode inserts are trusted.
5. A receipt altered between upload and first fingerprint is not detected.
6. If the verifier stops, nothing alerts by itself.
7. Not watched: categories, settings, audit logs, `auth` tables.
8. Existing permissions were preserved: this detects direct changes, it does not block them.

---

## 10) Rollback

Disable both timers, then apply
`supabase/rollbacks/20261207100000_financial_integrity_ledger_v1_rollback.sql`. It removes the
triggers and renames the ledger schema, keeping it as evidence. It changes no financial row.

---

## 11) Related docs

- [Sensitive local data policy](./sensitive-local-data-policy.md)
- [Security hardening 2026-11](./security-hardening-pentest-2026-11.md)

---

## Revision log

| Date | Revision | Author | Notes |
|------|----------|--------|-------|
| 2026-12-07 | 1.0 | Agent | Built, tested (83/83) and deployed to PesoBackup |
| 2026-12-08 | 1.2 | Agent | Alert retry and second-machine checkpoint copy; published without operational details |
