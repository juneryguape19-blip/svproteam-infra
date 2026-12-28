#!/usr/bin/env bash
# SVProTeam: server hardening (our server and client servers).
#  1. Redis: vm.overcommit_memory=1 (persists in /etc/sysctl.d/99-svpt.conf).
#  2. Docker: log size limits (50 MB x 3 files per container). Docker is restarted in the background
#     at the end and the stack is recreated (about 1 minute of downtime).
#  3. Backups: every backup uploaded offsite is encrypted with age for two keys:
#       - the OWNER key: printed once to /root/.svpt-keys/OWNER-BACKUP-KEY.txt; the owner copies it
#         off the server and then deletes that file (svpt-playbook can't read it for anyone else).
#       - the SERVER key: stays on the server so the weekly restore drill can still test backups.
#     Local copies on the server stay as they are (7 days).
# Re-running is safe: existing keys are kept. Nothing secret is printed.
set -euo pipefail
DIR="${COMPOSE_DIR:-/opt/svpt}"
[ -f "$DIR/docker-compose.yml" ] || { echo "no $DIR/docker-compose.yml"; exit 1; }

# ---------- 1. Redis memory setting ----------
touch /etc/sysctl.d/99-svpt.conf
grep -q '^vm.overcommit_memory' /etc/sysctl.d/99-svpt.conf || echo 'vm.overcommit_memory = 1' >> /etc/sysctl.d/99-svpt.conf
sysctl -q -p /etc/sysctl.d/99-svpt.conf
echo "redis memory setting: vm.overcommit_memory=$(sysctl -n vm.overcommit_memory)"

# ---------- 2. Docker log limits ----------
python3 - <<'PY'
import json, os
p = "/etc/docker/daemon.json"
d = {}
if os.path.exists(p):
    try: d = json.load(open(p))
    except Exception: d = {}
d["log-driver"] = "json-file"
d.setdefault("log-opts", {})
d["log-opts"]["max-size"] = "50m"
d["log-opts"]["max-file"] = "3"
os.makedirs("/etc/docker", exist_ok=True)
json.dump(d, open(p, "w"), indent=2)
PY
echo "docker log limits: 50m x 3 (applies after the restart below)"

# ---------- 3. Encrypted backups ----------
command -v age >/dev/null || { apt-get update -qq >/dev/null && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq age >/dev/null; }
K=/root/.svpt-keys; mkdir -p "$K"; chmod 700 "$K"
[ -f "$K/server-drill.key" ] || age-keygen -o "$K/server-drill.key" 2>/dev/null
if [ ! -f "$K/owner.pub" ]; then
  age-keygen -o "$K/OWNER-BACKUP-KEY.txt" 2>/dev/null
  grep -o 'age1[0-9a-z]*' "$K/OWNER-BACKUP-KEY.txt" | head -1 > "$K/owner.pub"
  echo "owner backup key: CREATED - copy /root/.svpt-keys/OWNER-BACKUP-KEY.txt off the server, then delete it"
else
  echo "owner backup key: already created earlier"
fi
chmod 600 "$K"/*
mkdir -p /etc/svpt
{ cat "$K/owner.pub"; grep -o 'age1[0-9a-z]*' "$K/server-drill.key" | head -1; } > /etc/svpt/backup-recipients.txt
chmod 644 /etc/svpt/backup-recipients.txt
echo "backup recipients: $(grep -c age1 /etc/svpt/backup-recipients.txt) keys"

if [ -f "$DIR/backup.sh" ] && ! grep -q 'backup-recipients' "$DIR/backup.sh"; then
  cp -a "$DIR/backup.sh" "$DIR/backup.sh.bak-$(date +%Y%m%d)"
  python3 - "$DIR/backup.sh" <<'PY'
import sys
p = sys.argv[1]; s = open(p).read()
old = '  rclone copy "backups/svpt-$TS.tar.gz" r2:svpt-n8n-backups/'
new = ('  age -R /etc/svpt/backup-recipients.txt -o "backups/svpt-$TS.tar.gz.age" "backups/svpt-$TS.tar.gz"\n'
       '  rclone copy "backups/svpt-$TS.tar.gz.age" r2:svpt-n8n-backups/\n'
       '  rm -f "backups/svpt-$TS.tar.gz.age"')
assert old in s, "backup.sh layout not recognised"
s = s.replace(old, new, 1)
open(p, "w").write(s)
PY
  bash -n "$DIR/backup.sh" && echo "backup.sh: offsite copies are now encrypted"
fi

if [ -f "$DIR/restore-drill.sh" ] && ! grep -q 'server-drill.key' "$DIR/restore-drill.sh"; then
  cp -a "$DIR/restore-drill.sh" "$DIR/restore-drill.sh.bak-$(date +%Y%m%d)"
  python3 - "$DIR/restore-drill.sh" <<'PY'
import sys
p = sys.argv[1]; s = open(p).read()
s = s.replace("--include 'svpt-*.tar.gz'", "--include 'svpt-*.tar.gz.age'", 1)
marker = 'tar -xzf "$F" -C "$W"'
assert marker in s, "restore-drill.sh layout not recognised"
dec = ('case "$F" in *.age) age -d -i /root/.svpt-keys/server-drill.key -o "$W/backup.tar.gz" "$F" '
       '|| fail "backup could not be decrypted"; F="$W/backup.tar.gz" ;; esac\n')
s = s.replace(marker, dec + marker, 1)
open(p, "w").write(s)
PY
  bash -n "$DIR/restore-drill.sh" && echo "restore drill: decrypts encrypted backups"
fi

# ---------- 4. Restart Docker in the background (about 1 minute) ----------
nohup setsid bash -c "sleep 5; systemctl restart docker; sleep 15; cd '$DIR' && docker compose up -d --force-recreate; docker start svpt-canary 2>/dev/null; echo done" \
  > /var/log/svpt-docker-restart.log 2>&1 < /dev/null &
echo "docker restart: scheduled in 5 seconds (about 1 minute of downtime)"
echo "done"
