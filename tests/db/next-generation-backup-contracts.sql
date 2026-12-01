-- Disposable coverage contract for the next-generation operational backup payload.
-- This verifies snapshot completeness/integrity only; it does not claim a restore drill.
\set ON_ERROR_STOP on

CREATE FUNCTION bakery_next.export_operational_snapshot()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY INVOKER
SET search_path TO ''
AS $body$
DECLARE
  v_data jsonb;
  v_digest text;
  v_counts jsonb;
BEGIN
  IF COALESCE(auth.jwt()->'app_metadata'->>'bakery_role','') <> 'owner' THEN
    RAISE EXCEPTION 'owner only' USING ERRCODE='42501';
  END IF;

  SELECT jsonb_build_object(
    'today_operations',COALESCE((SELECT jsonb_agg(to_jsonb(x) ORDER BY x.business_date) FROM bakery_next.today_operations x),'[]'::jsonb),
    'debt_entries',COALESCE((SELECT jsonb_agg(to_jsonb(x) ORDER BY x.id) FROM bakery_next.debt_entries x),'[]'::jsonb),
    'settings',COALESCE((SELECT jsonb_agg(to_jsonb(x) ORDER BY x.id) FROM bakery_next.settings x),'[]'::jsonb),
    'shops',COALESCE((SELECT jsonb_agg(to_jsonb(x) ORDER BY x.id) FROM bakery_next.shops x),'[]'::jsonb),
    'shop_deliveries',COALESCE((SELECT jsonb_agg(to_jsonb(x) ORDER BY x.id) FROM bakery_next.shop_deliveries x),'[]'::jsonb),
    'shop_payments',COALESCE((SELECT jsonb_agg(to_jsonb(x) ORDER BY x.id) FROM bakery_next.shop_payments x),'[]'::jsonb),
    'shop_audit',COALESCE((SELECT jsonb_agg(to_jsonb(x) ORDER BY x.id) FROM bakery_next.shop_audit x),'[]'::jsonb),
    'attendance',COALESCE((SELECT jsonb_agg(to_jsonb(x) ORDER BY x.business_date,x.worker_id) FROM bakery_next.attendance x),'[]'::jsonb),
    'shift_decisions',COALESCE((SELECT jsonb_agg(to_jsonb(x) ORDER BY x.business_date,x.worker_id) FROM bakery_next.shift_decisions x),'[]'::jsonb),
    'active_shifts',COALESCE((SELECT jsonb_agg(to_jsonb(x) ORDER BY x.business_date) FROM bakery_next.active_shifts x),'[]'::jsonb),
    'handover_requests',COALESCE((SELECT jsonb_agg(to_jsonb(x) ORDER BY x.id) FROM bakery_next.handover_requests x),'[]'::jsonb),
    'handover_acceptances',COALESCE((SELECT jsonb_agg(to_jsonb(x) ORDER BY x.id) FROM bakery_next.handover_acceptances x),'[]'::jsonb),
    'correction_entries',COALESCE((SELECT jsonb_agg(to_jsonb(x) ORDER BY x.id) FROM bakery_next.correction_entries x),'[]'::jsonb)
  ) INTO v_data;

  SELECT jsonb_object_agg(key,jsonb_array_length(value))
    INTO v_counts
  FROM jsonb_each(v_data)
  WHERE jsonb_typeof(value)='array';

  v_digest:=encode(extensions.digest(convert_to(v_data::text,'UTF8'),'sha256'),'hex');
  RETURN jsonb_build_object(
    'format','kawthar-operational-backup',
    'version',2,
    'scope','same-project',
    'source_project_ref','ci-local',
    'data',v_data,
    'integrity',jsonb_build_object('algorithm','sha256','digest',v_digest,'counts',v_counts)
  );
END;
$body$;

REVOKE ALL ON FUNCTION bakery_next.export_operational_snapshot() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION bakery_next.export_operational_snapshot() TO authenticated;

SET ROLE authenticated;
SET request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000013","app_metadata":{"bakery_role":"owner"}}';
DO $$
DECLARE
  v_snapshot jsonb;
  v_data jsonb;
  v_counts jsonb;
  v_digest text;
  v_key text;
BEGIN
  v_snapshot:=bakery_next.export_operational_snapshot();
  IF v_snapshot->>'format'<>'kawthar-operational-backup'
    OR v_snapshot->>'version'<>'2'
    OR v_snapshot->>'scope'<>'same-project'
    OR v_snapshot->>'source_project_ref'<>'ci-local' THEN
    RAISE EXCEPTION 'unsupported operational snapshot envelope';
  END IF;

  v_data:=v_snapshot->'data';
  FOREACH v_key IN ARRAY ARRAY[
    'today_operations','debt_entries','settings','shops','shop_deliveries','shop_payments','shop_audit',
    'attendance','shift_decisions','active_shifts','handover_requests','handover_acceptances','correction_entries'
  ] LOOP
    IF jsonb_typeof(v_data->v_key) IS DISTINCT FROM 'array' THEN
      RAISE EXCEPTION 'operational backup missing array: %',v_key;
    END IF;
  END LOOP;

  IF jsonb_array_length(v_data->'today_operations')<1
    OR jsonb_array_length(v_data->'debt_entries')<1
    OR jsonb_array_length(v_data->'attendance')<2
    OR jsonb_array_length(v_data->'shift_decisions')<2
    OR jsonb_array_length(v_data->'active_shifts')<>1
    OR jsonb_array_length(v_data->'handover_requests')<>1
    OR jsonb_array_length(v_data->'handover_acceptances')<>1
    OR jsonb_array_length(v_data->'shop_deliveries')<1
    OR jsonb_array_length(v_data->'shop_payments')<1
    OR jsonb_array_length(v_data->'shop_audit')<1
    OR jsonb_array_length(v_data->'correction_entries')<1 THEN
    RAISE EXCEPTION 'operational backup omitted populated workflow records';
  END IF;

  SELECT jsonb_object_agg(key,jsonb_array_length(value))
    INTO v_counts
  FROM jsonb_each(v_data)
  WHERE jsonb_typeof(value)='array';
  IF v_snapshot->'integrity'->'counts' IS DISTINCT FROM v_counts THEN
    RAISE EXCEPTION 'operational backup counts mismatch';
  END IF;

  v_digest:=encode(extensions.digest(convert_to(v_data::text,'UTF8'),'sha256'),'hex');
  IF v_snapshot->'integrity'->>'algorithm'<>'sha256'
    OR v_snapshot->'integrity'->>'digest' IS DISTINCT FROM v_digest THEN
    RAISE EXCEPTION 'operational backup checksum mismatch';
  END IF;

  -- A changed record payload must no longer match the original digest.
  v_data:=jsonb_set(v_data,'{active_shifts,0,current_worker_id}',to_jsonb('00000000-0000-4000-8000-000000000013'::text),true);
  v_digest:=encode(extensions.digest(convert_to(v_data::text,'UTF8'),'sha256'),'hex');
  IF v_digest=v_snapshot->'integrity'->>'digest' THEN
    RAISE EXCEPTION 'tampered operational backup retained original checksum';
  END IF;
END $$;
RESET ROLE;
RESET request.jwt.claims;
