#!/usr/bin/env bash
# Private, always-on SSH path for the technical team (our server or a client server).
#  - Installs Tailscale and joins this server to our private network (tailnet).
#  - SSH keep-alive so idle sessions are not dropped.
#  - fail2ban never bans our private network; firewall allows SSH on it.
# Usage: curl ... | TS_NAME=svpt-contabo bash
# The first run prints a Tailscale login link: open it and approve the server.
# Nothing secret is printed. Public SSH (key-only) keeps working as before.
set -euo pipefail
TS_NAME="${TS_NAME:-$(hostname)}"

if ! command -v tailscale >/dev/null 2>&1; then
  curl -fsSL https://tailscale.com/install.sh | sh >/dev/null 2>&1
fi
systemctl enable --now tailscaled >/dev/null 2>&1 || true

# SSH keep-alive (safe: checked before reload)
mkdir -p /etc/ssh/sshd_config.d
cat > /etc/ssh/sshd_config.d/svpt-keepalive.conf <<'EOF'
ClientAliveInterval 60
ClientAliveCountMax 10
EOF
if sshd -t 2>/dev/null; then systemctl reload ssh 2>/dev/null || systemctl reload sshd 2>/dev/null || true; echo "ssh keep-alive on"
else rm -f /etc/ssh/sshd_config.d/svpt-keepalive.conf; echo "ssh keep-alive skipped (config check failed, nothing changed)"; fi

# fail2ban: never ban the private network
if [ -d /etc/fail2ban ]; then
  cat > /etc/fail2ban/jail.d/svpt-ignore-tailnet.conf <<'EOF'
[DEFAULT]
ignoreip = 127.0.0.1/8 ::1 100.64.0.0/10
EOF
  systemctl restart fail2ban >/dev/null 2>&1 || true
  echo "fail2ban ignores the private network"
fi

# Firewall: SSH allowed on the private network interface
if command -v ufw >/dev/null 2>&1 && ufw status | grep -q active; then
  ufw allow in on tailscale0 to any port 22 proto tcp >/dev/null
  echo "firewall: ssh allowed on tailscale0"
fi

if tailscale status >/dev/null 2>&1; then
  echo "already on the private network"
else
  echo "== open the link below in your browser and approve this server"
  tailscale up --hostname="$TS_NAME" --timeout=10m
fi
echo "private IP: $(tailscale ip -4 2>/dev/null | head -1)"
echo "name: $TS_NAME"
echo "check: tailscale ok"
