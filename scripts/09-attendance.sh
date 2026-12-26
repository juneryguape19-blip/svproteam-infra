#!/bin/bash
# Lending Kit update: GPS attendance (time in / time out) with offline support,
# and the distance from the collector's area. Safe to run again.
set -euo pipefail
cd /opt/svpt
PSQL="docker compose exec -T postgres psql -v ON_ERROR_STOP=1 -q -U n8n -d saleskit"
$PSQL <<'SQL'
ALTER TABLE lk_attendance ADD COLUMN IF NOT EXISTS client_ref text;
ALTER TABLE lk_attendance ADD COLUMN IF NOT EXISTS offline_minutes int NOT NULL DEFAULT 0;
ALTER TABLE lk_attendance ADD COLUMN IF NOT EXISTS distance_m int;
ALTER TABLE lk_attendance ADD COLUMN IF NOT EXISTS recorded_at timestamptz NOT NULL DEFAULT now();
CREATE UNIQUE INDEX IF NOT EXISTS lk_attendance_ref ON lk_attendance(company_id, client_ref);
UPDATE lk_companies SET rules = '{"work_start":"08:00","late_grace_min":15}'::jsonb || rules
 WHERE NOT (rules ? 'work_start');
ALTER TABLE lk_companies ALTER COLUMN rules SET DEFAULT
 '{"red_delays":3,"yellow_delays":1,"daily_days":[1,2,3,4,5,6],"penalty_per_missed":0,"work_start":"08:00","late_grace_min":15}';
GRANT SELECT, INSERT, UPDATE, DELETE ON lk_attendance, lk_areas TO svpt_app;
GRANT USAGE, SELECT, UPDATE ON SEQUENCE lk_attendance_id_seq TO svpt_app;
SQL
echo "update ok"
$PSQL -tc "SELECT 'check: ' || count(*) FROM information_schema.columns WHERE table_name = 'lk_attendance' AND column_name IN ('client_ref','offline_minutes','distance_m','recorded_at')" </dev/null
echo "DONE"
