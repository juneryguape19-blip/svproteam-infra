#!/bin/bash
# Lending Kit v2: tables in the "saleskit" database, a limited app role for n8n,
# and the n8n credential "SVPT Lending DB". The password is generated here and
# never printed. Safe to run again (rotates the app password).
set -euo pipefail
cd /opt/svpt
PSQL="docker compose exec -T postgres psql -v ON_ERROR_STOP=1 -q -U n8n"

$PSQL -d n8n -tc "SELECT 1 FROM pg_database WHERE datname='saleskit'" </dev/null | grep -q 1 \
  || $PSQL -d n8n -c "CREATE DATABASE saleskit" </dev/null
echo "database ok"

$PSQL -d saleskit <<'SQL'
CREATE TABLE IF NOT EXISTS lk_companies (
  id            serial PRIMARY KEY,
  slug          text UNIQUE NOT NULL,
  name          text NOT NULL,
  head_limit    int  NOT NULL DEFAULT 500,
  cutoff_time   time NOT NULL DEFAULT '16:00',
  report_emails text NOT NULL DEFAULT '',
  workday_start time NOT NULL DEFAULT '08:00',
  late_grace_min int NOT NULL DEFAULT 0,
  receipt_seq   int  NOT NULL DEFAULT 0,
  rules         jsonb NOT NULL DEFAULT '{"red_delays":3,"yellow_delays":1}',
  active        boolean NOT NULL DEFAULT true,
  created_at    timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS lk_areas (
  id serial PRIMARY KEY,
  company_id int NOT NULL REFERENCES lk_companies(id),
  name text NOT NULL,
  lat double precision, lng double precision, radius_m int NOT NULL DEFAULT 2000,
  active boolean NOT NULL DEFAULT true,
  UNIQUE (company_id, name)
);
CREATE TABLE IF NOT EXISTS lk_users (
  id serial PRIMARY KEY,
  company_id int NOT NULL REFERENCES lk_companies(id),
  role text NOT NULL CHECK (role IN ('owner','admin','supervisor','collector','ci')),
  name text NOT NULL, mobile text, email text,
  title text, rate numeric(12,2),
  area_id int REFERENCES lk_areas(id),
  link_key text UNIQUE NOT NULL,
  active boolean NOT NULL DEFAULT true,
  revoked_at timestamptz, revoked_by int,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS lk_users_company ON lk_users(company_id, role);
CREATE TABLE IF NOT EXISTS lk_sessions (
  token text PRIMARY KEY,
  user_id int NOT NULL REFERENCES lk_users(id),
  kind text NOT NULL CHECK (kind IN ('login_link','session')),
  expires_at timestamptz NOT NULL,
  used_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS lk_borrowers (
  id serial PRIMARY KEY,
  company_id int NOT NULL REFERENCES lk_companies(id),
  name text NOT NULL, mobile text, address text,
  area_id int REFERENCES lk_areas(id),
  link_key text UNIQUE NOT NULL,
  no_signal boolean NOT NULL DEFAULT false,
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active','inactive','handed_over')),
  inactive_since date,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS lk_borrowers_company ON lk_borrowers(company_id, status);
CREATE TABLE IF NOT EXISTS lk_loans (
  id serial PRIMARY KEY,
  company_id int NOT NULL REFERENCES lk_companies(id),
  loan_no text UNIQUE NOT NULL,
  borrower_id int NOT NULL REFERENCES lk_borrowers(id),
  collector_id int REFERENCES lk_users(id),
  principal numeric(12,2) NOT NULL,
  total_payable numeric(12,2) NOT NULL,
  frequency text NOT NULL CHECK (frequency IN ('daily','weekly','semi_monthly','monthly')),
  installment numeric(12,2) NOT NULL,
  start_date date NOT NULL,
  carried_paid numeric(12,2) NOT NULL DEFAULT 0,
  carried_delays int NOT NULL DEFAULT 0,
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active','closed','inactive','handed_over')),
  closed_at date,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS lk_loans_company ON lk_loans(company_id, status, collector_id);
CREATE TABLE IF NOT EXISTS lk_payments (
  id serial PRIMARY KEY,
  company_id int NOT NULL REFERENCES lk_companies(id),
  loan_id int NOT NULL REFERENCES lk_loans(id),
  collector_id int NOT NULL REFERENCES lk_users(id),
  receipt_no text NOT NULL,
  amount numeric(12,2) NOT NULL CHECK (amount > 0),
  paid_at timestamptz NOT NULL,
  received_at timestamptz NOT NULL DEFAULT now(),
  lat double precision, lng double precision, accuracy_m double precision,
  area_id int REFERENCES lk_areas(id),
  gps_status text NOT NULL DEFAULT 'ok' CHECK (gps_status IN ('ok','no_signal')),
  offline_minutes int NOT NULL DEFAULT 0,
  proof_photo text,
  note text,
  status text NOT NULL DEFAULT 'valid' CHECK (status IN ('valid','voided')),
  client_ref text,
  UNIQUE (company_id, receipt_no),
  UNIQUE (company_id, client_ref)
);
CREATE INDEX IF NOT EXISTS lk_payments_day ON lk_payments(company_id, paid_at);
CREATE INDEX IF NOT EXISTS lk_payments_loan ON lk_payments(loan_id);
CREATE TABLE IF NOT EXISTS lk_remits (
  id serial PRIMARY KEY,
  company_id int NOT NULL REFERENCES lk_companies(id),
  collector_id int NOT NULL REFERENCES lk_users(id),
  amount numeric(12,2) NOT NULL,
  remit_date date NOT NULL,
  note text, recorded_by int REFERENCES lk_users(id),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS lk_corrections (
  id serial PRIMARY KEY,
  company_id int NOT NULL REFERENCES lk_companies(id),
  payment_id int NOT NULL REFERENCES lk_payments(id),
  requested_by int NOT NULL REFERENCES lk_users(id),
  reason text NOT NULL,
  new_amount numeric(12,2),
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','approved','rejected')),
  decided_by int REFERENCES lk_users(id), decided_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS lk_applications (
  id serial PRIMARY KEY,
  company_id int NOT NULL REFERENCES lk_companies(id),
  collector_id int REFERENCES lk_users(id),
  ci_id int REFERENCES lk_users(id),
  borrower_id int REFERENCES lk_borrowers(id),
  applicant_name text NOT NULL, mobile text, address text,
  area_id int REFERENCES lk_areas(id),
  amount numeric(12,2), frequency text,
  kind text NOT NULL DEFAULT 'new' CHECK (kind IN ('new','renewal')),
  status text NOT NULL DEFAULT 'for_survey' CHECK (status IN ('for_survey','for_approval','approved','declined','released')),
  notes text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS lk_attendance (
  id serial PRIMARY KEY,
  company_id int NOT NULL REFERENCES lk_companies(id),
  user_id int NOT NULL REFERENCES lk_users(id),
  kind text NOT NULL CHECK (kind IN ('in','lunch_out','lunch_in','break_out','break_in','out')),
  at timestamptz NOT NULL DEFAULT now(),
  lat double precision, lng double precision, accuracy_m double precision,
  in_area boolean,
  gps_status text NOT NULL DEFAULT 'ok' CHECK (gps_status IN ('ok','no_signal'))
);
CREATE INDEX IF NOT EXISTS lk_attendance_day ON lk_attendance(company_id, user_id, at);
CREATE TABLE IF NOT EXISTS lk_leave_requests (
  id serial PRIMARY KEY,
  company_id int NOT NULL REFERENCES lk_companies(id),
  user_id int NOT NULL REFERENCES lk_users(id),
  reason text NOT NULL,
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','approved','rejected')),
  decided_by int REFERENCES lk_users(id), decided_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS lk_targets (
  id serial PRIMARY KEY,
  company_id int NOT NULL REFERENCES lk_companies(id),
  target_date date NOT NULL,
  area_id int REFERENCES lk_areas(id),
  collector_id int REFERENCES lk_users(id),
  amount numeric(12,2) NOT NULL
);
CREATE TABLE IF NOT EXISTS lk_nosignal_zones (
  id serial PRIMARY KEY,
  company_id int NOT NULL REFERENCES lk_companies(id),
  area_id int REFERENCES lk_areas(id),
  name text NOT NULL, lat double precision, lng double precision, notes text,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS lk_handovers (
  id serial PRIMARY KEY,
  company_id int NOT NULL REFERENCES lk_companies(id),
  period text NOT NULL,
  rows_count int NOT NULL DEFAULT 0,
  status text NOT NULL DEFAULT 'sent' CHECK (status IN ('sent','acknowledged','deleted')),
  acknowledged_by text, acknowledged_at timestamptz, deleted_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (company_id, period)
);
CREATE TABLE IF NOT EXISTS lk_audit (
  id bigserial PRIMARY KEY,
  company_id int REFERENCES lk_companies(id),
  actor_id int,
  action text NOT NULL,
  entity text, entity_id text,
  details jsonb NOT NULL DEFAULT '{}',
  at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS lk_audit_company ON lk_audit(company_id, at);
SQL
echo "tables ok"

# App role: only the lk_ tables in saleskit
PW=$(openssl rand -hex 24)
$PSQL -d saleskit <<SQL
DO \$\$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='svpt_app') THEN
    CREATE ROLE svpt_app LOGIN PASSWORD '$PW';
  ELSE
    ALTER ROLE svpt_app WITH LOGIN PASSWORD '$PW';
  END IF;
END \$\$;
REVOKE ALL ON DATABASE n8n FROM svpt_app;
GRANT CONNECT ON DATABASE saleskit TO svpt_app;
GRANT USAGE ON SCHEMA public TO svpt_app;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO svpt_app;
GRANT USAGE, SELECT, UPDATE ON ALL SEQUENCES IN SCHEMA public TO svpt_app;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO svpt_app;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT USAGE, SELECT, UPDATE ON SEQUENCES TO svpt_app;
SQL
echo "app role ok"

# n8n credential, imported inside the container and removed right after
TMP=$(mktemp); chmod 600 "$TMP"
cat > "$TMP" <<JSON
[{"id":"svptLendingDb001","name":"SVPT Lending DB","type":"postgres","data":{"host":"postgres","database":"saleskit","user":"svpt_app","password":"$PW","port":5432,"ssl":"disable","allowUnauthorizedCerts":false}}]
JSON
docker compose exec -T n8n sh -c 'umask 077; cat > /tmp/svpt-cred.json' < "$TMP"
rm -f "$TMP"; unset PW
docker compose exec -T n8n n8n import:credentials --input=/tmp/svpt-cred.json </dev/null >/dev/null 2>&1 && IMPORTED=1 || IMPORTED=0
docker compose exec -T n8n rm -f /tmp/svpt-cred.json </dev/null
[ "$IMPORTED" = 1 ] && echo "n8n credential ok: SVPT Lending DB" || { echo "n8n credential import FAILED"; exit 1; }
echo "DONE"
