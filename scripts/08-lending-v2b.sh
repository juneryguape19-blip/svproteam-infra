#!/bin/bash
# Lending Kit v2 update: barangay/purok, schedule rules (Mon-Sat daily by default),
# due-date functions, collector visit reasons and dashboard access requests. Safe to run again.
set -euo pipefail
cd /opt/svpt
PSQL="docker compose exec -T postgres psql -v ON_ERROR_STOP=1 -q -U n8n -d saleskit"
$PSQL <<'SQL'
ALTER TABLE lk_borrowers ADD COLUMN IF NOT EXISTS barangay text;
ALTER TABLE lk_borrowers ADD COLUMN IF NOT EXISTS purok text;
UPDATE lk_companies SET rules = '{"daily_days":[1,2,3,4,5,6],"penalty_per_missed":0}'::jsonb || rules
 WHERE NOT (rules ? 'daily_days');
ALTER TABLE lk_companies ALTER COLUMN rules SET DEFAULT '{"red_delays":3,"yellow_delays":1,"daily_days":[1,2,3,4,5,6],"penalty_per_missed":0}';

-- is a payment due on day d for a loan that started on s?
CREATE OR REPLACE FUNCTION lk_is_due(d date, s date, freq text, days int[]) RETURNS boolean
LANGUAGE sql IMMUTABLE AS $$
  SELECT d > s AND CASE freq
    WHEN 'daily' THEN extract(isodow FROM d)::int = ANY(days)
    WHEN 'weekly' THEN (d - s) % 7 = 0
    WHEN 'semi_monthly' THEN extract(day FROM d) = 15 OR d = (date_trunc('month', d) + interval '1 month - 1 day')::date
    ELSE extract(day FROM d) = LEAST(extract(day FROM s), extract(day FROM (date_trunc('month', d) + interval '1 month - 1 day')))
  END
$$;
-- how many payments were due from the day after the start up to and including day u
CREATE OR REPLACE FUNCTION lk_due_count(s date, freq text, u date, days int[]) RETURNS int
LANGUAGE sql IMMUTABLE AS $$
  SELECT CASE WHEN u <= s THEN 0
    WHEN freq = 'weekly' THEN (u - s) / 7
    ELSE (SELECT count(*)::int FROM generate_series(s + 1, u, interval '1 day') g WHERE lk_is_due(g::date, s, freq, days)) END
$$;

CREATE TABLE IF NOT EXISTS lk_visits (
  id serial PRIMARY KEY,
  company_id int NOT NULL REFERENCES lk_companies(id),
  loan_id int NOT NULL REFERENCES lk_loans(id),
  collector_id int NOT NULL REFERENCES lk_users(id),
  reason text NOT NULL,
  note text,
  promised_date date,
  lat double precision, lng double precision, accuracy_m double precision,
  gps_status text NOT NULL DEFAULT 'ok' CHECK (gps_status IN ('ok','no_signal')),
  at timestamptz NOT NULL DEFAULT now(),
  client_ref text,
  UNIQUE (company_id, client_ref)
);
CREATE INDEX IF NOT EXISTS lk_visits_loan ON lk_visits(loan_id, at);

CREATE TABLE IF NOT EXISTS lk_access_requests (
  id serial PRIMARY KEY,
  company_id int NOT NULL REFERENCES lk_companies(id),
  requested_by int NOT NULL REFERENCES lk_users(id),
  name text NOT NULL,
  email text NOT NULL,
  role text NOT NULL CHECK (role IN ('admin','supervisor')),
  channel text,
  note text,
  token text UNIQUE NOT NULL,
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','approved','declined','expired')),
  created_at timestamptz NOT NULL DEFAULT now(),
  decided_at timestamptz,
  user_id int REFERENCES lk_users(id)
);
CREATE INDEX IF NOT EXISTS lk_payments_loan ON lk_payments(loan_id, status);
CREATE INDEX IF NOT EXISTS lk_loans_collector ON lk_loans(collector_id, status);
GRANT SELECT, INSERT, UPDATE, DELETE ON lk_visits, lk_access_requests TO svpt_app;
GRANT USAGE, SELECT, UPDATE ON SEQUENCE lk_visits_id_seq, lk_access_requests_id_seq TO svpt_app;
GRANT EXECUTE ON FUNCTION lk_is_due(date, date, text, int[]), lk_due_count(date, text, date, int[]) TO svpt_app;
SQL
echo "update ok"
$PSQL -tc "SELECT 'check: ' || lk_due_count('2026-12-01', 'daily', '2026-12-08', '{1,2,3,4,5,6}')" </dev/null
echo "DONE"
