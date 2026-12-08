#!/usr/bin/env python3
"""End-to-end tests for the financial integrity ledger. DESTRUCTIVE: only for a throwaway Postgres container.

  e2e.py <phase> --migration M.sql --rollback R.sql --verifier verifier.py
phases: setup | functional | tamper | concurrency | restore | perf | rollback | all

The container (default pw-integrity-test) must hold a restored copy of the PesoBackup database in "pw_verify".
The script refuses to run against a container that has a network.
"""
import argparse, hashlib, json, os, shutil, socket, subprocess, sys, threading, time

A = None
RESULTS = []
WORK = "/var/lib/pesowise-integrity-test"


def sh(*cmd, inp=None, check=True):
    r = subprocess.run(list(cmd), input=inp, capture_output=True, text=True)
    if check and r.returncode:
        raise RuntimeError("%s failed: %s" % (cmd[:4], r.stderr.strip()[:800]))
    return r


def psql(db, sql, check=True):
    return sh("docker", "exec", "-i", A.container, "psql", "-h", "127.0.0.1", "-U", "supabase_admin", "-d", db,
              "-X", "-q", "-At", "-v", "ON_ERROR_STOP=1", "-f", "-", inp=sql, check=check)


def q(db, sql):
    return psql(db, sql).stdout.strip()


def err(db, sql):
    r = psql(db, sql, check=False)
    return r.stderr.strip() if r.returncode else ""


def clone(src, dst):
    q("postgres", "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname IN ('%s','%s') AND pid<>pg_backend_pid();" % (src, dst))
    q("postgres", "DROP DATABASE IF EXISTS %s;" % dst)
    for attempt in range(30):
        r = psql("postgres", "CREATE DATABASE %s TEMPLATE %s;" % (dst, src), check=False)
        if not r.returncode:
            break
        if "being accessed" not in r.stderr or attempt == 29:
            raise RuntimeError(r.stderr.strip())
        time.sleep(1)  # a terminated session takes a moment to leave
        psql("postgres", "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname=%s AND pid<>pg_backend_pid();" % src)
    # database-level settings are not copied by a template
    q("postgres", "ALTER DATABASE %s SET search_path TO \"$user\", public, extensions;" % dst)


def apply_file(db, path):
    return psql(db, open(path).read())


def check(name, ok, evidence=""):
    RESULTS.append({"test": name, "pass": bool(ok), "evidence": str(evidence)[:300]})
    print("%s  %-62s %s" % ("PASS" if ok else "FAIL", name, str(evidence)[:160]), flush=True)


def as_user(uid, body, role="authenticated"):
    """Run SQL exactly as the API does: login role authenticator, SET ROLE, JWT claims."""
    claims = json.dumps({"sub": uid, "role": role} if uid else {"role": role})
    return ("SET SESSION AUTHORIZATION authenticator;\nSET ROLE %s;\n"
            "SELECT set_config('request.jwt.claims', '%s', false) \\g /dev/null\n"
            "SELECT set_config('request.jwt.claim.sub', '%s', false) \\g /dev/null\n"
            "SELECT set_config('request.jwt.claim.role', '%s', false) \\g /dev/null\n%s\n"
            % (role, claims, uid or "", role, body))


# ------------------------------------------------------------------ verifier
class Verifier:
    def __init__(self, name, db, state_from=None, **extra):
        self.dir = os.path.join(WORK, name)
        shutil.rmtree(self.dir, ignore_errors=True)
        if state_from:
            shutil.copytree(state_from.dir, self.dir)
        else:
            os.makedirs(self.dir)
        cfg = {"db_container": A.container, "db_name": db, "psql_args": ["-h", "127.0.0.1"], "state_dir": self.dir + "/state",
               "key_path": self.dir + "/key/ed25519.pem", "mirror_dir": self.dir + "/mirror", "append_only": False,
               "notify_in_app": True, "files": {"mode": "off"}}
        cfg.update(extra)
        self.cfg = self.dir + "/config.json"
        json.dump(cfg, open(self.cfg, "w"))
        self.state = self.dir + "/state"

    def run(self, cmd):
        r = sh(sys.executable, A.verifier, "--config", self.cfg, cmd, check=False)
        try:
            out = json.loads(r.stdout.strip().splitlines()[-1])
        except Exception:
            out = {"kinds": [], "error": (r.stdout + r.stderr)[-600:]}
        out["rc"] = r.returncode
        out["stderr"] = r.stderr[-600:]
        return out

    def findings(self):
        p = self.state + "/findings.jsonl"
        return [json.loads(l) for l in open(p)] if os.path.exists(p) else []


# ------------------------------------------------------------------ fixtures picked from the restored copy (ids only)
def fixtures(db):
    org = q(db, """SELECT e.organization_id FROM expenses e WHERE e.status='submitted' AND e.deleted_at IS NULL
        AND EXISTS (SELECT 1 FROM organization_memberships m WHERE m.organization_id=e.organization_id AND m.role='admin' AND m.is_active)
        GROUP BY 1 ORDER BY count(*) DESC, 1 LIMIT 1;""")
    admin = q(db, "SELECT user_id FROM organization_memberships WHERE organization_id='%s' AND role='admin' AND is_active ORDER BY user_id LIMIT 1;" % org)
    other = q(db, """SELECT m.organization_id||' '||m.user_id FROM organization_memberships m WHERE m.role='admin' AND m.is_active
        AND m.organization_id<>'%s' AND NOT EXISTS (SELECT 1 FROM organization_memberships x WHERE x.user_id=m.user_id AND x.organization_id='%s')
        ORDER BY 1 LIMIT 1;""" % (org, org)).split()
    emps = q(db, """SELECT p.user_id||' '||COALESCE(btrim(p.employee_id::text),'') FROM profiles p
        JOIN organization_memberships m ON m.user_id=p.user_id AND m.organization_id=p.organization_id AND m.is_active AND m.role='employee'
        WHERE p.organization_id='%s' AND p.employee_id ~ '^[A-Za-z0-9]+$'
          AND (SELECT count(*) FROM profiles z WHERE z.organization_id=p.organization_id AND btrim(z.employee_id::text)=btrim(p.employee_id::text))=1
        ORDER BY p.user_id LIMIT 12;""" % org).split("\n")
    emps = [e.split(" ") for e in emps]
    cashier = q(db, "SELECT user_id FROM organization_memberships WHERE organization_id='%s' AND role='cashier' AND is_active ORDER BY user_id LIMIT 1;" % org)
    expenses = q(db, """SELECT e.id FROM expenses e JOIN profiles p ON p.user_id=e.user_id AND p.organization_id=e.organization_id
        WHERE e.organization_id='%s' AND e.status='submitted' AND e.deleted_at IS NULL AND e.total_amount>0
          AND NOT EXISTS (SELECT 1 FROM expense_balance_deductions d WHERE d.expense_id=e.id) ORDER BY e.id LIMIT 60;""" % org).split("\n")
    return {"org": org, "admin": admin, "other_org": other[0], "other_admin": other[1], "emps": emps, "cashier": cashier,
            "expenses": expenses}


def flows(db, fx):
    """The application's own money paths. Returns {step: outcome} so two databases can be compared."""
    out = {}
    org, admin, emps = fx["org"], fx["admin"], fx["emps"]

    def step(name, sql):
        r = psql(db, sql, check=False)
        if r.returncode:
            msg = [l for l in r.stderr.splitlines() if "ERROR" in l]
            out[name] = "error: " + (msg[0].split("ERROR:", 1)[1].strip() if msg else r.stderr[:100])
        else:
            out[name] = "ok"

    for i, x in enumerate(fx["expenses"][:25]):
        step("approve_%02d" % i, as_user(admin, "SELECT review_approve_expense_v2('%s','e2e') \\g /dev/null" % x))
    e1, e2, e3 = emps[0][0], emps[1][0], emps[2][0]
    step("add_funds", as_user(admin, "SELECT balance_add_funds_v1('%s', 1234.50, 'cash', NULL, 'e2e', 'e2e-add-1') \\g /dev/null" % e1))
    step("add_funds_replay", as_user(admin, "SELECT balance_add_funds_v1('%s', 1234.50, 'cash', NULL, 'e2e', 'e2e-add-1') \\g /dev/null" % e1))
    step("adjust", as_user(admin, "SELECT balance_adjust_v1('%s', 500, 'e2e adjustment') \\g /dev/null" % e2))
    step("offer_propose", as_user(admin, "SELECT propose_balance_transfer_offer_v2('%s','%s', 77, 'cash', NULL, 'e2e') \\g /dev/null" % (org, e3)))
    oid = q(db, "SELECT id FROM balance_transfer_offers WHERE recipient_id='%s' AND status='pending' ORDER BY created_at DESC LIMIT 1;" % e3)
    if oid:
        step("offer_accept", as_user(e3, "SELECT accept_balance_transfer_offer_v2('%s') \\g /dev/null" % oid))
    if fx["cashier"]:
        step("cashier_fund", as_user(admin, "SELECT balance_add_funds_v1('%s', 300, 'cash', NULL, 'e2e', 'e2e-add-2') \\g /dev/null" % fx["cashier"]))
        step("cashier_return", as_user(fx["cashier"], "SELECT cashier_return_money_to_admin_v2('%s', 25, 'e2e') \\g /dev/null" % admin))
    step("employee_return_request", as_user(e1, "INSERT INTO money_return_requests (requester_id, cashier_id, amount, status, organization_id) VALUES ('%s','%s',10,'pending','%s');" % (e1, fx["cashier"] or admin, org)))
    rid = q(db, "SELECT id FROM money_return_requests WHERE requester_id='%s' AND status='pending' ORDER BY created_at DESC LIMIT 1;" % e1)
    if rid:
        step("employee_return_approve", as_user(fx["cashier"] or admin, "SELECT approve_money_return_request_v2('%s') \\g /dev/null" % rid))
    new = "11111111-2222-4333-8444-555555555555"
    step("draft_create", as_user(e1, "INSERT INTO expenses (id,user_id,title,destination,trip_start,trip_end,status,total_amount,organization_id,category) VALUES ('%s','%s','e2e draft','x',current_date,current_date,'draft',100,'%s','other');" % (new, e1, org)))
    step("draft_edit", as_user(admin, "UPDATE expenses SET total_amount=150 WHERE id='%s';" % new))
    step("line_item", as_user(admin, "INSERT INTO expense_line_items (expense_id,date,category,amount,organization_id) VALUES ('%s',current_date,'other',150,'%s');" % (new, org)))
    step("attachment", as_user(e1, "INSERT INTO attachments (expense_id,file_url,filename,content_type,uploaded_by,organization_id) VALUES ('%s','e2e/file.jpg','file.jpg','image/jpeg','%s','%s');" % (new, e1, org)))
    step("draft_delete", as_user(e1, "DELETE FROM expenses WHERE id='%s';" % new))
    # Tally -> PesoWise payment import, through the same function the edge function calls
    job = "99999999-0000-4000-8000-000000000001"
    voucher = {"guid": "e2e-guid-1", "number": "P-1", "type": "Payment", "date": time.strftime("%Y-%m-%d"), "narration": "e2e",
               "entries": [{"ledger": "E2E-%s" % emps[3][1], "amount": -321.25}, {"ledger": "Cash", "parent": "Cash-in-Hand", "amount": 321.25}]}
    step("tally_job", as_user(None, "INSERT INTO pwt_inbound_jobs (id,organization_id,tally_company,voucher_type,status,created_by) VALUES ('%s','%s','E2E Co','Payment','processing','%s');\n"
                              "INSERT INTO pwt_inbound_vouchers (job_id,seq,payload) VALUES ('%s',1,'%s');" % (job, org, admin, job, json.dumps(voucher)), role="service_role"))
    step("tally_import", as_user(None, "SELECT _pwt_inbound_process_v1('%s') \\g /dev/null" % job, role="service_role"))
    step("tally_registry", as_user(None, "INSERT INTO pwt_registry (organization_id,tally_company,source_id,state,amount,job_id,voucher_number,voucher_date,content_hash,serial) VALUES ('%s','E2E Co','e2e-src','posted',10,'%s','V-1',current_date,'h',1);" % (org, job), role="service_role"))
    # authorisation that must keep failing exactly as before
    step("employee_cannot_set_own_balance", as_user(e1, "UPDATE profiles SET balance=999999 WHERE user_id='%s';" % e1))
    step("employee_cannot_approve", as_user(e1, "SELECT review_approve_expense_v2('%s','x') \\g /dev/null" % fx["expenses"][30]))
    step("other_org_admin_cannot_approve", as_user(fx["other_admin"], "SELECT review_approve_expense_v2('%s','x') \\g /dev/null" % fx["expenses"][31]))
    step("other_org_admin_cannot_add_funds", as_user(fx["other_admin"], "SELECT balance_add_funds_v1('%s', 5, 'cash', NULL, 'x', 'e2e-x') \\g /dev/null" % e1))
    return out


def money_state(db):
    return q(db, """SELECT concat_ws('|',
      (SELECT sum(balance) FROM profiles), (SELECT md5(string_agg(user_id::text||':'||COALESCE(balance,0)::text, ',' ORDER BY id)) FROM profiles),
      (SELECT count(*)||':'||sum(total_amount) FROM expenses), (SELECT md5(string_agg(id::text||status::text||total_amount::text, ',' ORDER BY id)) FROM expenses),
      (SELECT count(*)||':'||sum(amount_delta) FROM balance_ledger), (SELECT count(*)||':'||sum(expense_amount) FROM expense_balance_deductions),
      (SELECT count(*)||':'||sum(amount) FROM cash_transfer_history), (SELECT count(*) FROM pwt_inbound_payments WHERE state='imported'));""")


def table_digest(db):
    parts = ["(SELECT md5(COALESCE(string_agg(md5(t::text), '' ORDER BY md5(t::text)),'')) FROM %s t)" % t for t in
             ("expenses", "profiles", "balance_ledger", "expense_balance_deductions", "cash_transfer_history", "attachments")]
    return q(db, "SELECT concat_ws('|', %s);" % ", ".join(parts))


# ------------------------------------------------------------------ phases
def phase_setup():
    shutil.rmtree(WORK, ignore_errors=True)
    os.makedirs(WORK)
    clone("pw_verify", "t_before")
    clone("pw_verify", "t_base")
    t0 = time.time()
    apply_file("t_base", A.migration)
    secs = time.time() - t0
    n = q("t_base", "SELECT count(*) FROM integrity.events;")
    size = q("t_base", "SELECT pg_size_pretty(pg_total_relation_size('integrity.events'));")
    check("migration applies and baselines existing records", int(n) > 0, "%s events, %s, %.0f s" % (n, size, secs))
    check("migration changes no financial row", table_digest("t_before") == table_digest("t_base"))
    check("second apply is refused", "already installed" in err("t_base", open(A.migration).read()))
    v = Verifier("base", "t_base")
    r = v.run("init")
    check("verified baseline: init signs a checkpoint with no findings", r["rc"] == 0 and r.get("checkpoint_written"),
          "rows=%s events=%s %ss %s" % (r.get("rows_checked"), r.get("events_checked"), r.get("seconds"), r.get("kinds")))
    check("signing key is private to its owner", oct(os.stat(v.dir + "/key/ed25519.pem").st_mode)[-3:] == "600")


def phase_functional():
    fx = fixtures("pw_verify")
    clone("t_base", "t_after")
    before = flows("t_before", fx)
    after = flows("t_after", fx)
    diff = {k: (before.get(k), after.get(k)) for k in set(before) | set(after) if before.get(k) != after.get(k)}
    ok = sum(1 for s in after.values() if s == "ok")
    check("every app flow behaves the same before and after", not diff,
          "%d steps, %d ok, %d refused" % (len(after), ok, len(after) - ok) if not diff else diff)
    print(json.dumps({k: v for k, v in after.items() if v != "ok"}, indent=1))
    check("approvals, credits, transfers, returns and Tally import all succeeded",
          all(after.get(k) == "ok" for k in after if k.startswith(("approve_", "add_funds", "adjust", "offer_", "employee_return", "draft", "line_item", "attachment", "tally_"))),
          "%s imported from Tally" % q("t_after", "SELECT count(*) FROM pwt_inbound_payments WHERE voucher_guid='e2e-guid-1' AND state='imported';"))
    check("balances, expenses and money history are identical", money_state("t_before") == money_state("t_after"))
    v = Verifier("after", "t_after", state_from=Verifier_ref("base"))
    r = v.run("quick")
    check("no false alarm after legitimate activity (quick)", r["rc"] == 0, [r.get("kinds"), r["stderr"], [f["tbl"] + " " + f["detail"] for f in v.findings()][:4]])
    r = v.run("full")
    check("no false alarm after legitimate activity (full)", r["rc"] == 0, "rows=%s events=%s %ss %s" % (r.get("rows_checked"), r.get("events_checked"), r.get("seconds"), r.get("kinds")))
    # atomicity
    n = q("t_after", "SELECT count(*) FROM integrity.events;")
    psql("t_after", "BEGIN; UPDATE expenses SET title=title||'x' WHERE id='%s'; ROLLBACK;" % fx["expenses"][40])
    psql("t_after", "BEGIN; SAVEPOINT s; UPDATE expenses SET title=title||'y' WHERE id='%s'; ROLLBACK TO s; COMMIT;" % fx["expenses"][41])
    check("a rolled-back change leaves no ledger entry", q("t_after", "SELECT count(*) FROM integrity.events;") == n and q("t_after", "SELECT count(*) FROM integrity.pending;") == "0")
    check("each ledger entry sits in its own organization's chain",
          q("t_after", "SELECT count(*) FROM integrity.events v JOIN expenses e ON v.tbl='public.expenses' AND v.pk=e.id::text WHERE v.chain_id<>e.organization_id;") == "0")
    for role in ("anon", "authenticated", "service_role"):
        e = err("t_after", "SET ROLE %s; SELECT count(*) FROM integrity.events;" % role)
        check("%s cannot read the ledger" % role, "permission denied" in e)
    e = err("t_after", "SET ROLE service_role; SELECT integrity.attest_file('x','y','z',1);")
    check("API roles cannot write attestations or alerts", "permission denied" in e)


class Verifier_ref:
    def __init__(self, name):
        self.dir = os.path.join(WORK, name)


def phase_tamper():
    fx = fixtures("pw_verify")
    # a signed clean state after normal activity: every scenario starts from this
    clone("t_base", "t_clean")
    flows("t_clean", fx)
    v0 = Verifier("clean", "t_clean", state_from=Verifier_ref("base"))
    r = v0.run("full")
    check("clean starting state for tamper scenarios", r["rc"] == 0, r.get("kinds"))
    org = fx["org"]
    approved = q("t_clean", "SELECT d.expense_id FROM expense_balance_deductions d JOIN expenses e ON e.id=d.expense_id WHERE e.organization_id='%s' AND e.status='approved' ORDER BY d.created_at DESC LIMIT 1;" % org)
    emp = fx["emps"][0][0]
    OFF = "ALTER TABLE %s DISABLE TRIGGER zzz_integrity_capture;"
    ON = "ALTER TABLE %s ENABLE ALWAYS TRIGGER zzz_integrity_capture;"

    def bypass(table, sql):
        return OFF % table + sql + ON % table

    rehash = """
ALTER TABLE integrity.events DISABLE TRIGGER events_append_only;
UPDATE expenses SET total_amount = total_amount + 1000 WHERE id='%(x)s';
DELETE FROM integrity.events WHERE false;
DO $$
DECLARE r record; prev text; first boolean := true; c uuid;
BEGIN
  SET LOCAL timezone='UTC';
  -- attacker rewrites history so the new amount looks original, then re-chains everything after it
  SELECT chain_id INTO c FROM integrity.events WHERE tbl='public.expenses' AND pk='%(x)s' ORDER BY id DESC LIMIT 1;
  UPDATE integrity.events SET row_hash = (SELECT integrity.digest_text(integrity.pick(to_jsonb(e), w.hash_cols)::text)
      FROM expenses e, integrity.watched w WHERE e.id='%(x)s' AND w.tbl='public.expenses')
   WHERE tbl='public.expenses' AND pk='%(x)s';
  FOR r IN SELECT * FROM integrity.events WHERE chain_id=c AND chain_seq >= (SELECT min(chain_seq) FROM integrity.events WHERE tbl='public.expenses' AND pk='%(x)s') ORDER BY chain_seq LOOP
    IF first THEN prev := r.prev_hash; first := false; END IF;
    UPDATE integrity.events SET prev_hash = prev,
      event_hash = integrity.digest_text(jsonb_build_array(r.chain_id, r.chain_seq, prev, r.tbl, r.pk, r.op, r.row_hash, r.old_row_hash, r.facts, r.actor, r.source, r.txid, extract(epoch FROM r.recorded_at))::text)
     WHERE id = r.id RETURNING event_hash INTO prev;
  END LOOP;
END $$;
ALTER TABLE integrity.events ENABLE ALWAYS TRIGGER events_append_only;
""" % {"x": approved}
    rehash = rehash.replace("UPDATE expenses SET total_amount", OFF % "expenses" + "UPDATE expenses SET total_amount").replace(
        "DELETE FROM integrity.events WHERE false;", ON % "expenses")

    # (name, attack SQL, finding kinds that must all appear, command)
    scenarios = [
        ("direct SQL change of an approved amount", "UPDATE expenses SET total_amount=total_amount+500 WHERE id='%s';" % approved, ["direct_database_write", "approved_amount_changed"], "quick"),
        ("direct SQL balance manipulation", "UPDATE profiles SET balance=balance+100000 WHERE user_id='%s';" % emp, ["direct_database_write", "unexplained_balance_change"], "quick"),
        ("balance edited through the API by an admin, no money record", as_user(fx["admin"], "UPDATE profiles SET balance=balance+4321 WHERE user_id='%s';" % emp), ["unexplained_balance_change"], "quick"),
        ("edit with capture bypassed, then re-enabled", bypass("expenses", "UPDATE expenses SET total_amount=1 WHERE id='%s';" % approved), ["row_modified_outside_ledger"], "full"),
        ("balance edit with capture bypassed", bypass("profiles", "UPDATE profiles SET balance=balance+1 WHERE user_id='%s';" % emp), ["row_modified_outside_ledger"], "full"),
        ("deleted transaction, capture on", "DELETE FROM expense_balance_deductions WHERE expense_id='%s';" % approved, ["direct_database_write", "financial_history_rewritten"], "quick"),
        ("deleted transaction, capture bypassed", bypass("expense_balance_deductions", "DELETE FROM expense_balance_deductions WHERE expense_id='%s';" % approved), ["row_deleted_outside_ledger"], "full"),
        ("forged money record, capture bypassed", bypass("balance_ledger", "INSERT INTO balance_ledger (organization_id,user_id,amount_delta,balance_before,balance_after,entry_type,source_type,effective_at,actor_user_id) VALUES ('%s','%s',5000,0,5000,'balance_credit','admin_credit_v3',now(),'%s');" % (org, emp, fx["admin"])), ["unrecorded_row"], "full"),
        ("ledger entry altered", "ALTER TABLE integrity.events DISABLE TRIGGER events_append_only; UPDATE integrity.events SET facts='{}' WHERE tbl='public.expenses' AND pk='%s'; ALTER TABLE integrity.events ENABLE ALWAYS TRIGGER events_append_only;" % approved, ["chain_broken"], "full"),
        ("row changed AND all later hashes recalculated", rehash, ["checkpoint_mismatch"], "full"),
        ("newest ledger entries removed (rollback of history)", "ALTER TABLE integrity.events DISABLE TRIGGER events_append_only; DELETE FROM integrity.events e WHERE chain_id='%s' AND chain_seq > (SELECT max(chain_seq)-5 FROM integrity.events WHERE chain_id='%s'); ALTER TABLE integrity.events ENABLE ALWAYS TRIGGER events_append_only;" % (org, org), ["ledger_truncated"], "quick"),
        ("capture trigger left disabled", OFF % "expenses", ["capture_disabled"], "quick"),
        ("capture function replaced with a no-op", "CREATE OR REPLACE FUNCTION integrity.capture() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RETURN NULL; END $$;", ["integrity_config_changed"], "quick"),
        ("financial table truncated", "TRUNCATE money_return_requests;", ["table_truncated", "direct_database_write"], "full"),
        ("role escalation written directly", "UPDATE organization_memberships SET role='admin' WHERE user_id='%s' AND organization_id='%s';" % (emp, org), ["direct_database_write"], "quick"),
        ("replica-mode UPDATE (disguised as an import)", "SET session_replication_role=replica; UPDATE expenses SET total_amount=total_amount+9 WHERE id='%s';" % approved, ["direct_database_write"], "quick"),
    ]
    for i, (name, sql, kinds, cmd) in enumerate(scenarios):
        db = "t_atk"
        clone("t_clean", db)
        v = Verifier("atk%02d" % i, db, state_from=v0)
        e = err(db, sql)
        if e:
            check("detects: " + name, False, "attack SQL failed: " + e)
            continue
        before = table_digest(db)
        r = v.run(cmd)
        missing = [k for k in kinds if k not in r.get("kinds", [])]
        check("detects: " + name, r["rc"] == 2 and not missing, "%s found %s" % (cmd, r.get("kinds")) + (" MISSING %s %s" % (missing, r["stderr"]) if missing else ""))
        check("  verifier changed no financial record", table_digest(db) == before)

    # import simulation: the 48-hour site sync inserts with session_replication_role=replica
    clone("t_clean", "t_atk")
    v = Verifier("sync", "t_atk", state_from=v0)
    n = int(q("t_atk", "SELECT count(*) FROM integrity.events;"))
    psql("t_atk", "SET session_replication_role=replica; INSERT INTO expenses (id,user_id,title,destination,trip_start,trip_end,status,total_amount,organization_id,category) VALUES (gen_random_uuid(),'%s','synced','x',current_date,current_date,'draft',5,'%s','other') ON CONFLICT DO NOTHING;" % (emp, org))
    r = v.run("full")
    check("site-sync style insert is recorded and raises no alarm", r["rc"] == 0 and int(q("t_atk", "SELECT count(*) FROM integrity.events;")) == n + 1, r.get("kinds"))

    # alerts: reach only the affected organisation's admins, once; email delivered
    clone("t_clean", "t_atk")
    port, mails, srv = smtp_sink()
    mailcfg = os.path.join(WORK, "mail.json")
    json.dump({"host": "127.0.0.1", "port": port, "starttls": False, "from": "verifier@test.invalid", "to": "ops@test.invalid"}, open(mailcfg, "w"))
    v = Verifier("alerts", "t_atk", state_from=v0, email_config=mailcfg)
    psql("t_atk", "UPDATE profiles SET balance=balance+100 WHERE user_id='%s';" % emp)
    v.run("quick")
    got = q("t_atk", "SELECT count(*), count(*) FILTER (WHERE organization_id<>'%s'), count(*) FILTER (WHERE NOT EXISTS (SELECT 1 FROM organization_memberships m WHERE m.user_id=n.user_id AND m.organization_id=n.organization_id AND m.role='admin')) FROM notifications n WHERE type='integrity_alert';" % org).split("|")
    check("in-app alert reaches only the affected organisation's admins", int(got[0]) > 0 and got[1] == "0" and got[2] == "0", "notifications=%s other-org=%s non-admin=%s" % tuple(got))
    check("alert message carries no amounts or names", q("t_atk", "SELECT bool_and(message !~ '[0-9]{3,}\\.[0-9]') FROM notifications WHERE type='integrity_alert';") == "t")
    time.sleep(1)
    check("alert email is sent", len(mails) == 1 and "integrity" in mails[0].lower(), "%d message(s) at local test mail sink" % len(mails))
    v.run("full")
    again = q("t_atk", "SELECT count(*) FROM notifications WHERE type='integrity_alert';")
    check("the same finding is not alerted twice", again == got[0] and len(mails) == 1)
    srv.close()

    # append-only
    clone("t_clean", "t_atk")
    for label, sql in (("UPDATE", "UPDATE integrity.events SET pk='x';"), ("DELETE", "DELETE FROM integrity.events;"), ("TRUNCATE", "TRUNCATE integrity.events;")):
        check("ledger refuses %s even for the superuser" % label, "append-only" in err("t_atk", sql))
    check("ledger refuses writes from the postgres role", "permission denied" in err("t_atk", "SET ROLE postgres; DELETE FROM integrity.events;"))

    # checkpoint log tampering
    for label, mutate in (("edited", lambda b: b.replace(b'"events":', b'"events":1', 1)), ("truncated", lambda b: b"".join(b.splitlines(True)[:1]))):
        v = Verifier("cp" + label, "t_clean", state_from=v0)
        p = v.state + "/checkpoints.jsonl"
        data = open(p, "rb").read()
        open(p, "wb").write(mutate(data))
        r = v.run("quick")
        check("detects: checkpoint log %s" % label, "checkpoint_log_tampered" in r.get("kinds", []), r.get("kinds"))
    v = Verifier("cpgone", "t_clean", state_from=v0)
    os.remove(v.state + "/checkpoints.jsonl")
    r = v.run("quick")
    check("a removed checkpoint log is an error, not a fresh start", r["rc"] == 1, r["stderr"][:120])
    receipts(v0, fx)


def receipts(v0, fx):
    clone("t_clean", "t_atk")
    store = os.path.join(WORK, "files")
    shutil.rmtree(store, ignore_errors=True)
    v = Verifier("files", "t_atk", state_from=v0, files={"mode": "dir", "path": store}, recheck_per_full=100)
    r = v.run("files-baseline")
    check("receipt baseline records every stored object", r["files"].get("attested", 0) > 0 and r["rc"] == 0, "%s attested (this copy holds no file bytes, recorded as pre-existing missing) %s" % (r["files"].get("attested"), r.get("kinds")))
    names = ["e2e/a.jpg", "e2e/b.jpg", "e2e/c.jpg"]
    os.makedirs(store + "/e2e")
    for n in names:
        open(store + "/" + n, "wb").write(os.urandom(2048))
        q("t_atk", as_user(None, "RESET ROLE; RESET SESSION AUTHORIZATION; SET SESSION AUTHORIZATION supabase_storage_admin; INSERT INTO storage.objects (bucket_id,name,version,metadata) VALUES ('receipts','%s','v1','{\"size\":2048}');" % n, role="service_role"))
    r = v.run("quick")
    check("new receipts are fingerprinted within one quick run", r["files"].get("attested") == 3 and r["rc"] == 0, [r["files"], r.get("kinds")])
    open(store + "/e2e/a.jpg", "r+b").write(b"TAMPERED")
    os.remove(store + "/e2e/b.jpg")
    r = v.run("full")
    check("detects: receipt bytes altered in storage", "receipt_content_altered" in r.get("kinds", []), r.get("kinds"))
    check("detects: receipt file removed from storage", "receipt_missing" in r.get("kinds", []), r.get("kinds"))
    open(store + "/e2e/c.jpg", "wb").write(os.urandom(100))
    q("t_atk", "SET SESSION AUTHORIZATION supabase_storage_admin; UPDATE storage.objects SET version='v2' WHERE name='e2e/c.jpg';")
    r = v.run("quick")
    check("detects: receipt replaced through the storage service", "receipt_replaced" in r.get("kinds", []), r.get("kinds"))


    clone("t_clean", "t_atk")
    v = Verifier("grace", "t_atk", state_from=v0, files={"mode": "dir", "path": store}, new_files_per_run=10 ** 6)
    v.run("files-baseline")
    q("t_atk", "SET SESSION AUTHORIZATION supabase_storage_admin; INSERT INTO storage.objects (bucket_id,name,version) VALUES ('receipts','e2e/late.jpg','v1');")
    r = v.run("quick")
    check("a file still being copied is not reported lost", r["rc"] == 0, r.get("kinds"))
    c = json.load(open(v.cfg))
    c["missing_grace_minutes"] = 0
    json.dump(c, open(v.cfg, "w"))
    r = v.run("quick")
    check("a file still missing after the grace period is reported", "receipt_missing" in r.get("kinds", []), r.get("kinds"))


def smtp_sink():
    srv = socket.socket()
    srv.bind(("127.0.0.1", 0))
    srv.listen(5)
    mails = []

    def serve():
        while True:
            try:
                c, _ = srv.accept()
            except OSError:
                return
            f = c.makefile("rwb")

            def say(s):
                f.write(s.encode() + b"\r\n")
                f.flush()
            say("220 sink")
            while True:
                line = f.readline()
                if not line:
                    break
                cmd = line[:4].upper()
                if cmd == b"DATA":
                    say("354 go")
                    body = []
                    for l in iter(f.readline, b".\r\n"):
                        body.append(l.decode(errors="replace"))
                    mails.append("".join(body))
                    say("250 ok")
                elif cmd == b"QUIT":
                    say("221 bye")
                    break
                else:
                    say("250 ok")
            c.close()
    threading.Thread(target=serve, daemon=True).start()
    return srv.getsockname()[1], mails, srv


def pgbench(db, script, clients, seconds=None, transactions=None):
    sh("docker", "exec", "-i", A.container, "sh", "-c", "cat > /tmp/bench.sql", inp=script)
    cmd = ["docker", "exec", A.container, "pgbench", "-h", "127.0.0.1", "-U", "supabase_admin", "-n", "-c", str(clients),
           "-j", str(min(clients, 4)), "-f", "/tmp/bench.sql"]
    cmd += ["-T", str(seconds)] if seconds else ["-t", str(transactions)]
    r = sh(*cmd, db, check=False)
    out = {"rc": r.returncode, "stderr": r.stderr[-400:]}
    for l in r.stdout.splitlines():
        if l.startswith("latency average"):
            out["latency_ms"] = float(l.split("=")[1].split()[0])
        if l.startswith("tps ="):
            out["tps"] = float(l.split("=")[1].split()[0])
        if l.startswith("number of transactions actually processed"):
            out["done"] = l.split(":")[1].strip()
        if l.startswith("number of failed"):
            out["failed"] = l.split(":")[1].strip()
    return out


def bench_scripts(fx):
    emps = [e[0] for e in fx["emps"][:8]]
    arr = "ARRAY[%s]::uuid[]" % ",".join("'%s'" % e for e in emps)
    head = as_user(fx["admin"], "")
    funds = "\\set i random(1,8)\n" + head.replace("\\g /dev/null", ";") + \
            "SELECT balance_add_funds_v1((%s)[:i], 1.00, 'cash', NULL, 'bench', gen_random_uuid()::text);\nRESET ROLE;\nRESET SESSION AUTHORIZATION;\n" % arr
    draft = ("\\set i random(1,8)\n"
             "BEGIN;\nINSERT INTO expenses (id,user_id,title,destination,trip_start,trip_end,status,total_amount,organization_id,category) "
             "VALUES (gen_random_uuid(),(%s)[:i],'bench','x',current_date,current_date,'draft',10,'%s','other');\nCOMMIT;\n" % (arr, fx["org"]))
    return funds, draft


def phase_concurrency():
    fx = fixtures("pw_verify")
    clone("t_base", "t_conc")
    funds, draft = bench_scripts(fx)
    emps = ",".join("'%s'" % e[0] for e in fx["emps"][:8])
    start = float(q("t_conc", "SELECT sum(balance) FROM profiles WHERE user_id IN (%s) AND organization_id='%s';" % (emps, fx["org"])))
    n0 = int(q("t_conc", "SELECT count(*) FROM balance_ledger;"))
    r = pgbench("t_conc", funds, 20, transactions=100)
    check("2000 concurrent credits from 20 clients, no failures", r["rc"] == 0 and r.get("failed", "0").startswith("0"), "%s, %s tps %s" % (r.get("done"), round(r.get("tps", 0)), r["stderr"] if r["rc"] else ""))
    end = float(q("t_conc", "SELECT sum(balance) FROM profiles WHERE user_id IN (%s) AND organization_id='%s';" % (emps, fx["org"])))
    rows = int(q("t_conc", "SELECT count(*) FROM balance_ledger;")) - n0
    check("balances equal the sum of the concurrent credits", rows == 2000 and abs(end - start - 2000) < 0.001, "ledger rows +%d, balances +%.2f" % (rows, end - start))
    r = pgbench("t_conc", draft, 20, transactions=100)
    check("2000 concurrent inserts, no failures", r["rc"] == 0, r.get("done"))
    # mixed multi-row transactions touching two organizations' chains and shared rows
    two = q("t_conc", "SELECT id FROM expenses WHERE organization_id='%s' ORDER BY id LIMIT 1;" % fx["other_org"])
    mix = ("\\set i random(1,40)\nBEGIN;\nUPDATE expenses SET title=title WHERE false;\n"
           "UPDATE expenses SET admin_comment=gen_random_uuid()::text WHERE id=(ARRAY[%s]::uuid[])[:i];\n"
           "UPDATE expenses SET admin_comment=gen_random_uuid()::text WHERE id='%s';\nCOMMIT;\n"
           % (",".join("'%s'" % x for x in fx["expenses"][:40]), two or fx["expenses"][45]))
    r = pgbench("t_conc", mix, 16, transactions=60)
    check("960 overlapping multi-organization transactions, no deadlock", r["rc"] == 0 and r.get("failed", "0").startswith("0"), [r.get("done"), r["stderr"] if r["rc"] else ""])
    check("no unsealed entries and no gaps in any chain",
          q("t_conc", "SELECT (SELECT count(*) FROM integrity.pending)::text||'|'||(SELECT count(*) FROM (SELECT chain_seq - lag(chain_seq,1,0::bigint) OVER (PARTITION BY chain_id ORDER BY chain_seq) d, prev_hash, lag(event_hash,1,repeat('0',64)) OVER (PARTITION BY chain_id ORDER BY chain_seq) p FROM integrity.events) x WHERE d<>1 OR prev_hash<>p);") == "0|0")
    v = Verifier("conc", "t_conc", state_from=Verifier_ref("base"))
    r = v.run("full")
    bad = [k for k in r.get("kinds", []) if k not in ("direct_database_write",)]
    check("full verification clean after the load", not bad, "%s (bench drafts are written by psql, so direct_database_write is expected)" % r.get("kinds"))


def phase_restore():
    fx = fixtures("pw_verify")
    sh("docker", "exec", A.container, "sh", "-c", "pg_dump -h 127.0.0.1 -U supabase_admin -d t_clean -Fc -f /tmp/restore.dump")
    q("postgres", "DROP DATABASE IF EXISTS t_restored;")
    q("postgres", "CREATE DATABASE t_restored;")
    r = sh("docker", "exec", A.container, "pg_restore", "-h", "127.0.0.1", "-U", "supabase_admin", "-d", "t_restored", "/tmp/restore.dump", check=False)
    same = money_state("t_clean") == money_state("t_restored")
    check("a backup taken with the ledger restores with identical money data", same, "%d pg_restore error lines" % r.stderr.count("error:"))
    v = Verifier("restored", "t_restored", state_from=Verifier_ref("clean"))
    r = v.run("full")
    check("restored database verifies against the signed checkpoints", r["rc"] == 0, "events=%s rows=%s %s" % (r.get("events_checked"), r.get("rows_checked"), r.get("kinds")))
    check("capture still works after restore",
          int(q("t_restored", "SELECT count(*) FROM integrity.events;")) + 1 ==
          int(q("t_restored", "UPDATE expenses SET title=title||'.' WHERE id='%s'; SELECT count(*) FROM integrity.events;" % fx["expenses"][50])))
    # restoring an OLDER backup must be noticed
    clone("t_base", "t_old")
    v = Verifier("old", "t_old", state_from=Verifier_ref("clean"))
    r = v.run("quick")
    check("detects: database rolled back to an older backup", "ledger_truncated" in r.get("kinds", []), r.get("kinds"))


def phase_perf():
    fx = fixtures("pw_verify")
    funds, draft = bench_scripts(fx)
    table = {}
    for label, db in (("without", "pw_verify"), ("with", "t_base")):
        for name, script in (("add funds RPC", funds), ("expense insert", draft)):
            for clients in (1, 10):
                runs = []
                for _ in range(3):
                    clone(db, "t_perf")
                    runs.append(pgbench("t_perf", script, clients, seconds=10))
                runs.sort(key=lambda r: r.get("latency_ms", 1e9))
                table[(name, clients, label)] = runs[1]
        clone(db, "t_perf")
        ids = ",".join("'%s'" % x for x in fx["expenses"][:60])
        ms = []
        for _ in range(5):
            t = psql("t_perf", "\\timing on\nUPDATE expenses SET admin_comment=gen_random_uuid()::text WHERE id IN (SELECT id FROM expenses ORDER BY id LIMIT 2000);").stdout
            ms.append(float(t.split("Time:")[1].split()[0]))
        table[("2000-row bulk update", 1, label)] = {"latency_ms": sorted(ms)[2]}
    print("\n%-24s %7s %14s %14s" % ("operation (median)", "clients", "without ms", "with ms"))
    for name, clients, label in list(table):
        if label == "without":
            a, b = table[(name, clients, "without")], table[(name, clients, "with")]
            print("%-24s %7d %14.2f %14.2f" % (name, clients, a["latency_ms"], b["latency_ms"]))
            RESULTS.append({"perf": name, "clients": clients, "without_ms": a["latency_ms"], "with_ms": b["latency_ms"],
                            "without_tps": a.get("tps"), "with_tps": b.get("tps")})


def phase_rollback():
    fx = fixtures("pw_verify")
    clone("t_clean", "t_roll")
    digest = table_digest("t_roll")
    apply_file("t_roll", A.rollback)
    check("rollback removes every capture trigger", q("t_roll", "SELECT count(*) FROM pg_trigger WHERE tgname LIKE 'zzz_integrity%';") == "0")
    check("rollback keeps the ledger as evidence", q("t_roll", "SELECT count(*) FROM pg_namespace WHERE nspname LIKE 'integrity_retired_%';") == "1")
    check("rollback changes no financial row", table_digest("t_roll") == digest)
    psql("t_roll", as_user(fx["admin"], "SELECT balance_add_funds_v1('%s', 3, 'cash', NULL, 'x', 'after-rollback') \\g /dev/null" % fx["emps"][0][0]))
    check("money functions work after rollback", True)
    apply_file("t_roll", A.migration)
    check("migration can be re-applied after a rollback", int(q("t_roll", "SELECT count(*) FROM integrity.events;")) > 0)


def main():
    global A
    ap = argparse.ArgumentParser()
    ap.add_argument("phase")
    ap.add_argument("--container", default="pw-integrity-test")
    ap.add_argument("--migration", required=True)
    ap.add_argument("--rollback", required=True)
    ap.add_argument("--verifier", required=True)
    A = ap.parse_args()
    net = sh("docker", "inspect", A.container, "--format", "{{.HostConfig.NetworkMode}}").stdout.strip()
    if net != "none":
        raise SystemExit("refusing: %s is not an isolated throwaway container (network %s)" % (A.container, net))
    phases = ["setup", "functional", "tamper", "concurrency", "restore", "perf", "rollback"] if A.phase == "all" else A.phase.split(",")
    for p in phases:
        print("\n===== %s" % p, flush=True)
        globals()["phase_" + p]()
    tests = [r for r in RESULTS if "test" in r]
    print("\n%d tests, %d passed, %d failed" % (len(tests), sum(r["pass"] for r in tests), sum(not r["pass"] for r in tests)))
    os.makedirs(WORK, exist_ok=True)
    with open(os.path.join(WORK, "results-%s.json" % A.phase.replace(",", "-")), "w") as f:
        json.dump(RESULTS, f, indent=1)
    return 1 if any(not r["pass"] for r in tests) else 0


if __name__ == "__main__":
    sys.exit(main())
