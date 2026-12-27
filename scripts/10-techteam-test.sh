#!/usr/bin/env bash
# Technical team TEST setup (Contabo). Does not touch n8n, Postgres, Lending Kit or the studio.
#  1. svpt-canary: a tiny test web container on the stack network, used only for failure drills.
#  2. svpt-playbook: the ONLY commands the technical team may run over SSH (forced command).
#  3. A dedicated SSH key for n8n, locked to svpt-playbook and to Docker's private network.
# Re-running is safe. The private key is never printed unless you ask: SHOW_KEY=1.
set -euo pipefail
NET=svpt_default
D=/opt/svpt/techteam
mkdir -p "$D"; chmod 700 "$D"

# 1. Canary container (no public port)
if ! docker ps -a --format '{{.Names}}' | grep -qx svpt-canary; then
  docker run -d --name svpt-canary --network "$NET" --restart unless-stopped traefik/whoami >/dev/null
fi
docker start svpt-canary >/dev/null 2>&1 || true

# 2. Playbook runner: allow-list only
cat > /usr/local/sbin/svpt-playbook <<'EOF'
#!/usr/bin/env bash
# Allowed technical-team actions. Anything else is refused and logged.
set -uo pipefail
RAW="${SSH_ORIGINAL_COMMAND:-}"
# n8n's SSH node prefixes a "cd <dir> ...;" step; keep only the part after the last ";" or "&&".
# (The raw text is only compared, never executed.)
CMD="${RAW##*;}"
CMD="${CMD##*&&}"
CMD="$(echo "$CMD" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
LOG=/var/log/svpt-playbook.log
echo "$(date -Is) raw=[$RAW] cmd=[$CMD]" >> "$LOG"
case "$CMD" in
  "status")
    echo "== containers"; docker ps -a --format '{{.Names}}\t{{.Status}}' | grep -E '^svpt' || true
    echo "== disk"; df -h / | tail -1
    echo "== memory"; free -m | awk 'NR==2{print $3" MB used of "$2" MB"}'
    echo "== canary log"; docker logs --tail 5 svpt-canary 2>&1 || true ;;
  "restart canary") docker restart svpt-canary >/dev/null && echo "canary restarted" ;;
  "stop canary")    docker stop svpt-canary >/dev/null && echo "canary stopped (drill)" ;;
  *) echo "refused: not an allowed playbook [$CMD]"; exit 1 ;;
esac
EOF
chmod 755 /usr/local/sbin/svpt-playbook
touch /var/log/svpt-playbook.log; chmod 600 /var/log/svpt-playbook.log

# 3. Dedicated key, locked down
if [ ! -f "$D/id_ed25519" ]; then
  ssh-keygen -q -t ed25519 -N '' -C svpt-techteam -f "$D/id_ed25519"
fi
PUB=$(cat "$D/id_ed25519.pub")
AK=/root/.ssh/authorized_keys
mkdir -p /root/.ssh; touch "$AK"; chmod 600 "$AK"
sed -i '/svpt-techteam$/d' "$AK"
echo "command=\"/usr/local/sbin/svpt-playbook\",from=\"172.16.0.0/12\",no-pty,no-port-forwarding,no-agent-forwarding,no-X11-forwarding $PUB" >> "$AK"

GW=$(docker network inspect "$NET" -f '{{(index .IPAM.Config 0).Gateway}}')
echo "canary: $(docker inspect -f '{{.State.Status}}' svpt-canary)"
echo "ssh host for n8n credential: $GW  (user: root, port 22)"
if [ "${SHOW_KEY:-0}" = "1" ]; then
  echo "----- copy everything below into n8n Credentials > SSH (Private Key) only -----"
  cat "$D/id_ed25519"
  echo "----- end -----"
fi
echo "check: techteam-test ok"
