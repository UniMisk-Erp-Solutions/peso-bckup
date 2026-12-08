#!/usr/bin/env python3
"""pesowise-integrity -- independent verifier for the financial integrity ledger.

Runs OUTSIDE the database. Holds the Ed25519 signing key and the signed checkpoint log on the
host filesystem. Recomputes hashes with its own SQL (never calls integrity.* hash functions).
It only reports: it never changes a financial record.

  init            create the key (if missing), verify everything, write the first checkpoint
  quick           ledger tail, triggers/config, money rules, new receipt files
  full            whole chain, every checkpoint, every watched row, rolling receipt re-check
  files-baseline  attest the content of every receipt that has no attestation yet
  accept-config   after a reviewed schema change: sign a checkpoint with the new configuration
  status          last run and checkpoint summary
  test-alert      send a clearly labelled test e-mail through the real alert settings

Exit code: 0 clean, 2 findings, 1 the verifier itself failed.
"""
import argparse, base64, datetime, fcntl, hashlib, json, os, smtplib, ssl, subprocess, sys, time
import urllib.error, urllib.parse, urllib.request
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor
from decimal import Decimal
from email.message import EmailMessage

from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey, Ed25519PublicKey

ZERO_ORG = "00000000-0000-0000-0000-000000000000"
FILE_TBL = "file:receipts"
APP_SOURCES = ("authenticator:", "supabase_storage_admin:", "supabase_auth_admin:")
HISTORY_TABLES = ("public.balance_ledger", "public.expense_balance_deductions")


class Fail(Exception):
    pass


def now_iso():
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def canonical(obj):
    return json.dumps(obj, sort_keys=True, separators=(",", ":")).encode()


def lit(s):
    return "'" + str(s).replace("'", "''") + "'"


def ident(s):
    return '"' + s.replace('"', '""') + '"'


# ------------------------------------------------------------------ database
class DB:
    def __init__(self, cfg):
        self.cmd = ["docker", "exec", "-i", cfg["db_container"], "psql"] + cfg.get("psql_args", []) + [
            "-U", cfg.get("db_user", "supabase_admin"), "-d", cfg.get("db_name", "postgres"),
            "-X", "-q", "-At", "-v", "ON_ERROR_STOP=1", "-f", "-"]

    def stream(self, sql):
        p = subprocess.Popen(self.cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        p.stdin.write(sql)
        p.stdin.close()
        for line in p.stdout:
            yield line.rstrip("\n")
        err = p.stderr.read()
        if p.wait():
            raise Fail("database query failed: " + err.strip()[:600])

    def run(self, sql):
        return list(self.stream(sql))


SESSION = "SET timezone='UTC';\nSET datestyle='ISO, YMD';\nSET statement_timeout=0;\n"

CONFIG_SQL = """
SELECT json_build_object(
 'watched', (SELECT json_agg(to_jsonb(w) ORDER BY w.tbl) FROM integrity.watched w),
 'triggers', (SELECT json_agg(json_build_array(n.nspname||'.'||c.relname, t.tgname, t.tgenabled, p.oid::regprocedure::text)
                    ORDER BY n.nspname, c.relname, t.tgname)
                FROM pg_trigger t JOIN pg_class c ON c.oid=t.tgrelid JOIN pg_namespace n ON n.oid=c.relnamespace
                JOIN pg_proc p ON p.oid=t.tgfoid
               WHERE NOT t.tgisinternal AND (t.tgname LIKE 'zzz_integrity%' OR n.nspname='integrity')),
 'functions', (SELECT json_agg(json_build_array(p.oid::regprocedure::text,
                    encode(sha256(convert_to(pg_get_functiondef(p.oid),'UTF8')),'hex')) ORDER BY p.oid::regprocedure::text)
                 FROM pg_proc p WHERE p.pronamespace='integrity'::regnamespace),
 'columns', (SELECT json_object_agg(w.tbl, (SELECT json_agg(a.attname ORDER BY a.attnum) FROM pg_attribute a
                    WHERE a.attrelid=to_regclass(w.tbl) AND a.attnum>0 AND NOT a.attisdropped))
               FROM integrity.watched w),
 'system', (SELECT system_identifier::text FROM pg_control_system()));
"""


def event_select(where):
    payload = ("jsonb_build_array(e.chain_id, e.chain_seq, e.prev_hash, e.tbl, e.pk, e.op, e.row_hash, e.old_row_hash, "
               "e.facts, e.actor, e.source, e.txid, extract(epoch FROM e.recorded_at))::text")
    return ("SELECT json_build_array(e.id, e.chain_id, e.chain_seq, e.prev_hash, e.event_hash, e.tbl, e.pk, e.op, e.row_hash, "
            "e.source, e.txid, e.facts::text, encode(sha256(convert_to(" + payload + ",'UTF8')),'hex')) "
            "FROM integrity.events e " + where + " ORDER BY e.chain_id, e.chain_seq;")


def row_select(w):
    pk = " || '|' || ".join("COALESCE(x.j->>%s,'')" % lit(c) for c in w["pk_cols"])
    cols = ",".join(lit(c) for c in w["hash_cols"])
    where = "WHERE t.%s = %s" % (ident(w["filter_col"]), lit(w["filter_val"])) if w["filter_col"] else ""
    table = ".".join(ident(p) for p in w["tbl"].split("."))
    return ("SELECT json_build_array(%s, %s, encode(sha256(convert_to((SELECT jsonb_object_agg(c, x.j->c) "
            "FROM unnest(ARRAY[%s]) c)::text,'UTF8')),'hex')) FROM (SELECT to_jsonb(t) AS j FROM %s t %s) x;"
            % (lit(w["tbl"]), pk, cols, table, where))


# ------------------------------------------------------------------ keys and checkpoints
class Store:
    def __init__(self, cfg):
        self.dir = cfg["state_dir"]
        self.mirror = cfg.get("mirror_dir")
        self.key_path = cfg["key_path"]
        self.append_only = cfg.get("append_only", True)
        os.makedirs(self.dir, mode=0o700, exist_ok=True)
        self.cp_path = os.path.join(self.dir, "checkpoints.jsonl")
        self.state_path = os.path.join(self.dir, "state.json")
        self.findings_path = os.path.join(self.dir, "findings.jsonl")
        try:
            self.state = json.load(open(self.state_path))
        except FileNotFoundError:
            self.state = {"reported": [], "file_checked": {}, "runs": {}}

    def save_state(self):
        tmp = self.state_path + ".tmp"
        with open(tmp, "w") as f:
            json.dump(self.state, f)
        os.replace(tmp, self.state_path)

    def private_key(self):
        with open(self.key_path, "rb") as f:
            return serialization.load_pem_private_key(f.read(), password=None)

    def public_path(self):
        return self.key_path + ".pub"

    def keygen(self):
        if os.path.exists(self.key_path):
            return False
        os.makedirs(os.path.dirname(self.key_path), mode=0o700, exist_ok=True)
        key = Ed25519PrivateKey.generate()
        fd = os.open(self.key_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, "wb") as f:
            f.write(key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                                      serialization.NoEncryption()))
        with open(self.public_path(), "wb") as f:
            f.write(key.public_key().public_bytes(serialization.Encoding.PEM,
                                                  serialization.PublicFormat.SubjectPublicKeyInfo))
        return True

    def load_checkpoints(self):
        """Returns (checkpoints, problems). Verifies every signature and the link to the previous line."""
        if not os.path.exists(self.cp_path):
            return [], []
        with open(self.public_path(), "rb") as f:
            pub = serialization.load_pem_public_key(f.read())
        cps, problems, prev = [], [], ""
        with open(self.cp_path, "rb") as f:
            lines = f.read().splitlines()
        for n, line in enumerate(lines, 1):
            try:
                rec = json.loads(line)
                pub.verify(base64.b64decode(rec["sig"]), canonical(rec["body"]))
                if rec["body"]["prev"] != prev:
                    problems.append("checkpoint %d does not follow the one before it" % n)
                cps.append(rec["body"])
            except Exception:
                problems.append("checkpoint %d has an invalid signature or is unreadable" % n)
            prev = hashlib.sha256(line).hexdigest()
        # the mirror copy must be a prefix of, or equal to, the primary log
        if self.mirror:
            m = os.path.join(self.mirror, "checkpoints.jsonl")
            if os.path.exists(m):
                with open(m, "rb") as f:
                    mirrored = f.read().splitlines()
                if len(mirrored) > len(lines) or lines[:len(mirrored)] != mirrored:
                    problems.append("checkpoint log differs from its mirror copy (truncated or rewritten)")
        return cps, problems

    def write_checkpoint(self, body):
        prev = ""
        if os.path.exists(self.cp_path):
            with open(self.cp_path, "rb") as f:
                lines = f.read().splitlines()
            prev = hashlib.sha256(lines[-1]).hexdigest() if lines else ""
        body["prev"] = prev
        sig = base64.b64encode(self.private_key().sign(canonical(body))).decode()
        line = json.dumps({"body": body, "sig": sig}, sort_keys=True, separators=(",", ":")) + "\n"
        new = not os.path.exists(self.cp_path)
        with open(self.cp_path, "a") as f:
            f.write(line)
            f.flush()
            os.fsync(f.fileno())
        if new and self.append_only:
            if subprocess.run(["chattr", "+a", self.cp_path], capture_output=True).returncode:
                print("warning: could not set the append-only attribute on the checkpoint log", file=sys.stderr)
        if self.mirror:
            try:
                os.makedirs(self.mirror, exist_ok=True)
                with open(os.path.join(self.mirror, "checkpoints.jsonl"), "a") as f:
                    f.write(line)
            except OSError as e:
                print("warning: checkpoint mirror not written: %s" % e, file=sys.stderr)


# ------------------------------------------------------------------ receipt files
class Files:
    def __init__(self, cfg):
        self.cfg = cfg.get("files") or {"mode": "off"}
        self.key = None

    @property
    def enabled(self):
        return self.cfg["mode"] != "off"

    def sha(self, name):
        """(sha256, size) of the stored object, or ('missing', 0). Raises Fail when it cannot tell."""
        h, size = hashlib.sha256(), 0
        if self.cfg["mode"] == "dir":
            try:
                with open(os.path.join(self.cfg["path"], name), "rb") as f:
                    for b in iter(lambda: f.read(1 << 20), b""):
                        h.update(b)
                        size += len(b)
            except FileNotFoundError:
                return "missing", 0
            return h.hexdigest(), size
        if self.key is None:
            env = subprocess.run(["docker", "inspect", self.cfg["key_container"], "--format",
                                  "{{range .Config.Env}}{{println .}}{{end}}"], capture_output=True, text=True).stdout
            env = dict(l.split("=", 1) for l in env.splitlines() if "=" in l)
            self.key = env.get(self.cfg.get("key_env", "SUPABASE_SERVICE_KEY"))
            if not self.key:
                raise Fail("storage service key not found in the container environment")
        url = self.cfg["base_url"].rstrip("/") + "/storage/v1/object/receipts/" + urllib.parse.quote(name)
        req = urllib.request.Request(url, headers={"Authorization": "Bearer " + self.key, "apikey": self.key})
        try:
            with urllib.request.urlopen(req, timeout=120) as r:
                for b in iter(lambda: r.read(1 << 20), b""):
                    h.update(b)
                    size += len(b)
        except urllib.error.HTTPError as e:
            body = e.read(500).decode(errors="replace").lower()
            if e.code == 404 or "not_found" in body or "not found" in body or "nosuchkey" in body:
                return "missing", 0
            raise Fail("storage download failed with HTTP %d" % e.code)
        except (urllib.error.URLError, TimeoutError) as e:
            raise Fail("storage download failed: %s" % e)
        return h.hexdigest(), size


# ------------------------------------------------------------------ verification
class Run:
    def __init__(self, cfg):
        self.cfg = cfg
        self.db = DB(cfg)
        self.store = Store(cfg)
        self.files = Files(cfg)
        self.findings = []

    def find(self, severity, kind, detail, org=None, tbl=None, pk=None, mark=""):
        self.findings.append({"severity": severity, "kind": kind, "org": org or ZERO_ORG, "tbl": tbl,
                              "pk": pk, "detail": detail, "mark": mark})

    def config(self):
        return json.loads("".join(self.db.run(SESSION + CONFIG_SQL)))

    @staticmethod
    def config_digest(c):
        return hashlib.sha256(canonical({k: c[k] for k in ("watched", "triggers", "functions")})).hexdigest()

    def check_config(self, c, cp):
        have = {(t[0], t[1]): t[2] for t in c["triggers"] or []}
        for w in c["watched"]:
            for name in ("zzz_integrity_capture", "zzz_integrity_truncate"):
                if have.get((w["tbl"], name)) != "A":
                    self.find("critical", "capture_disabled", "capture trigger missing or not ENABLE ALWAYS",
                              tbl=w["tbl"], pk=name)
            new = set(c["columns"].get(w["tbl"]) or []) - set(w["hash_cols"])
            known = set(cp.get("uncovered", {}).get(w["tbl"], [])) if cp else None
            if known is not None and new - known:
                self.find("warning", "columns_not_covered", "new columns are not covered by the row hash: "
                          + ", ".join(sorted(new - known)), tbl=w["tbl"], pk=",".join(sorted(new - known)))
        for tbl, name in (("integrity.events", "events_append_only"), ("integrity.events", "events_no_truncate"),
                          ("integrity.pending", "pending_seal")):
            if have.get((tbl, name)) != "A":
                self.find("critical", "append_only_disabled", "ledger protection trigger missing or disabled",
                          tbl=tbl, pk=name)
        if cp:
            if cp["system"] != c["system"]:
                self.find("critical", "database_replaced", "the database cluster is not the one that was baselined")
            if cp["config"] != self.config_digest(c):
                self.find("critical", "integrity_config_changed",
                          "watched tables, triggers or ledger functions differ from the signed configuration",
                          mark=self.config_digest(c))

    def money_rules(self, new_events):
        by_tx = defaultdict(list)
        for ev in new_events:
            by_tx[ev["txid"]].append(ev)
        for evs in by_tx.values():
            explain_after, explain_amount = set(), set()
            for e in evs:
                f = (e["facts"] or {}).get("n") or {}
                if e["op"] != "I":
                    continue
                if e["tbl"] == "public.balance_ledger" and f.get("balance_after") is not None:
                    explain_after.add((f["user_id"], Decimal(f["balance_after"])))
                elif e["tbl"] == "public.expense_balance_deductions" and f.get("balance_after") is not None:
                    explain_after.add((f["employee_user_id"], Decimal(f["balance_after"])))
                elif e["tbl"] == "public.cash_transfer_history" and f.get("amount") is not None:
                    for who in (f.get("transferrer_id"), f.get("recipient_id")):
                        explain_amount.add((who, abs(Decimal(f["amount"]))))
            for e in evs:
                tbl, op, src = e["tbl"], e["op"], e["source"]
                if op not in "IUDT" or tbl == FILE_TBL:
                    continue
                replica = src.startswith("replica:")
                where = dict(org=e["chain"], tbl=tbl, pk=e["pk"], mark=str(e["id"]))
                if (replica and op != "I") or (not replica and not src.startswith(APP_SOURCES)):
                    self.find("high", "direct_database_write",
                              "%s made outside the application (%s)" % ({"I": "insert", "U": "change", "D": "delete",
                                                                          "T": "truncate"}[op], src), **where)
                facts = e["facts"] or {}
                o, n = facts.get("o") or {}, facts.get("n") or {}
                if op in "UD" and tbl in HISTORY_TABLES:
                    self.find("critical", "financial_history_rewritten", "a historical money record was changed or removed",
                              **where)
                if op == "U" and tbl == "public.expenses" and o.get("status") == "approved" \
                        and Decimal(o.get("total_amount") or 0) != Decimal(n.get("total_amount") or 0):
                    self.find("high", "approved_amount_changed", "the amount of an approved expense changed", **where)
                if tbl == "public.profiles" and not replica and op in "IU":
                    before = Decimal(o.get("balance") or 0)
                    after = Decimal(n.get("balance") or 0)
                    who = n.get("user_id")
                    if before != after and (who, after) not in explain_after \
                            and (who, abs(after - before)) not in explain_amount:
                        self.find("high", "unexplained_balance_change",
                                  "a balance changed with no matching money record in the same transaction", **where)

    def verify(self, full):
        cps, problems = self.store.load_checkpoints()
        for p in problems:
            self.find("critical", "checkpoint_log_tampered", p, mark=p)
        cp = cps[-1] if cps else None
        c = self.config()
        self.check_config(c, cp)
        watched = {w["tbl"]: w for w in c["watched"]}

        # (chain, seq) -> hash that a signed checkpoint says must exist
        must = {}
        for body in (cps if full else cps[-1:]):
            for chain, (seq, h) in body["heads"].items():
                if must.get((chain, seq), h) != h:
                    self.find("critical", "checkpoint_conflict", "two checkpoints disagree about the same event",
                              org=chain, mark="%s:%d" % (chain, seq))
                must[(chain, seq)] = h
        heads = {k: tuple(v) for k, v in cp["heads"].items()} if cp else {}

        where = ""
        if not full and heads:
            values = ",".join("(%s::uuid,%d::bigint)" % (lit(k), v[0]) for k, v in heads.items())
            where = ("LEFT JOIN (VALUES %s) h(c,s) ON h.c = e.chain_id WHERE e.chain_seq >= COALESCE(h.s, 1)" % values)

        sql = [SESSION, "\\set FETCH_COUNT 5000", "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY;",
               "SELECT '#P', count(*) FROM integrity.pending;", "SELECT '#E';", event_select(where)]
        if full:
            sql.append("SELECT '#R';")
            sql += [row_select(w) for w in c["watched"]]
        sql.append("COMMIT;")

        section, tails, latest, new_events, seen_must = None, {}, {}, [], set()
        broken, seen_rows, counts = False, set(), {"events": 0, "rows": 0}
        truncated = set()
        for line in self.db.stream("\n".join(sql) + "\n"):
            if line.startswith("#P"):
                if int(line.split("|")[1]):
                    self.find("high", "pending_not_sealed", "captured changes exist that were never added to the chain")
                continue
            if line in ("#E", "#R"):
                section = line
                continue
            a = json.loads(line)
            if section == "#E":
                eid, chain, seq, prev, h, tbl, pk, op, row_hash, source, txid, facts, recomputed = a
                counts["events"] += 1
                tail = tails.get(chain)
                if tail is None:
                    head = heads.get(chain)
                    # full: every chain starts at 1. quick: it starts at the checkpointed head.
                    start_ok = (seq == head[0] and h == head[1]) if (head and not full) else (seq == 1 and prev == "0" * 64)
                else:
                    start_ok = seq == tail[0] + 1 and prev == tail[1]
                if not start_ok or recomputed != h:
                    broken = True
                    self.find("critical", "chain_broken", "ledger entry %d was altered, removed or inserted" % seq,
                              org=chain, tbl=tbl, pk=pk, mark="%s:%d:%s" % (chain, seq, h))
                tails[chain] = (seq, h)
                if (chain, seq) in must:
                    seen_must.add((chain, seq))
                    if must[(chain, seq)] != h:
                        broken = True
                        self.find("critical", "checkpoint_mismatch",
                                  "ledger history differs from a signed checkpoint (rewritten or recalculated)",
                                  org=chain, tbl=tbl, pk=pk, mark="%s:%d:%s" % (chain, seq, h))
                if full:
                    if op == "T":
                        truncated.add(tbl)
                    key = (tbl, pk)
                    if key not in latest or latest[key][0] < eid:
                        latest[key] = (eid, op, row_hash, chain, facts if tbl == FILE_TBL else None)
                head = heads.get(chain)
                if cp and (head is None or seq > head[0]):
                    new_events.append({"id": eid, "chain": chain, "tbl": tbl, "pk": pk, "op": op, "source": source,
                                       "txid": txid, "facts": json.loads(facts, parse_float=Decimal) if facts else None})
            elif section == "#R":
                tbl, pk, h = a
                counts["rows"] += 1
                seen_rows.add((tbl, pk))
                rec = latest.get((tbl, pk))
                if rec is None or rec[1] == "D":
                    self.find("high", "unrecorded_row", "a row exists that the ledger never recorded",
                              tbl=tbl, pk=pk, mark=h)
                elif rec[2] != h:
                    self.find("critical", "row_modified_outside_ledger",
                              "a row differs from its last recorded state", org=rec[3], tbl=tbl, pk=pk, mark=h)

        for key in set(must) - seen_must:
            broken = True
            self.find("critical", "ledger_truncated", "a checkpointed ledger entry no longer exists (deleted or rolled back)",
                      org=key[0], mark="%s:%d" % key)
        if full:
            for (tbl, pk), (_, op, h, chain, _f) in latest.items():
                if tbl in watched and op not in "DT" and (tbl, pk) not in seen_rows:
                    self.find("critical", "row_deleted_outside_ledger",
                              "a recorded row is gone and no deletion was recorded", org=chain, tbl=tbl, pk=pk, mark=h)
            for tbl in truncated:
                self.find("critical", "table_truncated", "a financial table was truncated", tbl=tbl, pk="*")

        self.money_rules(new_events)
        return c, cp, cps, tails, heads, latest, broken, counts

    # ---------------------------------------------------------- receipts
    def objects(self):
        sql = ("SELECT json_build_array(o.id, o.name, o.version, a.sha, a.version) FROM storage.objects o LEFT JOIN LATERAL ("
               "SELECT e.row_hash AS sha, e.facts->>'version' AS version FROM integrity.events e "
               "WHERE e.tbl='file:receipts' AND e.pk=o.id::text ORDER BY e.id DESC LIMIT 1) a ON true "
               "WHERE o.bucket_id='receipts' ORDER BY o.created_at;")
        return [json.loads(l) for l in self.db.run(sql)]

    def hash_many(self, items):
        def one(it):
            try:
                return it, self.files.sha(it[1])
            except Fail as e:
                return it, ("error", str(e))
        with ThreadPoolExecutor(max_workers=self.cfg.get("file_workers", 4)) as ex:
            yield from ex.map(one, items)

    def check_files(self, new_limit, recheck, baseline=False):
        if not self.files.enabled:
            return {"attested": 0, "rechecked": 0}
        objs = self.objects()
        new = [o for o in objs if o[3] is None or o[4] != o[2]][:new_limit]
        checked = self.store.state["file_checked"]
        done = [o for o in objs if o[3] is not None and o[4] == o[2] and o[3] != "missing"]
        done.sort(key=lambda o: checked.get(o[0], ""))
        errors, attested, batch = 0, 0, []
        missing_since = self.store.state.setdefault("missing_since", {})

        def flush():
            if batch:
                self.db.run("BEGIN;\n" + "".join(batch) + "COMMIT;\n")
                batch.clear()

        for (oid, name, version, prev_sha, prev_ver), (sha, size) in self.hash_many(new):
            if sha == "error":
                errors += 1
                continue
            if sha == "missing" and not baseline:
                # an import copies rows before files, and a move renames the object: wait before calling it lost
                first = missing_since.setdefault(oid, time.time())
                if time.time() - first < self.cfg.get("missing_grace_minutes", 120) * 60:
                    continue
            missing_since.pop(oid, None)
            if prev_sha and prev_sha != sha:
                self.find("warning", "receipt_replaced", "a receipt file was replaced with different content",
                          tbl=FILE_TBL, pk=oid, mark=sha)
            elif sha == "missing" and not baseline:
                self.find("critical", "receipt_missing", "a newly recorded receipt has no file behind it",
                          tbl=FILE_TBL, pk=oid, mark=version or "")
            batch.append("SELECT integrity.attest_file(%s, %s, %s, %d);\n"
                         % (lit(oid), lit(version or ""), lit(sha), size))
            attested += 1
            checked[oid] = now_iso()
            if len(batch) >= 200:
                flush()
                self.store.save_state()
                if baseline:
                    print("attested %d / %d" % (attested, len(new)), flush=True)
        flush()
        rechecked = 0
        for (oid, name, version, prev_sha, _), (sha, size) in self.hash_many(done[:recheck]):
            if sha == "error":
                errors += 1
                continue
            rechecked += 1
            checked[oid] = now_iso()
            if sha != prev_sha and not self.db.run("SELECT 1 FROM storage.objects WHERE id=%s AND name=%s AND version IS NOT DISTINCT FROM %s;\n"
                                                    %(lit(oid), lit(name), "NULL" if version is None else lit(version))):
                continue  # renamed, replaced or removed while we were reading it; the next run sees the new state
            if sha == "missing":
                self.find("critical", "receipt_missing", "a receipt file has disappeared from storage",
                          tbl=FILE_TBL, pk=oid, mark="gone")
            elif sha != prev_sha:
                self.find("critical", "receipt_content_altered", "a receipt file's content no longer matches its fingerprint",
                          tbl=FILE_TBL, pk=oid, mark=sha)
        if errors:
            self.find("warning", "receipt_check_failed", "%d receipt files could not be read" % errors,
                      tbl=FILE_TBL, pk="*", mark=datetime.date.today().isoformat())
        return {"attested": attested, "rechecked": rechecked, "errors": errors}

    # ---------------------------------------------------------- reporting
    def report(self):
        """Persist and alert on findings not reported before. Returns the new ones."""
        reported = set(self.store.state["reported"])
        new = []
        for f in self.findings:
            f["fp"] = hashlib.sha256("|".join(str(f[k]) for k in ("kind", "tbl", "pk", "mark")).encode()).hexdigest()
            if f["fp"] not in reported:
                reported.add(f["fp"])
                new.append(f)
        backlog = self.store.state.get("unsent", [])
        if not new:
            if backlog and self.email(backlog):  # an alert that failed to send is retried until it goes out
                self.store.state.pop("unsent")
            return new
        with open(self.store.findings_path, "a") as out:
            for f in new:
                out.write(json.dumps(dict(f, at=now_iso())) + "\n")
        groups = defaultdict(list)
        for f in new:
            groups[(f["severity"], f["kind"], f["org"], f["tbl"])].append(f)
        summary = []
        for (sev, kind, org, tbl), fs in sorted(groups.items(), key=str):
            detail = fs[0]["detail"] + (" (%d records; first: %s)" % (len(fs), fs[0]["pk"]) if len(fs) > 1 else "")
            summary.append("[%s] %s %s %s: %s" % (sev, kind, tbl or "-", fs[0]["pk"] or "", detail))
            try:
                self.db.run("SELECT integrity.raise_alert(%s,%s,%s,%s,%s,%s,%s,%s);\n" % (
                    lit(fs[0]["fp"]), lit(sev), lit(kind), lit(org), lit(tbl or ""), lit(fs[0]["pk"] or ""), lit(detail),
                    "true" if self.cfg.get("notify_in_app", True) else "false"))
            except Fail as e:
                summary.append("could not record the alert in the database: %s" % e)
        if self.email(backlog + summary):
            self.store.state.pop("unsent", None)
        else:
            self.store.state["unsent"] = (backlog + summary)[-200:]
        self.store.state["reported"] = sorted(reported)
        return new

    def email(self, lines, test=False):
        """True when sent, or when no e-mail is configured. False means: try again later."""
        path = self.cfg.get("email_config")
        if not path:
            return True
        try:
            m = json.load(open(path))
            msg = EmailMessage()
            msg["Subject"] = ("TEST ONLY - PesoBackup integrity alert delivery check" if test
                              else "PesoBackup financial integrity alert (%d)" % len(lines))
            msg["From"], msg["To"] = m["from"], m["to"] if isinstance(m["to"], str) else ", ".join(m["to"])
            msg.set_content(("This is a delivery test. No problem was found and nothing was changed.\n\n" if test else
                             "The integrity verifier found unexpected changes. Nothing was altered automatically.\n\n")
                            + "\n".join(lines[:50]) + ("\n... and more" if len(lines) > 50 else "")
                            + "\n\nSee findings.jsonl on the server.")
            # same file format as the site-sync alert: api_key, from, to (Resend SMTP by default)
            password = m.get("api_key") or m.get("password")
            with smtplib.SMTP(m.get("host", "smtp.resend.com"), int(m.get("port", 587)), timeout=30) as s:
                if m.get("starttls", True):
                    s.starttls(context=ssl.create_default_context())
                if password:
                    s.login(m.get("user", "resend"), password)
                s.send_message(msg)
            return True
        except Exception as e:  # alerting must never hide the findings
            print("warning: alert email not sent: %s" % e, file=sys.stderr)
            return False

    # ---------------------------------------------------------- commands
    def checkpoint(self, kind, c, cp, tails, heads, counts):
        merged = {k: list(v) for k, v in heads.items()}
        for chain, v in tails.items():
            merged[chain] = list(v)
        if cp and kind == "auto" and merged == cp["heads"]:
            return False
        uncovered = {w["tbl"]: sorted(set(c["columns"].get(w["tbl"]) or []) - set(w["hash_cols"])) for w in c["watched"]}
        # An unreviewed configuration change must stay visible, so it is never signed over automatically.
        digest = cp["config"] if cp and kind == "auto" else self.config_digest(c)
        self.store.write_checkpoint({"v": 1, "kind": kind, "at": now_iso(), "system": c["system"], "config": digest,
                                     "uncovered": cp["uncovered"] if cp and kind == "auto" else uncovered,
                                     "heads": merged, "events": sum(v[0] for v in merged.values())})
        return True

    def execute(self, cmd):
        t0 = time.time()
        if cmd == "init":
            self.store.keygen()
            if self.store.load_checkpoints()[0]:
                raise Fail("already initialised: a checkpoint log exists")
        elif not self.store.load_checkpoints()[0]:
            raise Fail("not initialised (no readable checkpoint). Run 'init' once; if it was initialised before, "
                       "the checkpoint log has been removed or damaged")

        files = {}
        if cmd in ("quick", "full"):
            files = self.check_files(self.cfg.get("new_files_per_run", 500),
                                     self.cfg.get("recheck_per_full", 1000) if cmd == "full" else 0)
        elif cmd == "files-baseline":
            files = self.check_files(10 ** 9, 0, baseline=True)

        full = cmd in ("init", "full", "accept-config")
        c, cp, cps, tails, heads, latest, broken, counts = self.verify(full)
        new = self.report()
        wrote = False
        if not broken:
            kind = {"init": "baseline", "accept-config": "accept-config"}.get(cmd, "auto")
            if cmd == "init" and any(f["severity"] == "critical" for f in self.findings):
                raise Fail("baseline refused: critical findings -> " + "; ".join(
                    sorted({f["kind"] for f in self.findings if f["severity"] == "critical"})))
            wrote = self.checkpoint(kind, c, cp, tails, heads, counts)
        result = {"cmd": cmd, "at": now_iso(), "seconds": round(time.time() - t0, 1), "events_checked": counts["events"],
                  "rows_checked": counts["rows"], "findings": len(self.findings), "new_findings": len(new),
                  "kinds": sorted({f["kind"] for f in self.findings}), "checkpoint_written": wrote, "files": files}
        self.store.state["runs"][cmd] = result
        self.store.save_state()
        print(json.dumps(result))
        return 2 if self.findings else 0


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--config", default="/etc/pesowise-integrity/config.json")
    ap.add_argument("command", choices=["init", "quick", "full", "files-baseline", "accept-config", "status",
                                        "test-alert"])
    args = ap.parse_args()
    cfg = json.load(open(args.config))
    run = Run(cfg)
    if args.command == "status":
        cps, problems = run.store.load_checkpoints()
        print(json.dumps({"checkpoints": len(cps), "problems": problems, "last": cps[-1]["at"] if cps else None,
                          "events": cps[-1]["events"] if cps else 0, "runs": run.store.state["runs"]}, indent=1))
        return 2 if problems else 0
    if args.command == "test-alert":
        sent = bool(cfg.get("email_config")) and run.email(["[test] sent at %s" % now_iso()], test=True)
        print(json.dumps({"cmd": "test-alert", "at": now_iso(), "accepted_by_mail_server": sent}))
        return 0 if sent else 1
    lock = open(os.path.join(run.store.dir, "lock"), "w")
    wait = args.command != "quick"
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | (0 if wait else fcntl.LOCK_NB))
    except OSError:
        print(json.dumps({"cmd": args.command, "skipped": "another run is in progress"}))
        return 0
    try:
        return run.execute(args.command)
    except Fail as e:
        print("verifier failed: %s" % e, file=sys.stderr)
        run.find("critical", "verifier_failed", "the integrity verifier could not complete: %s" % str(e)[:200],
                 mark=datetime.date.today().isoformat())
        run.report()
        run.store.save_state()
        return 1


if __name__ == "__main__":
    sys.exit(main())
