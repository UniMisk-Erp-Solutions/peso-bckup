#!/bin/bash
# Installs the integrity verifier on the PesoBackup host (Hasto). Run as root from the folder
# holding verifier.py and the unit files. Does NOT apply the database migration and does not
# enable the timers: see Documentations MD/financial-integrity-ledger.md for the order.
set -euo pipefail
STACK=kar0ro1k6jiyfxzzw7acnsza          # PesoBackup only
SYSID=7673759460013404199                # PesoBackup Postgres cluster
DB=supabase-db-$STACK

[ "$(id -u)" = 0 ] || { echo "run as root"; exit 1; }
actual=$(docker exec "$DB" psql -U supabase_admin -d postgres -Atc 'select system_identifier from pg_control_system()')
[ "$actual" = "$SYSID" ] || { echo "refusing: $DB is not the PesoBackup database"; exit 1; }

install -d -m 700 /etc/pesowise-integrity /var/lib/pesowise-integrity
install -m 755 verifier.py /usr/local/sbin/pesowise-integrity
if [ ! -f /etc/pesowise-integrity/config.json ]; then
  cat > /etc/pesowise-integrity/config.json <<EOF
{
  "db_container": "$DB",
  "state_dir": "/var/lib/pesowise-integrity",
  "key_path": "/etc/pesowise-integrity/ed25519.pem",
  "mirror_dir": "/srv/immich-data/pesowise-integrity",
  "email_config": "/etc/pesowise-backup/site-sync-alert.json",
  "notify_in_app": true,
  "missing_grace_minutes": 120,
  "new_files_per_run": 500,
  "recheck_per_full": 600,
  "files": {"mode": "api", "base_url": "http://127.0.0.1:54321", "key_container": "supabase-kong-$STACK", "key_env": "SUPABASE_SERVICE_KEY"}
}
EOF
  chmod 600 /etc/pesowise-integrity/config.json
fi
install -m 644 pesowise-integrity-*.service pesowise-integrity-*.timer /etc/systemd/system/
systemctl daemon-reload
echo "installed. Next: apply the migration, then 'pesowise-integrity init', 'pesowise-integrity files-baseline', enable the timers."
