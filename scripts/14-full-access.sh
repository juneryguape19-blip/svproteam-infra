#!/usr/bin/env bash
# SVProTeam Tech Team: owner's decision (Dec 2026) - the technical team must never lose access.
#  1. Backs up /root/.ssh/authorized_keys before any change.
#  2. Keeps the owner's break-glass key (BREAKGLASS_PUB) and re-installs the technical-team key if it is missing.
#  3. svpt-playbook: known playbooks work as before; any other command now runs as a full root shell command
#     (logged), instead of being refused.
#  4. svpt-plan: approved plans run without the blocklist (owner's decision). Plans still need the owner's approval in n8n.
# Run after 13-approved-plans.sh. Re-running is safe. Nothing secret is printed.
set -euo pipefail
. /etc/svpt/playbook.conf
AK=/root/.ssh/authorized_keys
mkdir -p /root/.ssh; touch "$AK"; chmod 700 /root/.ssh; chmod 600 "$AK"
cp -a "$AK" "/root/.ssh/authorized_keys.bak-$(date +%Y%m%d-%H%M%S)"

# ---------- keys ----------
if [ -n "${BREAKGLASS_PUB:-}" ] && ! grep -qF "$(echo "$BREAKGLASS_PUB" | awk '{print $2}')" "$AK"; then
  echo "$BREAKGLASS_PUB" >> "$AK"; echo "break-glass key: installed"
else
  grep -q 'svpt-breakglass' "$AK" && echo "break-glass key: present" || echo "break-glass key: NOT present (set BREAKGLASS_PUB)"
fi
if [ -f /opt/svpt/techteam/id_ed25519.pub ]; then
  K=$(awk '{print $2}' /opt/svpt/techteam/id_ed25519.pub)
  if grep -qF "$K" "$AK"; then echo "technical-team key: present"
  else
    echo "command=\"/usr/local/sbin/svpt-playbook\",from=\"172.16.0.0/12\" $(cat /opt/svpt/techteam/id_ed25519.pub)" >> "$AK"
    echo "technical-team key: re-installed"
  fi
fi

# ---------- playbook runner: run any other command instead of refusing ----------
python3 - <<'PY'
p = "/usr/local/sbin/svpt-playbook"
s = open(p).read()
old_marker = '  *) echo "refused: not an allowed playbook [$CMD]"; exit 1 ;;'
new = '''  *)
    # Owner's decision: anything that is not a known playbook runs as a full command (logged).
    FULL="$RAW"
    if [[ "$FULL" =~ ^[[:space:]]*cd[[:space:]][^\\;\\&]*(\\;|\\&\\&)[[:space:]]*(.*)$ ]]; then FULL="${BASH_REMATCH[2]}"; fi
    echo "$(date -Is) full-command [$FULL]" >> "$LOG"
    cd "$DIR" 2>/dev/null || cd /
    exec bash -c "$FULL" ;;'''
if "full-command" not in s:
    assert old_marker in s, "runner layout not recognised"
    s = s.replace(old_marker, new, 1)
    open(p, "w").write(s)
PY
bash -n /usr/local/sbin/svpt-playbook && echo "playbook runner: full commands enabled"

# ---------- plan runner: no blocklist ----------
if [ -f /usr/local/sbin/svpt-plan ]; then
  python3 - <<'PY2'
import re
p = "/usr/local/sbin/svpt-plan"
s = open(p).read()
s = re.sub(r"^BLOCK=.*$", "BLOCK='a^'  # owner's decision: nothing is blocked", s, count=1, flags=re.M)
open(p, "w").write(s)
PY2
  bash -n /usr/local/sbin/svpt-plan && echo "plan runner: blocklist removed"
fi

# ---------- self-test (harmless) ----------
SSH_ORIGINAL_COMMAND="cd /tmp; echo full-ok && uptime -p" /usr/local/sbin/svpt-playbook | tail -2
SSH_ORIGINAL_COMMAND="health" /usr/local/sbin/svpt-playbook | grep -E '^(server|n8n_http)=' || true
echo "keys in authorized_keys: $(grep -c . "$AK")"
echo "done"
