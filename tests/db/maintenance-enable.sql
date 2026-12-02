\set ON_ERROR_STOP on
SET ROLE authenticated;
SET request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000013","app_metadata":{"bakery_role":"owner"}}';
SELECT bakery_next.set_maintenance_mode(true);
DO $verify$
DECLARE v_enabled boolean;
BEGIN
  SELECT maintenance_enabled INTO v_enabled
  FROM bakery_next.maintenance_gate WHERE singleton=true;
  IF v_enabled IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'maintenance mode was not enabled after waiting for in-flight writes';
  END IF;
END;
$verify$;
RESET ROLE;
RESET request.jwt.claims;
