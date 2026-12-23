#!/bin/bash
# Public website on its own domain. Only the site and its webhook routes are reachable there;
# everything else (the n8n editor, other webhooks) answers 404 on this domain.
set -euo pipefail
cd /opt/svpt
SITE_DOMAIN="${SITE_DOMAIN:-automation.svproteam.com}"
if ! grep -q "^$SITE_DOMAIN " caddy/Caddyfile; then
cat >> caddy/Caddyfile <<EOF

$SITE_DOMAIN {
  encode gzip
  @home path /
  rewrite @home /webhook/site
  @allowed path /webhook/site /webhook/site/* /webhook/kit/static
  handle @allowed {
    reverse_proxy n8n:5678
  }
  handle {
    respond "Not found" 404
  }
}
EOF
  echo "site block added for $SITE_DOMAIN"
else
  echo "site block already present"
fi
docker compose exec -T caddy caddy reload --config /etc/caddy/Caddyfile </dev/null && echo "caddy reloaded"
getent hosts "$SITE_DOMAIN" || echo "no DNS record yet for $SITE_DOMAIN"
