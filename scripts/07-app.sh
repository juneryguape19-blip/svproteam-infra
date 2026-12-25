#!/bin/bash
# Lending Kit v2 pages: saves the app pages under site/app and lets /webhook/lk/* through Caddy.
set -euo pipefail
cd /opt/svpt
SITE_DOMAIN="${SITE_DOMAIN:-automation.svproteam.com}"
REF="${REF:-main}"
BASE="https://raw.githubusercontent.com/juneryguape19-blip/svproteam-infra/$REF/site/app"
mkdir -p site/app
for f in app.css app.js login.html admin.html c.html b.html approve.html; do
  curl -fsSL "$BASE/$f" -o "site/app/$f.new" && mv "site/app/$f.new" "site/app/$f"
done
echo "app pages saved: $(ls site/app | tr '\n' ' ')"
if grep -q "@api path /webhook/site/\* /webhook/kit/static$" caddy/Caddyfile; then
  cp caddy/Caddyfile "caddy/Caddyfile.bak.$(date +%Y%m%d%H%M%S)"
  # write in place (same file) so the caddy container sees the change
  sed 's#@api path /webhook/site/\* /webhook/kit/static$#@api path /webhook/site/* /webhook/kit/static /webhook/lk/*#' caddy/Caddyfile > /tmp/Caddyfile.new
  cat /tmp/Caddyfile.new > caddy/Caddyfile && rm -f /tmp/Caddyfile.new
  echo "caddy now allows /webhook/lk/*"
else
  grep -q "/webhook/lk/\*" caddy/Caddyfile && echo "caddy already allows /webhook/lk/*" || { echo "could not find the site block in the Caddyfile"; exit 1; }
fi
docker compose exec -T caddy caddy validate --config /etc/caddy/Caddyfile </dev/null >/dev/null && echo "caddy config ok"
docker compose restart caddy </dev/null && sleep 5 && echo "caddy restarted"
code=$(curl -s -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' --data-binary '{"action":"a_home"}' "https://$SITE_DOMAIN/webhook/lk/api" || true)
echo "API check: HTTP $code"
echo "DONE"
