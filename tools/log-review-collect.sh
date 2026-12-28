#!/usr/bin/env bash
# Collects the last 24h of problems from a server for the daily log review (read-only).
echo "== containers"
docker ps -a --format '{{.Names}} {{.Status}}' | grep -v restoretest
echo "== restarts"
for c in $(docker ps -q); do n=$(docker inspect -f '{{.Name}} {{.RestartCount}}' $c); echo "$n"; done | sed 's#^/##' | awk '$2>0'
echo "== log problems (last 24h)"
for c in $(docker ps --format '{{.Names}}' | grep -v -e restoretest -e canary); do
  docker logs --since 24h "$c" 2>&1 | grep -iE 'error|fail|fatal|panic|crash|timeout|refused|out of memory|oom|denied|unhealthy' | grep -viE 'level=info|0 errors' | sed -E 's/[0-9]{4}-[0-9]{2}-[0-9]{2}[T ][0-9:.]+Z? ?//; s/"ts":[0-9.]+,?//; s/"duration":[0-9.e-]+,?//; s/,?"request":.*//; s/(remote_ip|ip)[=:" ]+[0-9.]+//g' | cut -c1-220 | sort | uniq -c | sort -rn | head -15 | sed "s#^#[$c] #"
done
echo "== n8n executions (last 24h)"
PG=$(docker ps --format '{{.Names}}' | grep -E 'postgres' | grep -v restoretest | head -1)
if [ -n "$PG" ]; then
  docker exec "$PG" psql -U n8n -d n8n -Atc "select status, count(*) from execution_entity where \"startedAt\" > now() - interval '24 hours' group by status" 2>&1 | head -10
  echo "== top failing workflows"
  docker exec "$PG" psql -U n8n -d n8n -Atc "select w.name, count(*) from execution_entity e join workflow_entity w on w.id=e.\"workflowId\" where e.\"startedAt\" > now() - interval '24 hours' and e.status in ('error','crashed') group by w.name order by 2 desc limit 8" 2>&1 | head -10
fi
echo "== kernel"
journalctl -k --since -24h 2>/dev/null | grep -iE 'oom|killed process|i/o error' | tail -5
echo "== disk"
df -h / | tail -1
echo "== memory"
free -m | awk 'NR==2{print "used_mb="$3" total_mb="$2}'
