#!/usr/bin/env bash
# SVProTeam Live Copy: a standby copy of a client's PostgreSQL database on our server,
# updated within seconds (PostgreSQL streaming replication through an SSH tunnel).
#
# How it fits together
#   Client server (primary)      : a replication user, a replication slot, and a localhost-only
#                                  forwarder to the database container. No database restart.
#   Our server (standby)         : an SSH tunnel to the client (its own restricted key), and a
#                                  read-only standby database that replays every change.
#   Nothing is opened to the internet: the client database is only reached through the tunnel,
#   and the standby only listens on 127.0.0.1 of our server.
#
# Modes (run as root):
#   MODE=drill                       Our server only. Full test with throwaway databases, then cleans up.
#   MODE=standby-key   CLIENT=name   Our server. Creates the tunnel key and prints its public key.
#   MODE=primary       CLIENT=name LIVECOPY_PUB="ssh-ed25519 ..." LIVECOPY_FROM=<our-ip>
#                                    Client server. Prepares the client database (PG_CONTAINER optional).
#   MODE=standby       CLIENT=name CLIENT_IP=<ip> [SSH_PORT=22]
#                                    Our server. Starts the tunnel, copies the database, starts the standby.
#   MODE=status                      Our server. One line per live copy: state and lag in seconds.
#   MODE=remove        CLIENT=name   Our server. Stops the standby and tunnel (keeps the data folder).
#
# Failover (owner-approved only, never automatic):  svpt-livecopy-promote <client>
# Re-running a mode is safe. Passwords are generated on the client and never printed.
set -euo pipefail
MODE="${MODE:-drill}"
BASE=/opt/svpt/livecopy
SAFE() { echo "$1" | tr -c 'a-zA-Z0-9_\n' '_' | tr 'A-Z' 'a-z'; }

install_tools() {
  cat > /usr/local/sbin/svpt-livecopy-status <<'EOF'
#!/usr/bin/env bash
# One line per live copy: client, state, lag_s (seconds behind the client), receiver status.
for d in /opt/svpt/livecopy/*/; do
  [ -f "$d/standby.conf" ] || continue
  . "$d/standby.conf"
  if ! docker ps --format '{{.Names}}' | grep -qx "svpt-livecopy-$CLIENT"; then
    echo "livecopy_$CLIENT state=down lag_s=unknown receiver=none"; continue
  fi
  R=$(docker exec "svpt-livecopy-$CLIENT" psql -U "$PGU" -p "$STANDBY_PORT" -d postgres -Atc \
    "select pg_is_in_recovery(), coalesce((select status from pg_stat_wal_receiver),'none'), coalesce(extract(epoch from now()-pg_last_xact_replay_timestamp())::int::text,'unknown'), (pg_last_wal_receive_lsn() = pg_last_wal_replay_lsn())" 2>/dev/null || true)
  IFS='|' read -r REC RCV LAG CAUGHT <<< "$R"
  if [ -z "$REC" ]; then echo "livecopy_$CLIENT state=error lag_s=unknown receiver=none"; continue; fi
  if [ "$REC" != "t" ]; then echo "livecopy_$CLIENT state=promoted lag_s=0 receiver=none"; continue; fi
  # No new client writes = no replay timestamp change; when fully replayed, lag is 0.
  [ "$CAUGHT" = "t" ] && [ "$RCV" = "streaming" ] && LAG=0
  ST=ok; [ "$RCV" = "streaming" ] || ST=behind
  echo "livecopy_$CLIENT state=$ST lag_s=$LAG receiver=$RCV"
done
EOF
  chmod 755 /usr/local/sbin/svpt-livecopy-status
  cat > /usr/local/sbin/svpt-livecopy-promote <<'EOF'
#!/usr/bin/env bash
# FAILOVER: turns a live copy into a normal read-write database. Owner-approved use only.
set -euo pipefail
C="${1:?usage: svpt-livecopy-promote <client>}"
. "/opt/svpt/livecopy/$C/standby.conf"
docker exec "svpt-livecopy-$CLIENT" psql -U "$PGU" -p "$STANDBY_PORT" -d postgres -Atc "select pg_promote(true, 60)"
systemctl stop "svpt-livecopy-tunnel@$CLIENT" 2>/dev/null || true
echo "promoted=$CLIENT"
EOF
  chmod 755 /usr/local/sbin/svpt-livecopy-promote
}

# ---------- primary side (client server, or the drill's throwaway primary) ----------
prep_primary() {  # $1 container  $2 superuser  $3 slot
  local C="$1" U="$2" SLOT="$3" PW
  docker exec "$C" psql -U "$U" -d postgres -Atc "select 1" >/dev/null
  mkdir -p /root/.svpt-keys && chmod 700 /root/.svpt-keys
  PWF=/root/.svpt-keys/livecopy-$SLOT.pass
  [ -s "$PWF" ] || (umask 077; openssl rand -hex 24 > "$PWF")
  PW=$(cat "$PWF")
  docker exec -i "$C" psql -U "$U" -d postgres -v ON_ERROR_STOP=1 -q <<SQL >/dev/null
DO \$\$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='svpt_replicator') THEN
    CREATE ROLE svpt_replicator WITH REPLICATION LOGIN PASSWORD '$PW';
  ELSE
    ALTER ROLE svpt_replicator WITH REPLICATION LOGIN PASSWORD '$PW';
  END IF;
END \$\$;
SELECT pg_create_physical_replication_slot('$SLOT') WHERE NOT EXISTS (SELECT 1 FROM pg_replication_slots WHERE slot_name='$SLOT');
ALTER SYSTEM SET max_slot_wal_keep_size = '5GB';
SQL
  docker exec "$C" sh -c 'H=$(psql -U '"$U"' -d postgres -Atc "show hba_file"); grep -q "svpt_replicator" "$H" || echo "host replication svpt_replicator all scram-sha-256" >> "$H"'
  docker exec "$C" psql -U "$U" -d postgres -Atc "select pg_reload_conf()" >/dev/null
  WL=$(docker exec "$C" psql -U "$U" -d postgres -Atc "show wal_level")
  [ "$WL" = "replica" ] || [ "$WL" = "logical" ] || { echo "wal_level is $WL - needs replica (one database restart)"; exit 1; }
  echo "primary_ready slot=$SLOT wal_level=$WL"
}

forwarder() {  # $1 container  $2 local port. localhost-only forwarder to the database container.
  local C="$1" P="$2"
  command -v socat >/dev/null || { apt-get update -qq; DEBIAN_FRONTEND=noninteractive apt-get install -y -qq socat >/dev/null; }
  cat > /usr/local/sbin/svpt-livecopy-connect <<EOF
#!/bin/sh
# Connects one forwarded session to the database container's current address.
IP=\$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}} {{end}}' $C | cut -d' ' -f1)
exec socat - TCP:\$IP:5432
EOF
  chmod 755 /usr/local/sbin/svpt-livecopy-connect
  cat > /etc/systemd/system/svpt-livecopy-forward.service <<EOF
[Unit]
Description=SVProTeam live copy forwarder (localhost only)
After=docker.service
[Service]
ExecStart=/usr/bin/socat TCP-LISTEN:$P,bind=127.0.0.1,reuseaddr,fork EXEC:/usr/local/sbin/svpt-livecopy-connect
Restart=always
RestartSec=5
[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload; systemctl enable --now svpt-livecopy-forward.service >/dev/null 2>&1
  systemctl restart svpt-livecopy-forward.service
  echo "forwarder=127.0.0.1:$P"
}

# ---------- standby side (our server) ----------
make_standby() {  # $1 client  $2 host  $3 port  $4 superuser  $5 password-file  $6 pg major  $7 standby port
  local CL="$1" H="$2" P="$3" U="$4" PWF="$5" MAJ="$6" SP="$7" D="$BASE/$1"
  mkdir -p "$D" && chmod 700 "$D"
  docker rm -f "svpt-livecopy-$CL" >/dev/null 2>&1 || true
  rm -rf "$D/data"; mkdir -p "$D/data"; chown 70:70 "$D/data"; chmod 700 "$D/data"
  docker run --rm --network host -u 70:70 -v "$D/data:/var/lib/postgresql/data" \
    -e PGPASSWORD="$(cat "$PWF")" "postgres:$MAJ-alpine" \
    pg_basebackup -h "$H" -p "$P" -U svpt_replicator -D /var/lib/postgresql/data -R -X stream -S "$(SAFE "livecopy_$CL")" -c fast >/dev/null
  echo "primary_conninfo = 'host=$H port=$P user=svpt_replicator password=$(cat "$PWF") application_name=$(SAFE "livecopy_$CL")'" >> "$D/data/postgresql.auto.conf"
  docker run -d --name "svpt-livecopy-$CL" --network host --restart unless-stopped \
    --log-opt max-size=20m --log-opt max-file=3 \
    -e PGPORT="$SP" -v "$D/data:/var/lib/postgresql/data" "postgres:$MAJ-alpine" \
    postgres -c port="$SP" -c listen_addresses=127.0.0.1 -c hot_standby=on >/dev/null
  printf 'CLIENT=%q\nPGU=%q\nSTANDBY_PORT=%q\n' "$CL" "$U" "$SP" > "$D/standby.conf"
  for i in $(seq 1 30); do
    docker exec "svpt-livecopy-$CL" psql -U "$U" -p "$SP" -d postgres -Atc "select 1" >/dev/null 2>&1 && break; sleep 2
  done
  echo "standby_started client=$CL port=$SP"
}

next_port() { local p=26000; while ss -ltn | awk '{print $4}' | grep -q ":$p\$"; do p=$((p+1)); done; echo $p; }

case "$MODE" in
drill)
  install_tools
  T=drill$(date +%s); PRI=svpt-lc-drill-primary; PP=$(next_port)
  cleanup() {
    docker rm -f "$PRI" "svpt-livecopy-$T" >/dev/null 2>&1 || true
    rm -rf "$BASE/$T" "/root/.svpt-keys/livecopy-$(SAFE "livecopy_$T").pass"
  }
  trap cleanup EXIT
  docker rm -f "$PRI" >/dev/null 2>&1 || true
  docker run -d --name "$PRI" --network host -e PGPORT="$PP" -e POSTGRES_USER=drill -e POSTGRES_PASSWORD="$(openssl rand -hex 16)" \
    postgres:16-alpine -c listen_addresses=127.0.0.1 >/dev/null
  for i in $(seq 1 30); do docker exec "$PRI" psql -U drill -d postgres -Atc "select 1" >/dev/null 2>&1 && break; sleep 2; done
  sleep 3
  docker exec "$PRI" psql -U drill -d postgres -q -c "create table orders(id serial primary key, item text, at timestamptz default now()); insert into orders(item) select 'item '||g from generate_series(1,1000) g;"
  prep_primary "$PRI" drill "$(SAFE "livecopy_$T")"
  SP=$(next_port); [ "$SP" = "$PP" ] && SP=$((PP+1))
  make_standby "$T" 127.0.0.1 "$PP" drill "/root/.svpt-keys/livecopy-$(SAFE "livecopy_$T").pass" 16 "$SP"
  COUNT=$(docker exec "svpt-livecopy-$T" psql -U drill -p "$SP" -d postgres -Atc "select count(*) from orders")
  docker exec "$PRI" psql -U drill -d postgres -q -c "insert into orders(item) values ('new sale')"
  S=$(date +%s%N); SEEN=no
  for i in $(seq 1 100); do
    if docker exec "svpt-livecopy-$T" psql -U drill -p "$SP" -d postgres -Atc "select 1 from orders where item='new sale'" 2>/dev/null | grep -q 1; then SEEN=yes; break; fi
    sleep 0.1
  done
  MS=$(( ($(date +%s%N) - S) / 1000000 ))
  RO=$(docker exec "svpt-livecopy-$T" psql -U drill -p "$SP" -d postgres -Atc "insert into orders(item) values ('x')" 2>&1 | grep -c "read-only" || true)
  STATUS=$(/usr/local/sbin/svpt-livecopy-status | grep "livecopy_$T" || true)
  /usr/local/sbin/svpt-livecopy-promote "$T" >/dev/null
  sleep 3
  WRITE=$(docker exec "svpt-livecopy-$T" psql -U drill -p "$SP" -d postgres -Atc "insert into orders(item) values ('after failover') returning id" 2>/dev/null | head -1)
  echo "copied_rows=$COUNT"
  echo "new_row_seen=$SEEN after_ms=$MS"
  echo "standby_read_only=$([ "$RO" -ge 1 ] && echo yes || echo no)"
  echo "status_line=$STATUS"
  echo "failover_write=$([ -n "$WRITE" ] && echo ok || echo fail)"
  if [ "$COUNT" = "1000" ] && [ "$SEEN" = yes ] && [ "$RO" -ge 1 ] && [ -n "$WRITE" ]; then echo "drill_result=ok"; else echo "drill_result=fail"; fi
  ;;
standby-key)
  CL=$(SAFE "${CLIENT:?CLIENT required}"); D="$BASE/$CL"; mkdir -p "$D" && chmod 700 "$D"
  [ -f "$D/tunnel_key" ] || ssh-keygen -q -t ed25519 -N '' -C "svpt-livecopy-$CL" -f "$D/tunnel_key"
  echo "LIVECOPY_PUB=$(cat "$D/tunnel_key.pub")"
  ;;
primary)
  CL=$(SAFE "${CLIENT:?CLIENT required}"); : "${LIVECOPY_PUB:?}" "${LIVECOPY_FROM:?}"
  C="${PG_CONTAINER:-$(docker ps --format '{{.Names}}' | grep -E 'postgres' | grep -v -e restoretest -e livecopy | head -1)}"
  [ -n "$C" ] || { echo "no postgres container found - set PG_CONTAINER"; exit 1; }
  U="${PG_USER:-$(docker exec "$C" printenv POSTGRES_USER 2>/dev/null || echo postgres)}"
  prep_primary "$C" "$U" "$(SAFE "livecopy_$CL")"
  cp /root/.svpt-keys/livecopy-"$(SAFE "livecopy_$CL")".pass /root/.svpt-keys/livecopy.pass; chmod 600 /root/.svpt-keys/livecopy.pass
  forwarder "$C" 15432
  AK=/root/.ssh/authorized_keys; KEY=$(echo "$LIVECOPY_PUB" | awk '{print $2}')
  cp "$AK" "$AK.bak.$(date +%s)"; grep -v "$KEY" "$AK" > "$AK.tmp" || true; mv "$AK.tmp" "$AK"
  echo "restrict,port-forwarding,permitopen=\"127.0.0.1:15432\",from=\"$LIVECOPY_FROM\",command=\"/bin/false\" $LIVECOPY_PUB" >> "$AK"
  chmod 600 "$AK"
  echo "pg_major=$(docker exec "$C" psql -U "$U" -d postgres -Atc 'show server_version_num' | cut -c1-2)"
  echo "pg_user=$U"
  echo "primary_mode=done"
  ;;
standby)
  install_tools
  CL=$(SAFE "${CLIENT:?CLIENT required}"); IP="${CLIENT_IP:?CLIENT_IP required}"; SPORT="${SSH_PORT:-22}"; D="$BASE/$CL"
  [ -f "$D/tunnel_key" ] || { echo "run MODE=standby-key first"; exit 1; }
  TK=/opt/svpt/techteam/id_ed25519
  HOP="ssh -o BatchMode=yes -o ConnectTimeout=15 -o StrictHostKeyChecking=accept-new -p $SPORT -i $TK root@$IP"
  (umask 077; $HOP "cat /root/.svpt-keys/livecopy.pass" > "$D/replicator.pass")
  [ -s "$D/replicator.pass" ] || { echo "could not read the replication password from the client"; exit 1; }
  PGU=$($HOP "docker exec \$(docker ps --format '{{.Names}}' | grep -E postgres | grep -v -e restoretest -e livecopy | head -1) printenv POSTGRES_USER" | tr -d '\r\n')
  MAJ=$($HOP "docker exec \$(docker ps --format '{{.Names}}' | grep -E postgres | grep -v -e restoretest -e livecopy | head -1) psql -U $PGU -d postgres -Atc 'show server_version_num'" | cut -c1-2)
  LP=$(next_port)
  cat > /etc/systemd/system/svpt-livecopy-tunnel@.service <<'EOF'
[Unit]
Description=SVProTeam live copy tunnel for %i
After=network-online.target
[Service]
EnvironmentFile=/opt/svpt/livecopy/%i/tunnel.env
ExecStart=/usr/bin/ssh -N -o BatchMode=yes -o ExitOnForwardFailure=yes -o ServerAliveInterval=15 -o ServerAliveCountMax=3 -o StrictHostKeyChecking=accept-new -p ${SSH_PORT} -i /opt/svpt/livecopy/%i/tunnel_key -L 127.0.0.1:${LOCAL_PORT}:127.0.0.1:15432 root@${CLIENT_IP}
Restart=always
RestartSec=5
[Install]
WantedBy=multi-user.target
EOF
  printf 'CLIENT_IP=%s\nSSH_PORT=%s\nLOCAL_PORT=%s\n' "$IP" "$SPORT" "$LP" > "$D/tunnel.env"
  systemctl daemon-reload; systemctl enable "svpt-livecopy-tunnel@$CL" >/dev/null 2>&1; systemctl restart "svpt-livecopy-tunnel@$CL"
  for i in $(seq 1 15); do ss -ltn | grep -q "127.0.0.1:$LP " && break; sleep 2; done
  SP=$(next_port)
  make_standby "$CL" 127.0.0.1 "$LP" "$PGU" "$D/replicator.pass" "$MAJ" "$SP"
  sleep 5; /usr/local/sbin/svpt-livecopy-status | grep "livecopy_$CL" || true
  ;;
status) install_tools; /usr/local/sbin/svpt-livecopy-status ;;
remove)
  CL=$(SAFE "${CLIENT:?CLIENT required}")
  docker rm -f "svpt-livecopy-$CL" >/dev/null 2>&1 || true
  systemctl disable --now "svpt-livecopy-tunnel@$CL" >/dev/null 2>&1 || true
  echo "removed=$CL (data kept in $BASE/$CL)"
  ;;
*) echo "unknown MODE=$MODE"; exit 1 ;;
esac
