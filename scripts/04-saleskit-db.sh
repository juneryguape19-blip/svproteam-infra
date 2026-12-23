#!/bin/bash
# Sales Team Kit: its own database "saleskit" (separate from n8n's own data). Safe to run again.
set -euo pipefail
cd /opt/svpt
PSQL="docker compose exec -T postgres psql -v ON_ERROR_STOP=1 -U n8n"

$PSQL -d n8n -tc "SELECT 1 FROM pg_database WHERE datname='saleskit'" </dev/null | grep -q 1 \
  || $PSQL -d n8n -c "CREATE DATABASE saleskit" </dev/null

$PSQL -d saleskit <<'SQL'
CREATE TABLE IF NOT EXISTS companies (
  id            serial PRIMARY KEY,
  slug          text UNIQUE NOT NULL,          -- short code used in links
  name          text NOT NULL,
  industry      text,
  admin_key     text NOT NULL,                 -- random key for the admin pages
  cutoff_time   time NOT NULL DEFAULT '16:00', -- daily report time (Asia/Manila)
  report_emails text,                          -- comma separated
  form_fields   jsonb NOT NULL DEFAULT '[]',   -- extra application fields per industry
  active        boolean NOT NULL DEFAULT true,
  created_at    timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS agents (
  id          serial PRIMARY KEY,
  company_id  int NOT NULL REFERENCES companies(id),
  code        text UNIQUE NOT NULL,            -- used in the agent's link and QR
  agent_key   text NOT NULL,                   -- random key for the agent dashboard
  name        text NOT NULL,
  phone       text,
  email       text,
  team        text,
  active      boolean NOT NULL DEFAULT true,
  created_at  timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS applications (
  id              serial PRIMARY KEY,
  company_id      int NOT NULL REFERENCES companies(id),
  agent_id        int REFERENCES agents(id),
  source          text NOT NULL CHECK (source IN ('link','manual','photo')),
  applicant_name  text NOT NULL,
  phone           text,
  email           text,
  address         text,
  details         jsonb NOT NULL DEFAULT '{}',
  photo_file      text,                        -- stored on the server, not in the DB
  status          text NOT NULL DEFAULT 'new',
  created_at      timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS applications_company_day ON applications (company_id, created_at);
CREATE INDEX IF NOT EXISTS applications_agent ON applications (agent_id);

CREATE TABLE IF NOT EXISTS report_log (
  id          serial PRIMARY KEY,
  company_id  int NOT NULL REFERENCES companies(id),
  report_day  date NOT NULL,
  rows_sent   int NOT NULL,
  sent_to     text,
  sent_at     timestamptz NOT NULL DEFAULT now(),
  UNIQUE (company_id, report_day)
);
SQL

$PSQL -d saleskit -c "\dt" </dev/null
echo "saleskit database ready"
