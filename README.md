# SVProTeam Development Center

**Founder:** Junery Maaghop · **SVProTeam Software Development Services**, Ormoc City, Philippines

This is where SVProTeam's systems are built and kept. Anyone can check how our managed n8n servers are set up, step by step, and see the history of every change.

| Service | What it is | Status |
|---|---|---|
| Managed n8n servers | Setup, monitoring, backups, live database copy, emergency fixes | Live (scripts in this repository) |
| Lending Kit | Collector app, office dashboard and borrower record link | Live (`site/app`, demo screenshots in `site/demo/lending`) |
| Sales Team Kit | Agent links and QR, application tracker, daily Excel report | Live |
| DLM Document Processing | AI receptionist, payments, staff desk and live form filling | Live |
| Online Sellers Studio, Content Creator Studio | AI agent teams for sellers and creators | In development |

---

## SVProTeam Infra

**Managed n8n automation servers: secure, backed up, monitored, and fixed fast.**

This repository holds the server scripts behind SVProTeam's managed n8n service. Every server we run, our own or a client's, is built and maintained with these scripts, so each one is set up the same tested way.

> No passwords, keys or tokens are stored here. Secrets are generated on the server and never printed.

---

## What a managed server gets

| | |
|---|---|
| **n8n in queue mode** | n8n main + worker, PostgreSQL 16, Redis, Caddy with automatic HTTPS |
| **Hardened by default** | Firewall, brute-force protection, key-only SSH, automatic security updates, log size limits |
| **Backups every 6 hours** | Database dump + workflow export, **encrypted** before leaving the server, stored offsite for 30 days |
| **Weekly restore drill** | The newest offsite backup is restored into an isolated database and compared with the live one, to prove it really works |
| **24/7 monitoring** | Every 5 minutes: services, HTTP health, disk, memory, SSL expiry, backup age, drill result |
| **Outside check** | A second check from outside the server confirms the site is reachable |
| **Emergency fixes** | The client describes the problem and presses a help button; a fix plan is prepared, approved once, run to the end, re-checked, and reported in plain English |
| **Morning status email** | A short daily email in the client's own time zone: is everything running, and what expires soon |

## How it fits together

```
 Client ──► Help button ──► n8n (Tech Team) ──► Diagnosis + fix plan
                                  │                     │
                                  │           Owner approves once      
                                  ▼                     ▼
                         Watch every 5 min      Plan runs on the server
                                  │                     │
                                  └──► Re-check ──► "Fixed" report by email

 Server ──► Encrypted backup every 6h ──► Offsite storage ──► Weekly restore drill
```

## Scripts

Run in order on a fresh Ubuntu server. Every script is safe to run again.

| Script | What it does |
|---|---|
| `00-check.sh` | Read-only check of the server basics |
| `01-base.sh` | Updates, firewall, swap, Docker |
| `02-stack.sh` | n8n (queue mode), PostgreSQL, Redis, Caddy |
| `03-backup.sh` | 6-hourly backups with offsite upload |
| `04`–`09` | Database and pages for our Sales Team Kit and Lending Kit products |
| `10-techteam-test.sh` | Test container used for failure drills |
| `11-techteam-ops.sh` | Health check, service playbooks, weekly restore drill, technical-team access |
| `13-approved-plans.sh` | Runs a whole fix plan after one owner approval; every step logged |
| `14-full-access.sh` | Access that is never lost: key backups, owner break-glass key |
| `15-hardening.sh` | Redis memory setting, Docker log limits, encrypted offsite backups |
| `16-live-copy.sh` | Live copy of the client database on a separate server, updated within seconds |
| `tools/log-review-collect.sh` | Read-only daily log review: restarts, errors, failed workflows, disk and memory |

`templates/` holds the client setup-helper page. `site/` holds static pages and demo screenshots (demo data only).

## A peek at the code

Short excerpts, so you can see how the work is done. The full scripts are in `scripts/` and `tools/`.

**Every database is dumped, then n8n workflows are exported** (`scripts/03-backup.sh`):

```bash
for DB in $(docker compose exec -T postgres psql -U n8n -d n8n -Atc \
    "SELECT datname FROM pg_database WHERE NOT datistemplate AND datname<>'postgres'"); do
  docker compose exec -T postgres pg_dump -U n8n -d "$DB" -Fc > "$OUT/$DB.dump"
done
tar -czf "backups/svpt-$TS.tar.gz" -C backups "$TS"
find backups -name 'svpt-*.tar.gz' -mtime +7 -delete   # 7 days on the server, 30 days offsite
```

**The daily log review counts failed workflows from the last 24 hours** (`tools/log-review-collect.sh`):

```bash
docker exec "$PG" psql -U n8n -d n8n -Atc "
  select w.name, count(*) from execution_entity e
  join workflow_entity w on w.id = e.\"workflowId\"
  where e.\"startedAt\" > now() - interval '24 hours'
    and e.status in ('error','crashed')
  group by w.name order by 2 desc limit 8"
```

The results are written in plain English in the client's morning status email.

## How we build

Every system is designed around how the client's business actually runs: their rules, their process, their team. We build on proven open tools (n8n workflows and PostgreSQL databases), test everything end to end before it goes live, and keep watching it after launch.

## Principles

- **The client owns everything:** their server, their data, their backup keys.
- **Nothing is fixed without an approved plan,** and every action is logged.
- **Backups are not trusted until they are restored,** so they are tested every week.

---

**SVProTeam Software Development Services** · Founder: Junery Maaghop · Ormoc City, Philippines · info@svproteam.com
