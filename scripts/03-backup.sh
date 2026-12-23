#!/bin/bash
# Installs the 6-hourly backup: Postgres dump + n8n workflow/credential export (credentials stay encrypted).
# Keeps 7 days on the server; uploads to Cloudflare R2 once /opt/svpt/set-r2.sh has been run.
set -euo pipefail
D=/opt/svpt
apt-get install -yq rclone >/dev/null

cat > $D/backup.sh <<'EOF'
#!/bin/bash
set -euo pipefail
cd /opt/svpt
TS=$(date +%Y%m%d-%H%M)
OUT=backups/$TS
mkdir -p "$OUT"
docker compose exec -T postgres pg_dump -U n8n -d n8n -Fc > "$OUT/n8n.dump"
docker compose exec -T n8n sh -c 'rm -rf /tmp/bk && mkdir -p /tmp/bk/wf /tmp/bk/cred && n8n export:workflow --all --separate --output=/tmp/bk/wf >/dev/null && n8n export:credentials --all --separate --output=/tmp/bk/cred >/dev/null; true'
docker compose cp n8n:/tmp/bk "$OUT/export" >/dev/null
tar -czf "backups/svpt-$TS.tar.gz" -C backups "$TS" && rm -rf "$OUT"
find backups -name 'svpt-*.tar.gz' -mtime +7 -delete
if [ -f /root/.config/rclone/rclone.conf ]; then
  rclone copy "backups/svpt-$TS.tar.gz" r2:svpt-n8n-backups/ --s3-no-check-bucket
  rclone delete r2:svpt-n8n-backups/ --min-age 30d --s3-no-check-bucket || true
fi
echo "$(date '+%F %T') ok svpt-$TS.tar.gz" >> backups/backup.log
EOF
chmod 700 $D/backup.sh

cat > $D/set-r2.sh <<'EOF'
#!/bin/bash
# Asks for the R2 keys without showing them and saves them for rclone (root only).
set -e
read -rp "Cloudflare account ID: " ACC
read -rp "R2 Access Key ID: " KID
read -rsp "R2 Secret Access Key (hidden): " SEC; echo
mkdir -p /root/.config/rclone
umask 077
cat > /root/.config/rclone/rclone.conf <<CONF
[r2]
type = s3
provider = Cloudflare
access_key_id = $KID
secret_access_key = $SEC
endpoint = https://$ACC.r2.cloudflarestorage.com
CONF
rclone lsd r2: >/dev/null 2>&1 || true
rclone ls r2:svpt-n8n-backups --s3-no-check-bucket >/dev/null && echo "R2 connected" || echo "R2 check failed - check the keys"
EOF
chmod 700 $D/set-r2.sh

echo "0 */6 * * * root /opt/svpt/backup.sh >> /opt/svpt/backups/cron.log 2>&1" > /etc/cron.d/svpt-backup
chmod 644 /etc/cron.d/svpt-backup

echo "== first backup now"
$D/backup.sh
ls -lh $D/backups | tail -3
echo "backup installed (every 6 hours)"
