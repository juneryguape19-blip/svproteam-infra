#!/bin/bash
# Installs the 6-hourly backup: Postgres dump + n8n workflow/credential export (credentials stay encrypted).
# Keeps 7 days on the server; uploads to Cloudflare R2 once /opt/svpt/set-r2.sh has been run.
set -euo pipefail
D=/opt/svpt
# current rclone (Ubuntu's older build gets 501 errors from R2)
if ! rclone version 2>/dev/null | head -1 | grep -qE 'v1\.(6[5-9]|[7-9][0-9])'; then
  apt-get remove -yq rclone >/dev/null 2>&1 || true
  curl -fsSL https://rclone.org/install.sh | bash >/dev/null 2>&1 || true
fi
rclone version | head -1

cat > $D/backup.sh <<'EOF'
#!/bin/bash
set -euo pipefail
cd /opt/svpt
export RCLONE_BIND=0.0.0.0  # IPv4 only: R2 key is limited to this server's IPv4
TS=$(date +%Y%m%d-%H%M)
OUT=backups/$TS
mkdir -p "$OUT"
for DB in $(docker compose exec -T postgres psql -U n8n -d n8n -Atc "SELECT datname FROM pg_database WHERE NOT datistemplate AND datname<>'postgres'" </dev/null); do
  docker compose exec -T postgres pg_dump -U n8n -d "$DB" -Fc > "$OUT/$DB.dump" </dev/null
done
docker compose exec -T n8n sh -c 'rm -rf /tmp/bk && mkdir -p /tmp/bk/wf /tmp/bk/cred && n8n export:workflow --all --separate --output=/tmp/bk/wf >/dev/null && n8n export:credentials --all --separate --output=/tmp/bk/cred >/dev/null; true' </dev/null
docker compose cp n8n:/tmp/bk "$OUT/export" >/dev/null
tar -czf "backups/svpt-$TS.tar.gz" -C backups "$TS" && rm -rf "$OUT"
find backups -name 'svpt-*.tar.gz' -mtime +7 -delete
if [ -f /root/.config/rclone/rclone.conf ]; then
  rclone copy "backups/svpt-$TS.tar.gz" r2:svpt-n8n-backups/
  rclone delete r2:svpt-n8n-backups/ --min-age 30d || true
fi
echo "$(date '+%F %T') ok svpt-$TS.tar.gz" >> backups/backup.log
EOF
chmod 700 $D/backup.sh

cat > $D/set-r2.sh <<'EOF'
#!/bin/bash
# Asks for the R2 keys without showing them and saves them for rclone (root only).
export RCLONE_BIND=0.0.0.0
read -rp "Cloudflare account ID: " ACC
read -rp "R2 Access Key ID: " KID
read -rsp "R2 Secret Access Key (hidden): " SEC; echo
ACC=$(echo "$ACC" | tr -d '[:space:]'); KID=$(echo "$KID" | tr -d '[:space:]'); SEC=$(echo "$SEC" | tr -d '[:space:]')
echo "lengths: account ${#ACC} (should be 32), key id ${#KID} (should be 32), secret ${#SEC} (should be 64)"
mkdir -p /root/.config/rclone
umask 077
cat > /root/.config/rclone/rclone.conf <<CONF
[r2]
type = s3
provider = Cloudflare
access_key_id = $KID
secret_access_key = $SEC
endpoint = https://$ACC.r2.cloudflarestorage.com
region = auto
no_check_bucket = true
CONF
echo test > /tmp/r2test.txt
if rclone copy /tmp/r2test.txt r2:svpt-n8n-backups/ 2>/tmp/r2err.txt && rclone deletefile r2:svpt-n8n-backups/r2test.txt 2>>/tmp/r2err.txt; then
  echo "R2 connected"
else
  echo "R2 check failed:"; grep -oiE "(AccessDenied|InvalidAccessKeyId|SignatureDoesNotMatch|Unauthorized|NoSuchBucket|no such host|[^ ]*error[^.]*)" /tmp/r2err.txt | sort -u | head -5
fi
rm -f /tmp/r2test.txt /tmp/r2err.txt
EOF
chmod 700 $D/set-r2.sh

echo "0 */6 * * * root /opt/svpt/backup.sh >> /opt/svpt/backups/cron.log 2>&1" > /etc/cron.d/svpt-backup
chmod 644 /etc/cron.d/svpt-backup

echo "== R2 check (uses saved key, if any)"
if [ -f /root/.config/rclone/rclone.conf ]; then
  echo test > /tmp/r2test.txt
  if RCLONE_BIND=0.0.0.0 rclone copy /tmp/r2test.txt r2:svpt-n8n-backups/ 2>/dev/null && RCLONE_BIND=0.0.0.0 rclone deletefile r2:svpt-n8n-backups/r2test.txt 2>/dev/null; then echo "R2 connected"; else echo "R2 still failing"; fi
  rm -f /tmp/r2test.txt
fi
echo "== first backup now"
$D/backup.sh || echo "backup finished with an error - see above"
ls -lh $D/backups | tail -3
tail -2 $D/backups/backup.log 2>/dev/null || true
echo "backup installed (every 6 hours)"
