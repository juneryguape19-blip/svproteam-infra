#!/bin/bash
# n8n (queue mode) + Postgres + Redis + Caddy in /opt/svpt.
# Secrets are generated here on first run, kept in /opt/svpt/.env (root only), never printed.
set -euo pipefail
D=/opt/svpt
N8N_DOMAIN="${N8N_DOMAIN:-n8n.svproteam.com}"
mkdir -p $D/{caddy,backups,initdb}
cd $D

gen() { openssl rand -hex 24; }
if [ ! -f .env ]; then
  umask 077
  cat > .env <<EOF
N8N_DOMAIN=$N8N_DOMAIN
POSTGRES_PASSWORD=$(gen)
N8N_ENCRYPTION_KEY=$(gen)
REDIS_PASSWORD=$(gen)
EOF
  echo "new .env created (keep a safe copy of N8N_ENCRYPTION_KEY - needed for the backup server)"
else
  echo ".env already exists - keeping existing secrets"
fi
chmod 600 .env

[ -f caddy/Caddyfile ] || cat > caddy/Caddyfile <<'EOF'
{$N8N_DOMAIN} {
  encode gzip
  reverse_proxy n8n:5678
}
EOF

cat > docker-compose.yml <<'EOF'
x-n8n: &n8n
  image: docker.n8n.io/n8nio/n8n:latest
  restart: unless-stopped
  env_file: .env
  environment:
    DB_TYPE: postgresdb
    DB_POSTGRESDB_HOST: postgres
    DB_POSTGRESDB_DATABASE: n8n
    DB_POSTGRESDB_USER: n8n
    DB_POSTGRESDB_PASSWORD: ${POSTGRES_PASSWORD}
    EXECUTIONS_MODE: queue
    QUEUE_BULL_REDIS_HOST: redis
    QUEUE_BULL_REDIS_PASSWORD: ${REDIS_PASSWORD}
    OFFLOAD_MANUAL_EXECUTIONS_TO_WORKERS: "true"
    N8N_HOST: ${N8N_DOMAIN}
    N8N_PROTOCOL: https
    WEBHOOK_URL: https://${N8N_DOMAIN}/
    N8N_PROXY_HOPS: "1"
    GENERIC_TIMEZONE: Asia/Manila
    TZ: Asia/Manila
    N8N_RUNNERS_ENABLED: "true"
    N8N_DIAGNOSTICS_ENABLED: "false"
    EXECUTIONS_DATA_PRUNE: "true"
    EXECUTIONS_DATA_MAX_AGE: "336"
  volumes:
    - n8n_data:/home/node/.n8n
  depends_on:
    postgres: { condition: service_healthy }
    redis: { condition: service_healthy }

services:
  postgres:
    image: postgres:16-alpine
    restart: unless-stopped
    environment:
      POSTGRES_USER: n8n
      POSTGRES_PASSWORD: ${POSTGRES_PASSWORD}
      POSTGRES_DB: n8n
    volumes:
      - pg_data:/var/lib/postgresql/data
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U n8n -d n8n"]
      interval: 10s
      retries: 10

  redis:
    image: redis:7-alpine
    restart: unless-stopped
    command: ["redis-server", "--requirepass", "${REDIS_PASSWORD}", "--appendonly", "yes"]
    volumes:
      - redis_data:/data
    healthcheck:
      test: ["CMD-SHELL", "redis-cli -a \"$$REDIS_PASSWORD\" ping | grep -q PONG"]
      interval: 10s
      retries: 10
    environment:
      REDIS_PASSWORD: ${REDIS_PASSWORD}

  n8n:
    <<: *n8n

  n8n-worker:
    <<: *n8n
    command: worker --concurrency=5
    depends_on:
      n8n: { condition: service_started }

  caddy:
    image: caddy:2-alpine
    restart: unless-stopped
    ports: ["80:80", "443:443"]
    environment:
      N8N_DOMAIN: ${N8N_DOMAIN}
    volumes:
      - ./caddy/Caddyfile:/etc/caddy/Caddyfile:ro
      - ./site:/srv/site:ro
      - caddy_data:/data
      - caddy_config:/config
    depends_on: [n8n]

volumes:
  n8n_data:
  pg_data:
  redis_data:
  caddy_data:
  caddy_config:
EOF

docker compose pull -q
docker compose up -d
sleep 30
docker compose ps --format 'table {{.Service}}\t{{.Status}}'
echo "== n8n health (local)"
docker compose exec -T n8n wget -qO- http://localhost:5678/healthz || echo "n8n not ready yet"
echo "== public DNS for $N8N_DOMAIN"
getent hosts "$N8N_DOMAIN" || echo "no DNS record yet - add A record $N8N_DOMAIN -> this server"
