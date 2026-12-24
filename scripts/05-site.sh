#!/bin/bash
# Public website on its own domain: Caddy serves the static page; only the site's
# webhook routes reach n8n. The n8n editor and other webhooks are not reachable here.
set -euo pipefail
cd /opt/svpt
SITE_DOMAIN="${SITE_DOMAIN:-automation.svproteam.com}"
REF="${REF:-main}"
mkdir -p site
curl -fsSL "https://raw.githubusercontent.com/juneryguape19-blip/svproteam-infra/$REF/site/index.html" -o site/index.html.new
mv site/index.html.new site/index.html && echo "page saved ($(wc -c < site/index.html) bytes)"
if ! grep -q "/srv/site" docker-compose.yml; then
  sed -i 's#^\(\s*\)- ./caddy/Caddyfile:/etc/caddy/Caddyfile:ro#&\n\1- ./site:/srv/site:ro#' docker-compose.yml
  echo "site folder mounted into caddy"
fi
if ! grep -q "^$SITE_DOMAIN " caddy/Caddyfile; then
cat >> caddy/Caddyfile <<BLOCK

$SITE_DOMAIN {
  encode gzip
  @api path /webhook/site/* /webhook/kit/static
  handle @api {
    reverse_proxy n8n:5678
  }
  handle {
    root * /srv/site
    header Cache-Control "no-cache"
    try_files {path} /index.html
    file_server
  }
}
BLOCK
  echo "site block added for $SITE_DOMAIN"
fi
docker compose up -d caddy </dev/null
sleep 3
docker compose exec -T caddy caddy reload --config /etc/caddy/Caddyfile </dev/null && echo "caddy reloaded"
getent hosts "$SITE_DOMAIN" >/dev/null && echo "DNS ok for $SITE_DOMAIN" || echo "no DNS record yet for $SITE_DOMAIN"
echo "DONE"
