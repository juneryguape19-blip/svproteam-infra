#!/usr/bin/env bash
# SVProTeam Tech Team: server-side tools. Works on our server and on a client server.
#  1. svpt-playbook: the ONLY actions the technical team may run over SSH (forced command, logged).
#     health | status | restart <n8n|n8n-worker|postgres|redis|caddy|canary> | clean logs
#     run backup | restore drill | stop canary
#  2. restore-drill.sh: restores the newest backup into a throwaway database with no network,
#     compares it with the live database, then deletes it. Weekly (Sunday 03:30) and on demand.
#  3. Installs the technical-team SSH key, locked to svpt-playbook.
#
# Our server (default):   curl ... | bash
# Client server:          curl ... | TECH_PUB="ssh-ed25519 AAAA... svpt-techteam" TECH_FROM="<our-server-ip>,100.64.0.0/10" SERVER_NAME="client-name" bash
# Re-running is safe. Nothing secret is printed.
set -euo pipefail
DIR="${COMPOSE_DIR:-/opt/svpt}"
NAME="${SERVER_NAME:-$(hostname)}"
mkdir -p /etc/svpt
[ -f "$DIR/docker-compose.yml" ] || { echo "no $DIR/docker-compose.yml - set COMPOSE_DIR"; exit 1; }
printf 'DIR=%q\nNAME=%q\n' "$DIR" "$NAME" > /etc/svpt/playbook.conf
chmod 644 /etc/svpt/playbook.conf

# ---------- 1. Playbook runner ----------
cat > /usr/local/sbin/svpt-playbook <<'EOF'
#!/usr/bin/env bash
# Allowed technical-team actions. Anything else is refused. Every call is logged.
set -uo pipefail
. /etc/svpt/playbook.conf
RAW="${SSH_ORIGINAL_COMMAND:-${1:-}}"
# n8n's SSH node prefixes "cd <dir> ...;" - keep only the text after the last ";" or "&&".
# The raw text is only compared against the list below, never executed.
CMD="${RAW##*;}"; CMD="${CMD##*&&}"
CMD="$(echo "$CMD" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
LOG=/var/log/svpt-playbook.log
echo "$(date -Is) cmd=[$CMD]" >> "$LOG"
DC="docker compose -f $DIR/docker-compose.yml"

health() {
  echo "server=$NAME"
  echo "time=$(date -Is)"
  for s in $($DC config --services 2>/dev/null); do
    st=$($DC ps -a --format '{{.State}}|{{.Health}}' "$s" 2>/dev/null | head -1)
    [ -z "$st" ] && st="missing|"
    echo "svc_${s//-/_}=${st%%|*}"
    h="${st#*|}"; [ -n "$h" ] && echo "health_${s//-/_}=$h"
  done
  if docker ps -a --format '{{.Names}}' | grep -qx svpt-canary; then
    echo "svc_canary=$(docker inspect -f '{{.State.Status}}' svpt-canary 2>/dev/null)"
  fi
  if $DC exec -T n8n wget -qO- -T 5 http://localhost:5678/healthz 2>/dev/null | grep -q ok; then echo "n8n_http=ok"; else echo "n8n_http=fail"; fi
  echo "disk_pct=$(df -P / | awk 'NR==2{gsub("%","",$5);print $5}')"
  echo "mem_pct=$(free | awk 'NR==2{printf "%d", $3*100/$2}')"
  DOM=$(grep -E '^N8N_DOMAIN=' "$DIR/.env" 2>/dev/null | cut -d= -f2)
  if [ -n "$DOM" ]; then
    END=$(echo | timeout 10 openssl s_client -servername "$DOM" -connect "$DOM:443" 2>/dev/null | openssl x509 -noout -enddate 2>/dev/null | cut -d= -f2)
    if [ -n "$END" ]; then echo "ssl_days=$(( ( $(date -d "$END" +%s) - $(date +%s) ) / 86400 ))"; else echo "ssl_days=unknown"; fi
  fi
  if [ -f "$DIR/backups/backup.log" ]; then
    L=$(grep ' ok ' "$DIR/backups/backup.log" | tail -1 | awk '{print $1" "$2}')
    if [ -n "$L" ]; then echo "backup_age_h=$(( ( $(date +%s) - $(date -d "$L" +%s) ) / 3600 ))"; else echo "backup_age_h=none"; fi
  else echo "backup_age_h=none"; fi
  if [ -f "$DIR/backups/restore-drill.log" ]; then
    L=$(tail -1 "$DIR/backups/restore-drill.log")
    echo "drill_result=$(echo "$L" | awk '{print $3}')"
    echo "drill_age_d=$(( ( $(date +%s) - $(date -d "$(echo "$L" | awk '{print $1" "$2}')" +%s) ) / 86400 ))"
  else echo "drill_result=none"; fi
}

case "$CMD" in
  "health") health ;;
  "status")
    echo "== $NAME containers"; $DC ps -a --format '{{.Service}}\t{{.Status}}'
    docker ps -a --format '{{.Names}}\t{{.Status}}' | grep -E '^svpt-canary' || true
    echo "== disk"; df -h / | tail -1
    echo "== memory"; free -m | awk 'NR==2{print $3" MB used of "$2" MB"}'
    echo "== n8n last log lines"; $DC logs --tail 15 n8n 2>&1 | tail -15 ;;
  "restart n8n"|"restart n8n-worker"|"restart postgres"|"restart redis"|"restart caddy")
    s="${CMD#restart }"; $DC restart "$s" >/dev/null 2>&1 && echo "$s restarted" || { echo "restart $s failed"; exit 1; } ;;
  "restart canary") docker restart svpt-canary >/dev/null && echo "canary restarted" ;;
  "stop canary")    docker stop svpt-canary >/dev/null && echo "canary stopped (drill)" ;;
  "clean logs")
    before=$(df -P / | awk 'NR==2{print $5}')
    journalctl --vacuum-size=200M >/dev/null 2>&1 || true
    apt-get clean >/dev/null 2>&1 || true
    docker image prune -f >/dev/null 2>&1 || true
    for f in /var/lib/docker/containers/*/*-json.log; do
      [ -f "$f" ] && [ "$(stat -c%s "$f")" -gt 209715200 ] && truncate -s 0 "$f"
    done
    if [ "$(df -P / | awk 'NR==2{gsub("%","",$5);print $5}')" -ge 90 ]; then
      find "$DIR/backups" -name 'svpt-*.tar.gz' -mtime +3 -delete 2>/dev/null || true
    fi
    echo "disk used before $before, after $(df -P / | awk 'NR==2{print $5}') (data and databases not touched)" ;;
  "run backup")
    if [ -x "$DIR/backup.sh" ]; then timeout 1200 "$DIR/backup.sh" >/dev/null 2>&1; tail -1 "$DIR/backups/backup.log"; else echo "no backup script on this server"; exit 1; fi ;;
  "restore drill")
    if [ -x "$DIR/restore-drill.sh" ]; then timeout 1500 "$DIR/restore-drill.sh"; else echo "no restore drill on this server"; exit 1; fi ;;
  *) echo "refused: not an allowed playbook [$CMD]"; exit 1 ;;
esac
EOF
chmod 755 /usr/local/sbin/svpt-playbook
touch /var/log/svpt-playbook.log; chmod 600 /var/log/svpt-playbook.log

# ---------- 2. Restore drill ----------
if [ -x "$DIR/backup.sh" ]; then
cat > "$DIR/restore-drill.sh" <<'EOF'
#!/bin/bash
# Restores the newest backup into a throwaway Postgres with NO network, compares, deletes it.
# The live database is only read (row counts), never changed.
set -uo pipefail
. /etc/svpt/playbook.conf
cd "$DIR"
LOG=backups/restore-drill.log
W=$(mktemp -d /tmp/svpt-drill.XXXX)
cleanup() { docker rm -f svpt-restoretest >/dev/null 2>&1; rm -rf "$W"; }
trap cleanup EXIT
fail() { echo "$(date '+%F %T') FAIL $*" >> "$LOG"; echo "restore drill: FAIL - $*"; exit 1; }
SRC=local; F=$(ls -1t backups/svpt-*.tar.gz 2>/dev/null | head -1)
if [ -f /root/.config/rclone/rclone.conf ]; then
  R=$(RCLONE_BIND=0.0.0.0 rclone lsf r2:svpt-n8n-backups/ --include 'svpt-*.tar.gz' 2>/dev/null | sort | tail -1)
  if [ -n "$R" ] && RCLONE_BIND=0.0.0.0 rclone copy "r2:svpt-n8n-backups/$R" "$W/" 2>/dev/null; then F="$W/$R"; SRC=r2; fi
fi
[ -n "$F" ] && [ -f "$F" ] || fail "no backup file found"
tar -xzf "$F" -C "$W" || fail "backup file could not be opened"
DUMP=$(find "$W" -name 'n8n.dump' | head -1)
[ -n "$DUMP" ] || fail "no n8n database in the backup"
EXP=$(find "$W" -path '*/wf/*.json' | wc -l)
docker run -d --name svpt-restoretest --network none -e POSTGRES_USER=n8n -e POSTGRES_PASSWORD=drill -e POSTGRES_DB=n8n postgres:16-alpine >/dev/null || fail "test database did not start"
for i in $(seq 1 40); do docker exec svpt-restoretest pg_isready -U n8n -d n8n >/dev/null 2>&1 && break; sleep 2; done
# the postgres image restarts once after its first start; wait for the real server
sleep 8; for i in $(seq 1 30); do docker exec svpt-restoretest psql -U n8n -d n8n -Atc "select 1" >/dev/null 2>&1 && break; sleep 2; done
docker exec -i svpt-restoretest pg_restore -U n8n -d n8n --no-owner --no-privileges < "$DUMP" >/dev/null 2>&1
q() { docker exec svpt-restoretest psql -U n8n -d n8n -Atc "$1" 2>/dev/null; }
p() { docker compose exec -T postgres psql -U n8n -d n8n -Atc "$1" </dev/null 2>/dev/null; }
RW=$(q "select count(*) from workflow_entity"); RC=$(q "select count(*) from credentials_entity")
LW=$(p "select count(*) from workflow_entity"); LC=$(p "select count(*) from credentials_entity")
RW=${RW:-0}; RC=${RC:-0}; LW=${LW:-0}; LC=${LC:-0}
[ "$RW" -gt 0 ] || fail "restored database has no workflows (src=$SRC)"
[ $(( RW * 100 )) -ge $(( LW * 80 )) ] || fail "restored workflows $RW, live $LW (src=$SRC)"
echo "$(date '+%F %T') OK src=$SRC file=$(basename "$F") workflows=$RW/$LW credentials=$RC/$LC exported=$EXP" >> "$LOG"
echo "restore drill: OK - from $SRC $(basename "$F"): workflows $RW (live $LW), credentials $RC (live $LC), exported workflow files $EXP"
EOF
chmod 700 "$DIR/restore-drill.sh"
echo "30 3 * * 0 root $DIR/restore-drill.sh >> $DIR/backups/cron.log 2>&1" > /etc/cron.d/svpt-restore-drill
chmod 644 /etc/cron.d/svpt-restore-drill
fi

# ---------- 3. Technical-team SSH key ----------
AK=/root/.ssh/authorized_keys
mkdir -p /root/.ssh; touch "$AK"; chmod 600 "$AK"
OPTS='no-pty,no-port-forwarding,no-agent-forwarding,no-X11-forwarding'
if [ -n "${TECH_PUB:-}" ]; then
  [ -n "${TECH_FROM:-}" ] || { echo "TECH_FROM is required with TECH_PUB"; exit 1; }
  sed -i '/svpt-techteam$/d' "$AK"
  echo "command=\"/usr/local/sbin/svpt-playbook\",from=\"$TECH_FROM\",$OPTS $TECH_PUB" >> "$AK"
  echo "technical-team key installed (allowed from: $TECH_FROM)"
elif [ -f /opt/svpt/techteam/id_ed25519.pub ]; then
  sed -i '/svpt-techteam$/d' "$AK"
  echo "command=\"/usr/local/sbin/svpt-playbook\",from=\"172.16.0.0/12\",$OPTS $(cat /opt/svpt/techteam/id_ed25519.pub)" >> "$AK"
  echo "technical-team key kept (allowed from: docker network)"
fi

echo "== health"
/usr/local/sbin/svpt-playbook health
if [ "${DRILL:-1}" = "1" ] && [ -x "$DIR/restore-drill.sh" ]; then
  echo "== restore drill (takes 1-3 minutes)"
  "$DIR/restore-drill.sh" || true
fi
echo "check: techteam-ops ok"
