-- Financial integrity ledger v1 (PesoBackup first; see Documentations MD/financial-integrity-ledger.md).
--
-- Adds a hash-chained, append-only record of every change to financial tables.
-- It never modifies a business row, a policy, a grant on public.* or a function in public.
-- Ed25519 signing is done OUTSIDE the database by scripts/integrity/verifier.py.
--
-- Apply as supabase_admin (superuser), in one transaction:
--   psql -U supabase_admin -d postgres -v ON_ERROR_STOP=1 -f <this file>
-- Writes to watched tables wait while the baseline is built (about a minute per 500k rows).

BEGIN;

SET LOCAL lock_timeout = '30s';
SET LOCAL statement_timeout = 0;

DO $$
BEGIN
  IF NOT (SELECT rolsuper FROM pg_roles WHERE rolname = current_user) THEN
    RAISE EXCEPTION 'apply this migration as a superuser (supabase_admin)';
  END IF;
  IF to_regclass('integrity.events') IS NOT NULL THEN
    RAISE EXCEPTION 'financial integrity ledger is already installed';
  END IF;
END $$;

CREATE SCHEMA integrity;
REVOKE ALL ON SCHEMA integrity FROM PUBLIC;

-- ---------------------------------------------------------------- tables
CREATE TABLE integrity.watched (
  tbl        text PRIMARY KEY,                 -- schema-qualified table name
  pk_cols    text[] NOT NULL,
  hash_cols  text[] NOT NULL,                  -- columns covered by the row hash
  fact_cols  text[] NOT NULL DEFAULT '{}',     -- values the verifier needs for money rules
  org_col    text,                             -- column holding organization_id
  org_via    text,                             -- or: column pointing at balance_import_batches
  filter_col text,
  filter_val text
);

CREATE TABLE integrity.events (
  id           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  chain_id     uuid   NOT NULL,                -- organization id, or all-zero for platform rows
  chain_seq    bigint NOT NULL,
  prev_hash    text   NOT NULL,
  event_hash   text   NOT NULL,
  tbl          text   NOT NULL,
  pk           text   NOT NULL,
  op           text   NOT NULL CHECK (op IN ('B','I','U','D','T','F')),
  row_hash     text,
  old_row_hash text,
  facts        jsonb,
  actor        uuid,
  source       text   NOT NULL,
  txid         bigint NOT NULL,
  recorded_at  timestamptz NOT NULL,
  UNIQUE (chain_id, chain_seq)
);
CREATE INDEX events_row_idx ON integrity.events (tbl, pk, id);

-- Holds captured changes until commit. Always empty between transactions.
CREATE TABLE integrity.pending (
  id           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  chain_id     uuid NOT NULL,
  tbl          text NOT NULL,
  pk           text NOT NULL,
  op           text NOT NULL,
  row_hash     text,
  old_row_hash text,
  facts        jsonb,
  actor        uuid,
  source       text NOT NULL,
  txid         bigint NOT NULL,
  recorded_at  timestamptz NOT NULL
);

CREATE TABLE integrity.alerts (
  id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  fingerprint text NOT NULL UNIQUE,
  severity    text NOT NULL CHECK (severity IN ('critical','high','warning')),
  kind        text NOT NULL,
  org_id      uuid,
  tbl         text,
  pk          text,
  detail      text NOT NULL,
  detected_at timestamptz NOT NULL DEFAULT now(),
  resolved_at timestamptz,
  resolved_note text
);

-- ---------------------------------------------------------------- helpers
CREATE FUNCTION integrity.pick(j jsonb, cols text[]) RETURNS jsonb
LANGUAGE sql IMMUTABLE AS $$
  SELECT COALESCE(jsonb_object_agg(c, j -> c), '{}'::jsonb) FROM unnest(cols) AS c
$$;

CREATE FUNCTION integrity.digest_text(t text) RETURNS text
LANGUAGE sql IMMUTABLE AS $$
  SELECT encode(sha256(convert_to(t, 'UTF8')), 'hex')
$$;

CREATE FUNCTION integrity.row_key(j jsonb, cols text[]) RETURNS text
LANGUAGE sql IMMUTABLE AS $$
  SELECT string_agg(COALESCE(j ->> c, ''), '|' ORDER BY n) FROM unnest(cols) WITH ORDINALITY AS u(c, n)
$$;

CREATE FUNCTION integrity.org_of(w integrity.watched, j jsonb) RETURNS uuid
LANGUAGE plpgsql STABLE SET search_path = pg_catalog AS $$
DECLARE v uuid;
BEGIN
  IF w.org_col IS NOT NULL THEN
    v := (j ->> w.org_col)::uuid;
  ELSIF w.org_via IS NOT NULL THEN
    SELECT b.organization_id INTO v FROM public.balance_import_batches b WHERE b.id = (j ->> w.org_via)::uuid;
  END IF;
  RETURN COALESCE(v, '00000000-0000-0000-0000-000000000000'::uuid);
END $$;

-- Appends one event to its organization chain. The advisory lock is taken at commit time
-- (after every row lock is already held) so chaining cannot deadlock with business locks.
CREATE FUNCTION integrity.append(p integrity.pending) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, integrity SET timezone = 'UTC' SET datestyle = 'ISO, YMD' AS $$
DECLARE v_seq bigint; v_prev text;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtextextended('integrity-chain:' || p.chain_id::text, 0));
  SELECT e.chain_seq, e.event_hash INTO v_seq, v_prev
    FROM integrity.events e WHERE e.chain_id = p.chain_id ORDER BY e.chain_seq DESC LIMIT 1;
  v_seq := COALESCE(v_seq, 0) + 1;
  v_prev := COALESCE(v_prev, repeat('0', 64));
  INSERT INTO integrity.events (chain_id, chain_seq, prev_hash, event_hash, tbl, pk, op, row_hash,
                                old_row_hash, facts, actor, source, txid, recorded_at)
  VALUES (p.chain_id, v_seq, v_prev,
          integrity.digest_text(jsonb_build_array(p.chain_id, v_seq, v_prev, p.tbl, p.pk, p.op, p.row_hash,
            p.old_row_hash, p.facts, p.actor, p.source, p.txid, extract(epoch FROM p.recorded_at))::text),
          p.tbl, p.pk, p.op, p.row_hash, p.old_row_hash, p.facts, p.actor, p.source, p.txid, p.recorded_at);
END $$;

CREATE FUNCTION integrity.seal() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, integrity AS $$
DECLARE r integrity.pending;
BEGIN
  DELETE FROM integrity.pending WHERE id = NEW.id RETURNING * INTO r;
  IF r.id IS NOT NULL THEN
    PERFORM integrity.append(r);
  END IF;
  RETURN NULL;
END $$;

-- Who is writing. session_user is the connection's login role; "role" is PostgREST's SET ROLE.
CREATE FUNCTION integrity.write_source() RETURNS text
LANGUAGE sql STABLE SET search_path = pg_catalog AS $$
  SELECT CASE
    WHEN current_setting('session_replication_role') = 'replica' THEN 'replica:' || session_user
    ELSE session_user || ':' || COALESCE(NULLIF(current_setting('role', true), 'none'), '')
  END
$$;

CREATE FUNCTION integrity.actor_id() RETURNS uuid
LANGUAGE plpgsql STABLE SET search_path = pg_catalog AS $$
BEGIN
  RETURN COALESCE(
    NULLIF(current_setting('request.jwt.claim.sub', true), ''),
    NULLIF(current_setting('request.jwt.claims', true), '')::jsonb ->> 'sub')::uuid;
EXCEPTION WHEN others THEN
  RETURN NULL;
END $$;

CREATE FUNCTION integrity.capture() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, integrity SET timezone = 'UTC' SET datestyle = 'ISO, YMD' AS $$
DECLARE
  w integrity.watched;
  jo jsonb; jn jsonb; ho text; hn text; ko text; kn text;
  v_tbl text := TG_TABLE_SCHEMA || '.' || TG_TABLE_NAME;
BEGIN
  SELECT * INTO w FROM integrity.watched x WHERE x.tbl = v_tbl;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'integrity: % has a capture trigger but no definition', v_tbl;
  END IF;

  IF TG_OP = 'TRUNCATE' THEN
    INSERT INTO integrity.pending (chain_id, tbl, pk, op, actor, source, txid, recorded_at)
    VALUES ('00000000-0000-0000-0000-000000000000', v_tbl, '*', 'T', integrity.actor_id(),
            integrity.write_source(), txid_current(), clock_timestamp());
    RETURN NULL;
  END IF;

  IF TG_OP <> 'INSERT' THEN jo := to_jsonb(OLD); END IF;
  IF TG_OP <> 'DELETE' THEN jn := to_jsonb(NEW); END IF;

  IF w.filter_col IS NOT NULL
     AND COALESCE(jn ->> w.filter_col, '') <> w.filter_val
     AND COALESCE(jo ->> w.filter_col, '') <> w.filter_val THEN
    RETURN NULL;
  END IF;
  -- A row leaving the filter is a deletion from the ledger's point of view; entering it, an insert.
  IF w.filter_col IS NOT NULL THEN
    IF jo IS NOT NULL AND jo ->> w.filter_col IS DISTINCT FROM w.filter_val THEN jo := NULL; END IF;
    IF jn IS NOT NULL AND jn ->> w.filter_col IS DISTINCT FROM w.filter_val THEN jn := NULL; END IF;
  END IF;

  IF jo IS NOT NULL THEN
    ko := integrity.row_key(jo, w.pk_cols);
    ho := integrity.digest_text(integrity.pick(jo, w.hash_cols)::text);
  END IF;
  IF jn IS NOT NULL THEN
    kn := integrity.row_key(jn, w.pk_cols);
    hn := integrity.digest_text(integrity.pick(jn, w.hash_cols)::text);
  END IF;

  IF ko = kn AND ho = hn THEN
    RETURN NULL;  -- nothing covered by the hash changed
  END IF;

  IF ko IS NOT NULL AND (kn IS NULL OR kn <> ko) THEN
    INSERT INTO integrity.pending (chain_id, tbl, pk, op, row_hash, old_row_hash, facts, actor, source, txid, recorded_at)
    VALUES (integrity.org_of(w, jo), v_tbl, ko, 'D', NULL, ho,
            jsonb_build_object('o', integrity.pick(jo, w.fact_cols)),
            integrity.actor_id(), integrity.write_source(), txid_current(), clock_timestamp());
  END IF;

  IF kn IS NOT NULL THEN
    INSERT INTO integrity.pending (chain_id, tbl, pk, op, row_hash, old_row_hash, facts, actor, source, txid, recorded_at)
    VALUES (integrity.org_of(w, jn), v_tbl, kn,
            CASE WHEN ko IS NOT DISTINCT FROM kn THEN 'U' ELSE 'I' END,
            hn, CASE WHEN ko = kn THEN ho END,
            CASE WHEN ko = kn
                 THEN jsonb_build_object('o', integrity.pick(jo, w.fact_cols), 'n', integrity.pick(jn, w.fact_cols))
                 ELSE jsonb_build_object('n', integrity.pick(jn, w.fact_cols)) END,
            integrity.actor_id(), integrity.write_source(), txid_current(), clock_timestamp());
  END IF;
  RETURN NULL;
END $$;

CREATE FUNCTION integrity.deny_mutation() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog AS $$
BEGIN
  RAISE EXCEPTION 'integrity.% is append-only', TG_TABLE_NAME USING ERRCODE = '42501';
END $$;

CREATE TRIGGER events_append_only BEFORE UPDATE OR DELETE ON integrity.events
  FOR EACH ROW EXECUTE FUNCTION integrity.deny_mutation();
CREATE TRIGGER events_no_truncate BEFORE TRUNCATE ON integrity.events
  FOR EACH STATEMENT EXECUTE FUNCTION integrity.deny_mutation();
ALTER TABLE integrity.events ENABLE ALWAYS TRIGGER events_append_only;
ALTER TABLE integrity.events ENABLE ALWAYS TRIGGER events_no_truncate;

CREATE CONSTRAINT TRIGGER pending_seal AFTER INSERT ON integrity.pending
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION integrity.seal();
ALTER TABLE integrity.pending ENABLE ALWAYS TRIGGER pending_seal;

-- Receipt content attestation, written by the external verifier only.
CREATE FUNCTION integrity.attest_file(p_name text, p_version text, p_sha256 text, p_size bigint) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, integrity AS $$
BEGIN
  INSERT INTO integrity.pending (chain_id, tbl, pk, op, row_hash, facts, source, txid, recorded_at)
  VALUES ('00000000-0000-0000-0000-000000000000', 'file:receipts', p_name, 'F', p_sha256,
          jsonb_build_object('version', p_version, 'size', p_size), 'verifier', txid_current(), clock_timestamp());
END $$;

-- In-app alert for the affected organization's admins (all-zero/NULL org: master admins).
-- Carries no financial values.
CREATE FUNCTION integrity.raise_alert(p_fingerprint text, p_severity text, p_kind text, p_org uuid,
                                      p_tbl text, p_pk text, p_detail text, p_notify boolean DEFAULT true)
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, integrity AS $$
DECLARE v_id bigint;
BEGIN
  INSERT INTO integrity.alerts (fingerprint, severity, kind, org_id, tbl, pk, detail)
  VALUES (p_fingerprint, p_severity, p_kind, NULLIF(p_org, '00000000-0000-0000-0000-000000000000'), p_tbl, p_pk, p_detail)
  ON CONFLICT (fingerprint) DO NOTHING
  RETURNING id INTO v_id;
  IF v_id IS NULL OR NOT p_notify THEN
    RETURN v_id;
  END IF;

  INSERT INTO public.notifications (user_id, organization_id, type, title, message)
  SELECT DISTINCT ON (m.user_id) m.user_id, m.organization_id, 'integrity_alert',
         'Financial data integrity alert',
         'An integrity check found an unexpected change (' || replace(p_kind, '_', ' ') ||
         '). Nothing was altered automatically. Reference INT-' || v_id || '.'
    FROM public.organization_memberships m
   WHERE m.is_active
     AND CASE
           WHEN EXISTS (SELECT 1 FROM public.organization_memberships a
                         WHERE a.organization_id = p_org AND a.role = 'admin' AND a.is_active)
             THEN m.organization_id = p_org AND m.role = 'admin'
           ELSE m.user_id IN (SELECT x.user_id FROM public.master_admin_memberships x WHERE x.is_active)
         END;
  RETURN v_id;
END $$;

REVOKE ALL ON ALL TABLES IN SCHEMA integrity FROM PUBLIC;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA integrity FROM PUBLIC;

-- ---------------------------------------------------------------- what is watched
-- spec: table, key columns, fact columns, excluded (volatile) columns, org column, org via, filter
CREATE TEMP TABLE _spec (t text, pk text[], facts text[], excl text[], org text, via text, only_cols text[], fcol text, fval text) ON COMMIT DROP;
INSERT INTO _spec VALUES
 ('public.expenses', '{id}', '{user_id,status,total_amount,deleted_at}', '{updated_at}', 'organization_id', NULL, NULL, NULL, NULL),
 ('public.expense_line_items', '{id}', '{expense_id,amount}', '{}', 'organization_id', NULL, NULL, NULL, NULL),
 ('public.expense_form_field_values', '{id}', '{expense_id}', '{updated_at}', 'organization_id', NULL, NULL, NULL, NULL),
 ('public.profiles', '{id}', '{user_id,balance}', '{}', 'organization_id', NULL,
    '{id,user_id,organization_id,balance,is_active,is_master_admin}', NULL, NULL),
 ('public.balance_ledger', '{id}', '{user_id,amount_delta,balance_before,balance_after}', '{}', 'organization_id', NULL, NULL, NULL, NULL),
 ('public.expense_balance_deductions', '{id}', '{employee_user_id,expense_id,expense_amount,balance_before,balance_after}', '{}', 'organization_id', NULL, NULL, NULL, NULL),
 ('public.money_assignments', '{id}', '{cashier_id,recipient_id,amount,is_returned}', '{updated_at}', 'organization_id', NULL, NULL, NULL, NULL),
 ('public.money_return_requests', '{id}', '{requester_id,cashier_id,amount,status}', '{updated_at}', 'organization_id', NULL, NULL, NULL, NULL),
 ('public.balance_transfer_offers', '{id}', '{transferrer_id,recipient_id,amount,status}', '{updated_at}', 'organization_id', NULL, NULL, NULL, NULL),
 ('public.cash_transfer_history', '{id}', '{transferrer_id,recipient_id,amount}', '{}', 'organization_id', NULL, NULL, NULL, NULL),
 ('public.balance_historical_anchors', '{id}', '{user_id,stated_balance,materialized_delta,status}', '{}', 'organization_id', NULL, NULL, NULL, NULL),
 ('public.balance_import_batches', '{id}', '{status,total_delta}', '{}', 'organization_id', NULL, NULL, NULL, NULL),
 ('public.balance_import_rows', '{id}', '{matched_user_id,input_amount}', '{}', NULL, 'batch_id', NULL, NULL, NULL),
 ('public.report_historical_reconciliation_events', '{id}', '{user_id,amount_delta}', '{}', 'organization_id', NULL, NULL, NULL, NULL),
 ('public.organization_payments', '{id}', '{amount,payment_status}', '{updated_at}', 'organization_id', NULL, NULL, NULL, NULL),
 ('public.organization_memberships', '{id}', '{user_id,role,is_active}', '{}', 'organization_id', NULL, NULL, NULL, NULL),
 ('public.attachments', '{id}', '{expense_id,deleted_at}', '{}', 'organization_id', NULL, NULL, NULL, NULL),
 ('public.pwt_registry', '{organization_id,tally_company,source_id}', '{amount,state}', '{updated_at}', 'organization_id', NULL, NULL, NULL, NULL),
 ('public.pwt_vouchers', '{organization_id,tally_company,voucher_date,voucher_number}', '{total,status}', '{}', 'organization_id', NULL, NULL, NULL, NULL),
 ('public.pwt_inbound_payments', '{id}', '{matched_user_id,amount,state}', '{last_seen_at}', 'organization_id', NULL, NULL, NULL, NULL),
 ('public.pwt_deletion_jobs', '{id}', '{expense_id,amount,status}', '{lease_until,not_before,attempts}', 'organization_id', NULL, NULL, NULL, NULL),
 ('storage.objects', '{id}', '{name,version}', '{}', NULL, NULL, '{id,bucket_id,name,version,metadata}', 'bucket_id', 'receipts');

DO $$
DECLARE s record; cols text[]; t record;
BEGIN
  FOR s IN SELECT * FROM _spec LOOP
    IF to_regclass(s.t) IS NULL THEN
      RAISE NOTICE 'integrity: % not present, skipped', s.t;
      CONTINUE;
    END IF;
    SELECT array_agg(a.attname::text ORDER BY a.attnum) INTO cols
      FROM pg_attribute a
     WHERE a.attrelid = to_regclass(s.t) AND a.attnum > 0 AND NOT a.attisdropped
       AND NOT (a.attname::text = ANY (s.excl))
       AND (s.only_cols IS NULL OR a.attname::text = ANY (s.only_cols));
    INSERT INTO integrity.watched VALUES (s.t, s.pk, cols, s.facts, s.org, s.via, s.fcol, s.fval);
    -- "zzz_" so capture runs after every existing AFTER trigger.
    -- ENABLE ALWAYS so imports running with session_replication_role = replica are recorded too.
    EXECUTE format('CREATE TRIGGER zzz_integrity_capture AFTER INSERT OR UPDATE OR DELETE ON %s FOR EACH ROW EXECUTE FUNCTION integrity.capture()', s.t);
    EXECUTE format('CREATE TRIGGER zzz_integrity_truncate AFTER TRUNCATE ON %s FOR EACH STATEMENT EXECUTE FUNCTION integrity.capture()', s.t);
    EXECUTE format('ALTER TABLE %s ENABLE ALWAYS TRIGGER zzz_integrity_capture', s.t);
    EXECUTE format('ALTER TABLE %s ENABLE ALWAYS TRIGGER zzz_integrity_truncate', s.t);
  END LOOP;
END $$;

-- ---------------------------------------------------------------- baseline of existing records
-- CREATE TRIGGER above holds a lock that blocks writers until COMMIT, so the baseline is consistent.
-- Row hashes are computed inside the query; the loop only chains them, with built-in functions.
-- (Calling the helper functions once per row from this loop exhausted server memory in testing.)
DO $$
DECLARE
  w integrity.watched; r record; q text;
  v_chain uuid; v_seq bigint; v_prev text; v_hash text;
  v_now timestamptz := clock_timestamp(); v_tx bigint := txid_current();
BEGIN
  PERFORM set_config('timezone', 'UTC', true);
  PERFORM set_config('datestyle', 'ISO, YMD', true);
  FOR w IN SELECT * FROM integrity.watched ORDER BY tbl LOOP
    v_chain := NULL;
    q := format($q$
      SELECT x.org, x.pk,
             encode(sha256(convert_to((SELECT jsonb_object_agg(c, x.j -> c) FROM unnest($1) c)::text, 'UTF8')), 'hex') AS row_hash,
             jsonb_build_object('n', (SELECT COALESCE(jsonb_object_agg(c, x.j -> c), '{}'::jsonb) FROM unnest($2) c)) AS facts
        FROM (SELECT to_jsonb(t) AS j, %s AS org, %s AS pk FROM %s t %s %s) x
       ORDER BY x.org, x.pk $q$,
      CASE
        WHEN w.org_col IS NOT NULL THEN format('COALESCE(t.%I, ''00000000-0000-0000-0000-000000000000''::uuid)', w.org_col)
        WHEN w.org_via IS NOT NULL THEN 'COALESCE(b.organization_id, ''00000000-0000-0000-0000-000000000000''::uuid)'
        ELSE '''00000000-0000-0000-0000-000000000000''::uuid'
      END,
      (SELECT string_agg(format('COALESCE(to_jsonb(t.%I) #>> ''{}'', '''')', c), ' || ''|'' || ' ORDER BY n)
         FROM unnest(w.pk_cols) WITH ORDINALITY u(c, n)),
      w.tbl,
      CASE WHEN w.org_via IS NOT NULL THEN format('LEFT JOIN public.balance_import_batches b ON b.id = t.%I', w.org_via) ELSE '' END,
      CASE WHEN w.filter_col IS NOT NULL THEN format('WHERE t.%I = %L', w.filter_col, w.filter_val) ELSE '' END);
    FOR r IN EXECUTE q USING w.hash_cols, w.fact_cols LOOP
      IF v_chain IS DISTINCT FROM r.org THEN
        v_chain := r.org;
        SELECT e.chain_seq, e.event_hash INTO v_seq, v_prev
          FROM integrity.events e WHERE e.chain_id = v_chain ORDER BY e.chain_seq DESC LIMIT 1;
        v_seq := COALESCE(v_seq, 0);
        v_prev := COALESCE(v_prev, repeat('0', 64));
      END IF;
      v_seq := v_seq + 1;
      v_hash := encode(sha256(convert_to(jsonb_build_array(v_chain, v_seq, v_prev, w.tbl, r.pk, 'B',
                  r.row_hash, NULL::text, r.facts, NULL::uuid, 'baseline', v_tx, extract(epoch FROM v_now))::text, 'UTF8')), 'hex');
      INSERT INTO integrity.events (chain_id, chain_seq, prev_hash, event_hash, tbl, pk, op, row_hash, facts, source, txid, recorded_at)
      VALUES (v_chain, v_seq, v_prev, v_hash, w.tbl, r.pk, 'B', r.row_hash, r.facts, 'baseline', v_tx, v_now);
      v_prev := v_hash;
    END LOOP;
  END LOOP;
END $$;

ANALYZE integrity.events;

COMMIT;
