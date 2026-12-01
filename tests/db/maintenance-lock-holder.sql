\set ON_ERROR_STOP on
BEGIN;
SET LOCAL ROLE authenticated;
SET LOCAL request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000013","app_metadata":{"bakery_role":"owner"}}';
INSERT INTO bakery_next.correction_entries(
  target_type,target_id,business_date,amount_delta_riyal,reason,created_by
) VALUES (
  'daily_operation','00000000-0000-4000-8000-000000000091',
  (now() AT TIME ZONE 'Africa/Casablanca')::date,1,
  'maintenance concurrency lock rehearsal',auth.uid()
);
SELECT pg_sleep(2);
COMMIT;
