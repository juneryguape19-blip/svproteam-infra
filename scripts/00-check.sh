#!/bin/bash
# Read-only check: confirms access and shows the server's basics. Changes nothing.
set -e
echo "== host"; hostname; uname -r; . /etc/os-release; echo "$PRETTY_NAME"
echo "== resources"; nproc; free -h | sed -n 2p; df -h / | tail -1
echo "== uptime"; uptime
# 2026-12-23T16:23:53Z
