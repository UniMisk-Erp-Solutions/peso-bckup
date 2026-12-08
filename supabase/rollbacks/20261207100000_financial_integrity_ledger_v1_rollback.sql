-- Rollback for 20261207100000_financial_integrity_ledger_v1.sql
-- Removes the capture triggers. Business tables and rows are not touched.
-- The ledger itself is KEPT (renamed) as evidence; drop it by hand only when you are sure:
--   DROP SCHEMA integrity_retired_<timestamp> CASCADE;
-- Stop the verifier first:  systemctl disable --now pesowise-integrity-quick.timer pesowise-integrity-full.timer
-- Apply as supabase_admin.

BEGIN;
SET LOCAL lock_timeout = '30s';

DO $$
DECLARE r record;
BEGIN
  FOR r IN
    SELECT t.tgname, t.tgrelid::regclass AS rel
      FROM pg_trigger t
     WHERE t.tgname IN ('zzz_integrity_capture', 'zzz_integrity_truncate') AND NOT t.tgisinternal
  LOOP
    EXECUTE format('DROP TRIGGER %I ON %s', r.tgname, r.rel);
  END LOOP;
  IF to_regnamespace('integrity') IS NOT NULL THEN
    EXECUTE format('ALTER SCHEMA integrity RENAME TO %I', 'integrity_retired_' || to_char(clock_timestamp(), 'YYYYMMDDHH24MISS'));
  END IF;
END $$;

COMMIT;
