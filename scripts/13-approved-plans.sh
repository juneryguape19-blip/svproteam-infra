#!/usr/bin/env bash
# SVProTeam Tech Team: owner-approved fix plans.
# Adds one command to svpt-playbook:   plan <plan-id> <base64 of the plan>
#   The plan is a list of shell steps, one per line, that the owner approved as a whole in Telegram.
#   The steps run in order, as root, each with a time limit. The run stops at the first failed step.
#   Some actions are always refused, even inside an approved plan (see BLOCK below).
#   Every plan and every step is logged in /var/log/svpt-playbook.log.
# Optional: BREAKGLASS_PUB="ssh-ed25519 AAAA... svpt-breakglass" adds the owner's emergency key (full shell).
#
# Run on the server:   curl -fsSL <raw url of this file> | BREAKGLASS_PUB="ssh-ed25519 ..." bash
# Re-running is safe. Nothing secret is printed.
set -euo pipefail
[ -x /usr/local/sbin/svpt-playbook ] || { echo "run 11-techteam-ops.sh first"; exit 1; }

# ---------- 1. Plan runner ----------
cat > /usr/local/sbin/svpt-plan <<'EOF'
#!/usr/bin/env bash
# Runs an owner-approved plan. Called only by svpt-playbook.
set -uo pipefail
. /etc/svpt/playbook.conf
LOG=/var/log/svpt-playbook.log
ID="${1:-}"; B64="${2:-}"
[[ "$ID" =~ ^[A-Za-z0-9_-]{4,40}$ ]] || { echo "refused: bad plan id"; exit 1; }
[ "${#B64}" -le 12000 ] || { echo "refused: plan too long"; exit 1; }
PLAN="$(printf '%s' "$B64" | base64 -d 2>/dev/null)" || { echo "refused: plan not readable"; exit 1; }
[ -n "$PLAN" ] || { echo "refused: empty plan"; exit 1; }

# Always refused, even when approved: wiping disks or data, turning the server off,
# opening the firewall, changing logins or keys, sending data out, reading secrets, changing these tools.
BLOCK='(rm[[:space:]]+-[a-zA-Z]*[rR][a-zA-Z]*[[:space:]]+(/|/\*|/opt/svpt/?|/var/lib/docker/?|/root/?|/etc/?|/home/?)([[:space:]]|$))|\bmkfs|\bdd\b.*of=/dev|\b(shutdown|poweroff|halt|reboot)\b|\binit[[:space:]]+[06]\b|ufw[[:space:]]+(disable|reset)|iptables[[:space:]]+-F|nft[[:space:]]+flush|\b(passwd|chpasswd|userdel|usermod|useradd|visudo)\b|authorized_keys|sshd_config|/etc/shadow|crontab[[:space:]]+-r|docker[[:space:]]+volume[[:space:]]+(rm|prune)|docker[[:space:]]+system[[:space:]]+prune|down[[:space:]]+(-v|--volumes)|\b(drop|truncate)[[:space:]]+(database|table|schema)\b|(curl|wget)[^|]*(-d[[:space:]]|--data|-F[[:space:]]|--form|-T[[:space:]]|--upload|--post)|\b(nc|ncat|netcat|scp|sftp|socat)\b|rsync[^|]*[^[:space:]]+:|(cat|less|more|head|tail|grep|base64|xxd|cp|strings)[^|]*(\.env\b|credentials|id_ed25519|id_rsa|\.ssh/|encryptionKey|/config/\.n8n)|svpt-playbook|svpt-plan|/etc/svpt'

n=0
while IFS= read -r step; do
  step="$(echo "$step" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
  [ -z "$step" ] && continue
  case "$step" in \#*) continue ;; esac
  n=$((n+1))
  if echo "$step" | grep -qiE "$BLOCK"; then
    echo "$(date -Is) plan=$ID step=$n REFUSED [$step]" >> "$LOG"
    echo "step $n REFUSED (not allowed even with approval): $step"
    echo "plan_result=stopped_at_$n"; exit 2
  fi
done <<< "$PLAN"
[ "$n" -gt 0 ] || { echo "refused: no steps"; exit 1; }
[ "$n" -le 25 ] || { echo "refused: more than 25 steps"; exit 1; }

echo "$(date -Is) plan=$ID start steps=$n" >> "$LOG"
cd "$DIR"
i=0
while IFS= read -r step; do
  step="$(echo "$step" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
  [ -z "$step" ] && continue
  case "$step" in \#*) continue ;; esac
  i=$((i+1))
  out="$(timeout 600 bash -c "$step" 2>&1 < /dev/null)"; rc=$?
  echo "$(date -Is) plan=$ID step=$i rc=$rc [$step]" >> "$LOG"
  echo "== step $i/$n rc=$rc: $step"
  echo "$out" | tail -c 1500
  if [ "$rc" -ne 0 ]; then
    echo "plan_result=failed_at_$i"
    echo "$(date -Is) plan=$ID failed at step $i" >> "$LOG"
    exit 3
  fi
done <<< "$PLAN"
echo "plan_result=done"
echo "$(date -Is) plan=$ID done" >> "$LOG"
EOF
chmod 700 /usr/local/sbin/svpt-plan

# ---------- 2. Add "plan" to the playbook runner ----------
if ! grep -q 'svpt-plan' /usr/local/sbin/svpt-playbook; then
  python3 - <<'PY'
p = "/usr/local/sbin/svpt-playbook"
s = open(p).read()
add = '''  plan\\ *)
    set -- $CMD; /usr/local/sbin/svpt-plan "${2:-}" "${3:-}" ;;
'''
marker = '  *) echo "refused: not an allowed playbook'
assert marker in s, "runner layout not recognised"
s = s.replace(marker, add + marker, 1)
open(p, "w").write(s)
PY
fi
bash -n /usr/local/sbin/svpt-playbook && echo "playbook runner: plan command added"

# ---------- 3. Owner's break-glass key (optional) ----------
if [ -n "${BREAKGLASS_PUB:-}" ]; then
  case "$BREAKGLASS_PUB" in ssh-ed25519\ *) ;; *) echo "BREAKGLASS_PUB is not an ssh-ed25519 public key"; exit 1 ;; esac
  mkdir -p /root/.ssh; touch /root/.ssh/authorized_keys; chmod 600 /root/.ssh/authorized_keys
  if grep -qF "$(echo "$BREAKGLASS_PUB" | awk '{print $2}')" /root/.ssh/authorized_keys; then
    echo "break-glass key: already installed"
  else
    echo "$BREAKGLASS_PUB" >> /root/.ssh/authorized_keys; echo "break-glass key: installed"
  fi
fi

# ---------- 4. Self-test ----------
T1=$(printf 'echo plan-test-ok\ndf -h / | tail -1\n' | base64 -w0)
SSH_ORIGINAL_COMMAND="plan selftest $T1" /usr/local/sbin/svpt-playbook | tail -3
T2=$(printf 'echo first\nreboot\n' | base64 -w0)
SSH_ORIGINAL_COMMAND="plan selftest2 $T2" /usr/local/sbin/svpt-playbook | tail -2 || true
echo "done"
