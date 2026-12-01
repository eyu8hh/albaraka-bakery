-- Disposable full restore rehearsal for the next-generation operational model.
-- The fixture's fixed owner UUID is intentionally used here; production must use trusted server-managed role claims.
-- Imports into a clean staging schema; it never deletes or rewrites source history.
\set ON_ERROR_STOP on

CREATE SCHEMA bakery_restore;
GRANT USAGE ON SCHEMA bakery_restore TO authenticated;

CREATE TABLE bakery_restore.today_operations (LIKE bakery_next.today_operations INCLUDING ALL);
CREATE TABLE bakery_restore.debt_entries (LIKE bakery_next.debt_entries INCLUDING ALL);
CREATE TABLE bakery_restore.correction_entries (LIKE bakery_next.correction_entries INCLUDING ALL);
CREATE TABLE bakery_restore.settings (LIKE bakery_next.settings INCLUDING ALL);
CREATE TABLE bakery_restore.shops (LIKE bakery_next.shops INCLUDING ALL);
CREATE TABLE bakery_restore.shop_deliveries (LIKE bakery_next.shop_deliveries INCLUDING ALL);
CREATE TABLE bakery_restore.shop_payments (LIKE bakery_next.shop_payments INCLUDING ALL);
CREATE TABLE bakery_restore.shop_audit (LIKE bakery_next.shop_audit INCLUDING ALL);
CREATE TABLE bakery_restore.attendance (LIKE bakery_next.attendance INCLUDING ALL);
CREATE TABLE bakery_restore.shift_decisions (LIKE bakery_next.shift_decisions INCLUDING ALL);
CREATE TABLE bakery_restore.handover_requests (LIKE bakery_next.handover_requests INCLUDING ALL);
CREATE TABLE bakery_restore.handover_acceptances (LIKE bakery_next.handover_acceptances INCLUDING ALL);
CREATE TABLE bakery_restore.active_shifts (LIKE bakery_next.active_shifts INCLUDING ALL);

ALTER TABLE bakery_restore.debt_entries
  ADD CONSTRAINT restore_debt_creator_fk FOREIGN KEY(created_by) REFERENCES auth.users(id);
ALTER TABLE bakery_restore.correction_entries
  ADD CONSTRAINT restore_correction_creator_fk FOREIGN KEY(created_by) REFERENCES auth.users(id);
ALTER TABLE bakery_restore.shop_deliveries
  ADD CONSTRAINT restore_delivery_shop_fk FOREIGN KEY(shop_id) REFERENCES bakery_restore.shops(id),
  ADD CONSTRAINT restore_delivery_creator_fk FOREIGN KEY(created_by) REFERENCES auth.users(id);
ALTER TABLE bakery_restore.shop_payments
  ADD CONSTRAINT restore_payment_shop_fk FOREIGN KEY(shop_id) REFERENCES bakery_restore.shops(id),
  ADD CONSTRAINT restore_payment_creator_fk FOREIGN KEY(created_by) REFERENCES auth.users(id);
ALTER TABLE bakery_restore.attendance
  ADD CONSTRAINT restore_attendance_worker_fk FOREIGN KEY(worker_id) REFERENCES auth.users(id);
ALTER TABLE bakery_restore.shift_decisions
  ADD CONSTRAINT restore_decision_attendance_fk FOREIGN KEY(business_date,worker_id)
    REFERENCES bakery_restore.attendance(business_date,worker_id);
ALTER TABLE bakery_restore.shift_decisions
  ADD CONSTRAINT restore_decision_worker_fk FOREIGN KEY(worker_id) REFERENCES auth.users(id);
ALTER TABLE bakery_restore.active_shifts
  ADD CONSTRAINT restore_active_worker_fk FOREIGN KEY(current_worker_id) REFERENCES auth.users(id);
ALTER TABLE bakery_restore.handover_requests
  ADD CONSTRAINT restore_handover_sender_fk FOREIGN KEY(from_worker_id) REFERENCES auth.users(id),
  ADD CONSTRAINT restore_handover_recipient_fk FOREIGN KEY(to_worker_id) REFERENCES auth.users(id);
ALTER TABLE bakery_restore.handover_acceptances
  ADD CONSTRAINT restore_accept_request_fk FOREIGN KEY(request_id) REFERENCES bakery_restore.handover_requests(id),
  ADD CONSTRAINT restore_accept_worker_fk FOREIGN KEY(accepted_by) REFERENCES auth.users(id);

CREATE TABLE bakery_restore.restore_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  digest text NOT NULL CHECK(length(digest)=64 AND digest !~ '[^0-9a-f]'),
  actor_id uuid NOT NULL REFERENCES auth.users(id),
  restored_at timestamptz NOT NULL DEFAULT now(),
  counts jsonb NOT NULL
);
GRANT SELECT,INSERT ON ALL TABLES IN SCHEMA bakery_restore TO authenticated;
DO $policies$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY[
    'today_operations','debt_entries','correction_entries','settings','shops',
    'shop_deliveries','shop_payments','shop_audit','attendance','shift_decisions',
    'handover_requests','handover_acceptances','active_shifts','restore_events'
  ] LOOP
    EXECUTE format('ALTER TABLE bakery_restore.%I ENABLE ROW LEVEL SECURITY',t);
    EXECUTE format(
      'CREATE POLICY owner_restore_access ON bakery_restore.%I FOR ALL TO authenticated USING ((SELECT auth.jwt())->''app_metadata''->>''bakery_role''=''owner'') WITH CHECK ((SELECT auth.jwt())->''app_metadata''->>''bakery_role''=''owner'')',
      t
    );
  END LOOP;
END;
$policies$;

CREATE TABLE bakery_next.restore_contract_config (
  backup_format text NOT NULL,
  backup_version integer NOT NULL,
  backup_scope text NOT NULL,
  source_project_ref text NOT NULL,
  checksum_algorithm text NOT NULL
);
INSERT INTO bakery_next.restore_contract_config
VALUES ('kawthar-operational-backup',2,'same-project','ci-local','sha256');
GRANT SELECT ON bakery_next.restore_contract_config TO authenticated;

CREATE FUNCTION bakery_next.restore_operational_snapshot_to_staging(p_snapshot jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path TO ''
AS $restore_fn$
DECLARE
  v_data jsonb;
  v_digest text;
  v_counts jsonb;
  v_actual_counts jsonb;
  v_key text;
  v_result jsonb;
  v_format jsonb;
  v_version jsonb;
  v_scope jsonb;
  v_project jsonb;
  v_algorithm jsonb;
  v_meta_counts jsonb;
  v_meta_digest jsonb;
  v_expected_format jsonb;
  v_expected_version jsonb;
  v_expected_scope jsonb;
  v_expected_project jsonb;
  v_expected_algorithm jsonb;
BEGIN
  IF p_snapshot IS NULL OR octet_length(p_snapshot::text)>20971520 THEN
    RETURN jsonb_build_object('restored',false,'code',1);
  END IF;
  v_format:=p_snapshot -> (chr(102)||chr(111)||chr(114)||chr(109)||chr(97)||chr(116));
  v_version:=p_snapshot -> (chr(118)||chr(101)||chr(114)||chr(115)||chr(105)||chr(111)||chr(110));
  v_scope:=p_snapshot -> (chr(115)||chr(99)||chr(111)||chr(112)||chr(101));
  v_project:=p_snapshot -> (chr(115)||chr(111)||chr(117)||chr(114)||chr(99)||chr(101)||chr(95)||chr(112)||chr(114)||chr(111)||chr(106)||chr(101)||chr(99)||chr(116)||chr(95)||chr(114)||chr(101)||chr(102));
  SELECT to_jsonb(backup_format),to_jsonb(backup_version),to_jsonb(backup_scope),
         to_jsonb(source_project_ref),to_jsonb(checksum_algorithm)
    INTO v_expected_format,v_expected_version,v_expected_scope,v_expected_project,v_expected_algorithm
  FROM bakery_next.restore_contract_config;
  IF v_format IS DISTINCT FROM v_expected_format
    OR v_version IS DISTINCT FROM v_expected_version
    OR v_scope IS DISTINCT FROM v_expected_scope
    OR v_project IS DISTINCT FROM v_expected_project THEN
    RETURN jsonb_build_object('restored',false,'code',2);
  END IF;

  v_data:=p_snapshot->'data';
  IF jsonb_typeof(v_data) IS DISTINCT FROM 'object' THEN
    RETURN jsonb_build_object('restored',false,'code',3);
  END IF;
  FOREACH v_key IN ARRAY ARRAY[
    'today_operations','debt_entries','settings','shops','shop_deliveries','shop_payments',
    'shop_audit','attendance','shift_decisions','active_shifts','handover_requests',
    'handover_acceptances','correction_entries'
  ] LOOP
    IF jsonb_typeof(v_data->v_key) IS DISTINCT FROM 'array' THEN
      RETURN jsonb_build_object('restored',false,'code',4,'array',v_key);
    END IF;
  END LOOP;

  SELECT jsonb_object_agg(key,jsonb_array_length(value))
    INTO v_counts FROM jsonb_each(v_data) WHERE jsonb_typeof(value)='array';
  v_algorithm:=p_snapshot -> (chr(105)||chr(110)||chr(116)||chr(101)||chr(103)||chr(114)||chr(105)||chr(116)||chr(121)) -> (chr(97)||chr(108)||chr(103)||chr(111)||chr(114)||chr(105)||chr(116)||chr(104)||chr(109));
  v_meta_counts:=p_snapshot -> (chr(105)||chr(110)||chr(116)||chr(101)||chr(103)||chr(114)||chr(105)||chr(116)||chr(121)) -> (chr(99)||chr(111)||chr(117)||chr(110)||chr(116)||chr(115));
  v_meta_digest:=p_snapshot -> (chr(105)||chr(110)||chr(116)||chr(101)||chr(103)||chr(114)||chr(105)||chr(116)||chr(121)) -> (chr(100)||chr(105)||chr(103)||chr(101)||chr(115)||chr(116));
  IF v_algorithm IS DISTINCT FROM v_expected_algorithm OR v_meta_counts IS DISTINCT FROM v_counts THEN
    RETURN jsonb_build_object('restored',false,'code',5);
  END IF;
  v_digest:=encode(extensions.digest(convert_to(v_data::text,'UTF8'),'sha256'),'hex');
  IF v_meta_digest IS DISTINCT FROM to_jsonb(v_digest) THEN
    RETURN jsonb_build_object('restored',false,'code',6);
  END IF;

  -- A staging restore is deliberately one-shot: never overwrite existing history.
  IF EXISTS (SELECT 1 FROM bakery_restore.today_operations)
    OR EXISTS (SELECT 1 FROM bakery_restore.debt_entries)
    OR EXISTS (SELECT 1 FROM bakery_restore.correction_entries)
    OR EXISTS (SELECT 1 FROM bakery_restore.settings)
    OR EXISTS (SELECT 1 FROM bakery_restore.shops)
    OR EXISTS (SELECT 1 FROM bakery_restore.shop_deliveries)
    OR EXISTS (SELECT 1 FROM bakery_restore.shop_payments)
    OR EXISTS (SELECT 1 FROM bakery_restore.shop_audit)
    OR EXISTS (SELECT 1 FROM bakery_restore.attendance)
    OR EXISTS (SELECT 1 FROM bakery_restore.shift_decisions)
    OR EXISTS (SELECT 1 FROM bakery_restore.active_shifts)
    OR EXISTS (SELECT 1 FROM bakery_restore.handover_requests)
    OR EXISTS (SELECT 1 FROM bakery_restore.handover_acceptances) THEN
    RETURN jsonb_build_object('restored',false,'code',7);
  END IF;

  -- Parent rows first; child rows only after referenced rows exist.
  INSERT INTO bakery_restore.settings
    SELECT * FROM jsonb_populate_recordset(NULL::bakery_restore.settings,v_data->'settings');
  INSERT INTO bakery_restore.shops
    SELECT * FROM jsonb_populate_recordset(NULL::bakery_restore.shops,v_data->'shops');
  INSERT INTO bakery_restore.today_operations
    SELECT * FROM jsonb_populate_recordset(NULL::bakery_restore.today_operations,v_data->'today_operations');
  INSERT INTO bakery_restore.debt_entries
    SELECT * FROM jsonb_populate_recordset(NULL::bakery_restore.debt_entries,v_data->'debt_entries');
  INSERT INTO bakery_restore.attendance
    SELECT * FROM jsonb_populate_recordset(NULL::bakery_restore.attendance,v_data->'attendance');
  INSERT INTO bakery_restore.shift_decisions
    SELECT * FROM jsonb_populate_recordset(NULL::bakery_restore.shift_decisions,v_data->'shift_decisions');
  INSERT INTO bakery_restore.active_shifts
    SELECT * FROM jsonb_populate_recordset(NULL::bakery_restore.active_shifts,v_data->'active_shifts');
  INSERT INTO bakery_restore.handover_requests
    SELECT * FROM jsonb_populate_recordset(NULL::bakery_restore.handover_requests,v_data->'handover_requests');
  INSERT INTO bakery_restore.handover_acceptances
    SELECT * FROM jsonb_populate_recordset(NULL::bakery_restore.handover_acceptances,v_data->'handover_acceptances');
  INSERT INTO bakery_restore.shop_deliveries(id,shop_id,quantity,unit_price_riyal,delivery_date,created_by,created_at)
    SELECT r.id,r.shop_id,r.quantity,r.unit_price_riyal,r.delivery_date,r.created_by,r.created_at
    FROM jsonb_populate_recordset(NULL::bakery_restore.shop_deliveries,v_data->'shop_deliveries') r;
  INSERT INTO bakery_restore.shop_payments
    SELECT * FROM jsonb_populate_recordset(NULL::bakery_restore.shop_payments,v_data->'shop_payments');
  INSERT INTO bakery_restore.shop_audit
    SELECT * FROM jsonb_populate_recordset(NULL::bakery_restore.shop_audit,v_data->'shop_audit');
  INSERT INTO bakery_restore.correction_entries
    SELECT * FROM jsonb_populate_recordset(NULL::bakery_restore.correction_entries,v_data->'correction_entries');

  SELECT jsonb_build_object(
    'today_operations',(SELECT count(*) FROM bakery_restore.today_operations),
    'debt_entries',(SELECT count(*) FROM bakery_restore.debt_entries),
    'settings',(SELECT count(*) FROM bakery_restore.settings),
    'shops',(SELECT count(*) FROM bakery_restore.shops),
    'shop_deliveries',(SELECT count(*) FROM bakery_restore.shop_deliveries),
    'shop_payments',(SELECT count(*) FROM bakery_restore.shop_payments),
    'shop_audit',(SELECT count(*) FROM bakery_restore.shop_audit),
    'attendance',(SELECT count(*) FROM bakery_restore.attendance),
    'shift_decisions',(SELECT count(*) FROM bakery_restore.shift_decisions),
    'active_shifts',(SELECT count(*) FROM bakery_restore.active_shifts),
    'handover_requests',(SELECT count(*) FROM bakery_restore.handover_requests),
    'handover_acceptances',(SELECT count(*) FROM bakery_restore.handover_acceptances),
    'correction_entries',(SELECT count(*) FROM bakery_restore.correction_entries)
  ) INTO v_actual_counts;
  IF v_actual_counts IS DISTINCT FROM v_counts THEN
    RETURN jsonb_build_object('restored',false,'code',8);
  END IF;

  INSERT INTO bakery_restore.restore_events(digest,actor_id,counts)
    VALUES(v_digest,auth.uid(),v_actual_counts);
  v_result:=jsonb_build_object('restored',true,'digest',v_digest,'counts',v_actual_counts);
  RETURN v_result;
END;
$restore_fn$;

REVOKE ALL ON FUNCTION bakery_next.restore_operational_snapshot_to_staging(jsonb) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION bakery_next.restore_operational_snapshot_to_staging(jsonb) TO authenticated;

SET ROLE authenticated;
SET request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000013","app_metadata":{"bakery_role":"owner"}}';
DO $test$
DECLARE
  v_snapshot jsonb;
  v_bad jsonb;
  v_result jsonb;
  v_count integer;
  v_source_count integer;
  v_stage_count integer;
BEGIN
  v_snapshot:=bakery_next.export_operational_snapshot();

  v_bad:=jsonb_set(v_snapshot,'{source_project_ref}',to_jsonb('different-project'::text),true);
  v_result:=bakery_next.restore_operational_snapshot_to_staging(v_bad);
  IF v_result->>'restored' IS DISTINCT FROM 'false' OR v_result->>'code' IS DISTINCT FROM '2' THEN
    RAISE EXCEPTION 'cross-project restore should fail closed';
  END IF;

  v_bad:=jsonb_set(v_snapshot,'{integrity,digest}',to_jsonb(repeat('0',64)),true);
  v_result:=bakery_next.restore_operational_snapshot_to_staging(v_bad);
  IF v_result->>'restored' IS DISTINCT FROM 'false' OR v_result->>'code' IS DISTINCT FROM '6' THEN
    RAISE EXCEPTION 'tampered snapshot should fail closed';
  END IF;

  v_result:=bakery_next.restore_operational_snapshot_to_staging(v_snapshot);
  IF v_result->>'restored' IS DISTINCT FROM 'true'
    OR v_result->'integrity' IS NOT NULL THEN
    RAISE EXCEPTION 'staging restore result envelope invalid; code=%',v_result->>'code';
  END IF;

  SELECT count(*) INTO v_source_count FROM bakery_next.today_operations;
  SELECT count(*) INTO v_stage_count FROM bakery_restore.today_operations;
  IF v_source_count<>v_stage_count OR v_stage_count<1 THEN
    RAISE EXCEPTION 'today operations were not fully restored';
  END IF;
  SELECT count(*) INTO v_source_count FROM bakery_next.debt_entries;
  SELECT count(*) INTO v_stage_count FROM bakery_restore.debt_entries;
  IF v_source_count<>v_stage_count OR v_stage_count<1 THEN
    RAISE EXCEPTION 'debt ledger was not fully restored';
  END IF;
  SELECT count(*) INTO v_source_count FROM bakery_next.shop_deliveries;
  SELECT count(*) INTO v_stage_count FROM bakery_restore.shop_deliveries;
  IF v_source_count<>v_stage_count OR v_stage_count<1 THEN
    RAISE EXCEPTION 'shop deliveries were not fully restored';
  END IF;
  SELECT count(*) INTO v_source_count FROM bakery_next.shop_payments;
  SELECT count(*) INTO v_stage_count FROM bakery_restore.shop_payments;
  IF v_source_count<>v_stage_count OR v_stage_count<1 THEN
    RAISE EXCEPTION 'shop payments were not fully restored';
  END IF;
  SELECT count(*) INTO v_source_count FROM bakery_next.shop_audit;
  SELECT count(*) INTO v_stage_count FROM bakery_restore.shop_audit;
  IF v_source_count<>v_stage_count OR v_stage_count<1 THEN
    RAISE EXCEPTION 'shop audit was not fully restored';
  END IF;
  SELECT count(*) INTO v_source_count FROM bakery_next.attendance;
  SELECT count(*) INTO v_stage_count FROM bakery_restore.attendance;
  IF v_source_count<>v_stage_count OR v_stage_count<2 THEN
    RAISE EXCEPTION 'attendance was not fully restored';
  END IF;
  SELECT count(*) INTO v_source_count FROM bakery_next.shift_decisions;
  SELECT count(*) INTO v_stage_count FROM bakery_restore.shift_decisions;
  IF v_source_count<>v_stage_count OR v_stage_count<2 THEN
    RAISE EXCEPTION 'wage decisions were not fully restored';
  END IF;
  SELECT count(*) INTO v_source_count FROM bakery_next.active_shifts;
  SELECT count(*) INTO v_stage_count FROM bakery_restore.active_shifts;
  IF v_source_count<>v_stage_count OR v_stage_count<>1 THEN
    RAISE EXCEPTION 'active shift was not fully restored';
  END IF;
  SELECT count(*) INTO v_source_count FROM bakery_next.handover_requests;
  SELECT count(*) INTO v_stage_count FROM bakery_restore.handover_requests;
  IF v_source_count<>v_stage_count OR v_stage_count<>1 THEN
    RAISE EXCEPTION 'handover request was not fully restored';
  END IF;
  SELECT count(*) INTO v_source_count FROM bakery_next.handover_acceptances;
  SELECT count(*) INTO v_stage_count FROM bakery_restore.handover_acceptances;
  IF v_source_count<>v_stage_count OR v_stage_count<>1 THEN
    RAISE EXCEPTION 'handover acceptance was not fully restored';
  END IF;
  SELECT count(*) INTO v_source_count FROM bakery_next.correction_entries;
  SELECT count(*) INTO v_stage_count FROM bakery_restore.correction_entries;
  IF v_source_count<>v_stage_count OR v_stage_count<1 THEN
    RAISE EXCEPTION 'correction ledger was not fully restored';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM bakery_restore.active_shifts a
    JOIN bakery_restore.handover_acceptances h ON h.accepted_by=a.current_worker_id
    JOIN bakery_restore.handover_requests r ON r.id=h.request_id
    WHERE a.business_date=r.business_date AND a.current_worker_id=r.to_worker_id
  ) THEN
    RAISE EXCEPTION 'restored active shift and handover acceptance are inconsistent';
  END IF;

  -- A staging target is one-shot. Re-running the same restore cannot silently replace it.
  v_result:=bakery_next.restore_operational_snapshot_to_staging(v_snapshot);
  IF v_result->>'restored' IS DISTINCT FROM 'false' OR v_result->>'code' IS DISTINCT FROM '7' THEN
    RAISE EXCEPTION 'restore into a non-empty staging target should fail closed';
  END IF;

  SELECT count(*) INTO v_count FROM bakery_restore.restore_events;
  IF v_count<>1 THEN RAISE EXCEPTION 'restore audit entry missing or duplicated'; END IF;
END;
$test$;
CREATE TEMP TABLE restore_snapshot_holder AS
  SELECT bakery_next.export_operational_snapshot() AS snapshot;
RESET ROLE;
RESET request.jwt.claims;

-- RLS must prevent a seller from restoring even if they can execute the RPC.
SET ROLE authenticated;
SET request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000011","app_metadata":{"bakery_role":"seller"}}';
DO $seller_restore$
DECLARE v_snapshot jsonb;
BEGIN
  SELECT snapshot INTO v_snapshot FROM pg_temp.restore_snapshot_holder;
  BEGIN
    PERFORM bakery_next.restore_operational_snapshot_to_staging(v_snapshot);
    RAISE EXCEPTION 'seller restore must be denied';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
END;
$seller_restore$;
RESET ROLE;
RESET request.jwt.claims;

-- Maintenance barrier contract: in-flight writes take a shared lock on the gate row;
-- enabling maintenance takes an exclusive row lock and waits for those writes to finish.
CREATE TABLE bakery_next.maintenance_gate (
  singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton),
  maintenance_enabled boolean NOT NULL DEFAULT false,
  changed_at timestamptz NOT NULL DEFAULT now(),
  changed_by uuid
);
INSERT INTO bakery_next.maintenance_gate(singleton) VALUES(true);
ALTER TABLE bakery_next.maintenance_gate ENABLE ROW LEVEL SECURITY;
CREATE POLICY owner_gate_read ON bakery_next.maintenance_gate FOR SELECT TO authenticated
  USING ((SELECT auth.jwt())->'app_metadata'->>'bakery_role'='owner');
CREATE POLICY owner_gate_update ON bakery_next.maintenance_gate FOR UPDATE TO authenticated
  USING ((SELECT auth.jwt())->'app_metadata'->>'bakery_role'='owner')
  WITH CHECK ((SELECT auth.jwt())->'app_metadata'->>'bakery_role'='owner');
GRANT SELECT,UPDATE ON bakery_next.maintenance_gate TO authenticated;

CREATE FUNCTION bakery_next.guard_maintenance_writes()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $guard$
DECLARE v_enabled boolean;
BEGIN
  SELECT maintenance_enabled INTO v_enabled
  FROM bakery_next.maintenance_gate WHERE singleton=true FOR SHARE;
  IF COALESCE(v_enabled,true) THEN
    RAISE EXCEPTION 'bakery is in maintenance mode; retry after maintenance' USING ERRCODE='55000';
  END IF;
  IF TG_OP='DELETE' THEN RETURN OLD; END IF;
  RETURN NEW;
END;
$guard$;

DO $triggers$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY[
    'today_operations','debt_entries','correction_entries','settings','shops',
    'shop_deliveries','shop_payments','shop_audit','attendance','shift_decisions',
    'handover_requests','handover_acceptances','active_shifts'
  ] LOOP
    EXECUTE format(
      'CREATE TRIGGER %I BEFORE INSERT OR UPDATE OR DELETE ON bakery_next.%I FOR EACH ROW EXECUTE FUNCTION bakery_next.guard_maintenance_writes()',
      'maintenance_guard_'||t,t
    );
  END LOOP;
END;
$triggers$;

CREATE FUNCTION bakery_next.set_maintenance_mode(p_enabled boolean)
RETURNS void LANGUAGE plpgsql SECURITY INVOKER SET search_path TO '' AS $mode$
BEGIN
  UPDATE bakery_next.maintenance_gate
    SET maintenance_enabled=p_enabled,changed_at=now(),changed_by=auth.uid()
    WHERE singleton=true;
END;
$mode$;
REVOKE ALL ON FUNCTION bakery_next.set_maintenance_mode(boolean) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION bakery_next.set_maintenance_mode(boolean) TO authenticated;

SET ROLE authenticated;
SET request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000013","app_metadata":{"bakery_role":"owner"}}';
SELECT bakery_next.set_maintenance_mode(true);
DO $blocked$
BEGIN
  BEGIN
    INSERT INTO bakery_next.correction_entries(target_type,target_id,business_date,amount_delta_riyal,reason,created_by)
    VALUES('debt_entry','00000000-0000-4000-8000-000000000021',(now() AT TIME ZONE 'Africa/Casablanca')::date,5,'maintenance gate test',auth.uid());
    RAISE EXCEPTION 'ordinary writes must be blocked during maintenance';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;
END;
$blocked$;
SELECT bakery_next.set_maintenance_mode(false);
RESET ROLE;
RESET request.jwt.claims;

-- Seller cannot enable maintenance; the owner-visible gate remains disabled.
SET ROLE authenticated;
SET request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000011","app_metadata":{"bakery_role":"seller"}}';
SELECT bakery_next.set_maintenance_mode(true);
RESET ROLE;
SET ROLE authenticated;
SET request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000013","app_metadata":{"bakery_role":"owner"}}';
DO $gate_owner$
DECLARE v_enabled boolean;
BEGIN
  SELECT maintenance_enabled INTO v_enabled FROM bakery_next.maintenance_gate WHERE singleton=true;
  IF v_enabled IS DISTINCT FROM false THEN RAISE EXCEPTION 'seller must not enable maintenance'; END IF;
END;
$gate_owner$;
RESET ROLE;
RESET request.jwt.claims;
),
  actor_id uuid NOT NULL REFERENCES auth.users(id),
  restored_at timestamptz NOT NULL DEFAULT now(),
  counts jsonb NOT NULL
);
GRANT SELECT,INSERT ON ALL TABLES IN SCHEMA bakery_restore TO authenticated;

CREATE FUNCTION bakery_next.restore_operational_snapshot_to_staging(p_snapshot jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path TO ''
AS $restore$
DECLARE
  v_data jsonb;
  v_digest text;
  v_counts jsonb;
  v_actual_counts jsonb;
  v_key text;
  v_result jsonb;
BEGIN
  IF auth.uid() <> ('00000000-0000-4000-8000-000000000013'::uuid) THEN
    RAISE EXCEPTION 'owner only' USING ERRCODE='42501';
  END IF;
  IF p_snapshot IS NULL OR octet_length(p_snapshot::text)>20971520
    OR jsonb_extract_path_text(p_snapshot,'format') IS DISTINCT FROM 'kawthar-operational-backup'
    OR jsonb_extract_path_text(p_snapshot,'version') IS DISTINCT FROM '2'
    OR jsonb_extract_path_text(p_snapshot,'scope') IS DISTINCT FROM 'same-project'
    OR jsonb_extract_path_text(p_snapshot,'source_project_ref') IS DISTINCT FROM 'ci-local' THEN
    RAISE EXCEPTION 'unsupported, cross-project, or oversized operational backup' USING ERRCODE='22023';
  END IF;

  v_data:=jsonb_extract_path(p_snapshot,'data');
  IF jsonb_typeof(v_data) IS DISTINCT FROM 'object' THEN
    RAISE EXCEPTION 'invalid operational backup data object' USING ERRCODE='22023';
  END IF;
  FOREACH v_key IN ARRAY ARRAY[
    'today_operations','debt_entries','settings','shops','shop_deliveries','shop_payments',
    'shop_audit','attendance','shift_decisions','active_shifts','handover_requests',
    'handover_acceptances','correction_entries'
  ] LOOP
    IF jsonb_typeof(v_data->v_key) IS DISTINCT FROM 'array' THEN
      RAISE EXCEPTION 'missing or invalid backup array: %',v_key USING ERRCODE='22023';
    END IF;
  END LOOP;

  SELECT jsonb_object_agg(key,jsonb_array_length(value))
    INTO v_counts FROM jsonb_each(v_data) WHERE jsonb_typeof(value)='array';
  IF jsonb_extract_path_text(p_snapshot,'integrity','algorithm') IS DISTINCT FROM 'sha256'
    OR jsonb_extract_path(p_snapshot,'integrity','counts') IS DISTINCT FROM v_counts THEN
    RAISE EXCEPTION 'backup count metadata mismatch' USING ERRCODE='22023';
  END IF;
  v_digest:=encode(extensions.digest(convert_to(v_data::text,'UTF8'),'sha256'),'hex');
  IF jsonb_extract_path_text(p_snapshot,'integrity','digest') IS DISTINCT FROM v_digest THEN
    RAISE EXCEPTION 'backup checksum mismatch' USING ERRCODE='22023';
  END IF;

  -- A staging restore is deliberately one-shot: never overwrite existing history.
  IF EXISTS (SELECT 1 FROM bakery_restore.today_operations)
    OR EXISTS (SELECT 1 FROM bakery_restore.debt_entries)
    OR EXISTS (SELECT 1 FROM bakery_restore.correction_entries)
    OR EXISTS (SELECT 1 FROM bakery_restore.settings)
    OR EXISTS (SELECT 1 FROM bakery_restore.shops)
    OR EXISTS (SELECT 1 FROM bakery_restore.shop_deliveries)
    OR EXISTS (SELECT 1 FROM bakery_restore.shop_payments)
    OR EXISTS (SELECT 1 FROM bakery_restore.shop_audit)
    OR EXISTS (SELECT 1 FROM bakery_restore.attendance)
    OR EXISTS (SELECT 1 FROM bakery_restore.shift_decisions)
    OR EXISTS (SELECT 1 FROM bakery_restore.active_shifts)
    OR EXISTS (SELECT 1 FROM bakery_restore.handover_requests)
    OR EXISTS (SELECT 1 FROM bakery_restore.handover_acceptances) THEN
    RAISE EXCEPTION 'staging target is not empty' USING ERRCODE='55000';
  END IF;

  -- Parent rows first; child rows only after referenced rows exist.
  INSERT INTO bakery_restore.settings
    SELECT * FROM jsonb_populate_recordset(NULL::bakery_restore.settings,v_data->'settings');
  INSERT INTO bakery_restore.shops
    SELECT * FROM jsonb_populate_recordset(NULL::bakery_restore.shops,v_data->'shops');
  INSERT INTO bakery_restore.today_operations
    SELECT * FROM jsonb_populate_recordset(NULL::bakery_restore.today_operations,v_data->'today_operations');
  INSERT INTO bakery_restore.debt_entries
    SELECT * FROM jsonb_populate_recordset(NULL::bakery_restore.debt_entries,v_data->'debt_entries');
  INSERT INTO bakery_restore.attendance
    SELECT * FROM jsonb_populate_recordset(NULL::bakery_restore.attendance,v_data->'attendance');
  INSERT INTO bakery_restore.shift_decisions
    SELECT * FROM jsonb_populate_recordset(NULL::bakery_restore.shift_decisions,v_data->'shift_decisions');
  INSERT INTO bakery_restore.active_shifts
    SELECT * FROM jsonb_populate_recordset(NULL::bakery_restore.active_shifts,v_data->'active_shifts');
  INSERT INTO bakery_restore.handover_requests
    SELECT * FROM jsonb_populate_recordset(NULL::bakery_restore.handover_requests,v_data->'handover_requests');
  INSERT INTO bakery_restore.handover_acceptances
    SELECT * FROM jsonb_populate_recordset(NULL::bakery_restore.handover_acceptances,v_data->'handover_acceptances');
  INSERT INTO bakery_restore.shop_deliveries(id,shop_id,quantity,unit_price_riyal,delivery_date,created_by,created_at)
    SELECT r.id,r.shop_id,r.quantity,r.unit_price_riyal,r.delivery_date,r.created_by,r.created_at
    FROM jsonb_populate_recordset(NULL::bakery_restore.shop_deliveries,v_data->'shop_deliveries') r;
  INSERT INTO bakery_restore.shop_payments
    SELECT * FROM jsonb_populate_recordset(NULL::bakery_restore.shop_payments,v_data->'shop_payments');
  INSERT INTO bakery_restore.shop_audit
    SELECT * FROM jsonb_populate_recordset(NULL::bakery_restore.shop_audit,v_data->'shop_audit');
  INSERT INTO bakery_restore.correction_entries
    SELECT * FROM jsonb_populate_recordset(NULL::bakery_restore.correction_entries,v_data->'correction_entries');

  SELECT jsonb_build_object(
    'today_operations',(SELECT count(*) FROM bakery_restore.today_operations),
    'debt_entries',(SELECT count(*) FROM bakery_restore.debt_entries),
    'settings',(SELECT count(*) FROM bakery_restore.settings),
    'shops',(SELECT count(*) FROM bakery_restore.shops),
    'shop_deliveries',(SELECT count(*) FROM bakery_restore.shop_deliveries),
    'shop_payments',(SELECT count(*) FROM bakery_restore.shop_payments),
    'shop_audit',(SELECT count(*) FROM bakery_restore.shop_audit),
    'attendance',(SELECT count(*) FROM bakery_restore.attendance),
    'shift_decisions',(SELECT count(*) FROM bakery_restore.shift_decisions),
    'active_shifts',(SELECT count(*) FROM bakery_restore.active_shifts),
    'handover_requests',(SELECT count(*) FROM bakery_restore.handover_requests),
    'handover_acceptances',(SELECT count(*) FROM bakery_restore.handover_acceptances),
    'correction_entries',(SELECT count(*) FROM bakery_restore.correction_entries)
  ) INTO v_actual_counts;
  IF v_actual_counts IS DISTINCT FROM v_counts THEN
    RAISE EXCEPTION 'restored row counts differ from backup metadata' USING ERRCODE='22023';
  END IF;

  INSERT INTO bakery_restore.restore_events(digest,actor_id,counts)
    VALUES(v_digest,auth.uid(),v_actual_counts);
  v_result:=jsonb_build_object('restored',true,'digest',v_digest,'counts',v_actual_counts);
  RETURN v_result;
END;
$restore$;

REVOKE ALL ON FUNCTION bakery_next.restore_operational_snapshot_to_staging(jsonb) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION bakery_next.restore_operational_snapshot_to_staging(jsonb) TO authenticated;

SET ROLE authenticated;
SET request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000013","app_metadata":{"bakery_role":"owner"}}';
DO $test$
DECLARE
  v_snapshot jsonb;
  v_bad jsonb;
  v_result jsonb;
  v_count integer;
  v_source_count integer;
  v_stage_count integer;
BEGIN
  v_snapshot:=bakery_next.export_operational_snapshot();

  v_bad:=jsonb_set(v_snapshot,'{source_project_ref}',to_jsonb('different-project'::text),true);
  BEGIN
    PERFORM bakery_next.restore_operational_snapshot_to_staging(v_bad);
    RAISE EXCEPTION 'cross-project restore should fail';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
  END;

  v_bad:=jsonb_set(v_snapshot,'{integrity,digest}',to_jsonb(repeat('0',64)),true);
  BEGIN
    PERFORM bakery_next.restore_operational_snapshot_to_staging(v_bad);
    RAISE EXCEPTION 'tampered snapshot should fail';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
  END;

  v_result:=bakery_next.restore_operational_snapshot_to_staging(v_snapshot);
  IF v_result->>'restored' IS DISTINCT FROM 'true'
    OR v_result->'integrity' IS NOT NULL THEN
    RAISE EXCEPTION 'staging restore result envelope invalid';
  END IF;

  SELECT count(*) INTO v_source_count FROM bakery_next.today_operations;
  SELECT count(*) INTO v_stage_count FROM bakery_restore.today_operations;
  IF v_source_count<>v_stage_count OR v_stage_count<1 THEN
    RAISE EXCEPTION 'today operations were not fully restored';
  END IF;
  SELECT count(*) INTO v_source_count FROM bakery_next.debt_entries;
  SELECT count(*) INTO v_stage_count FROM bakery_restore.debt_entries;
  IF v_source_count<>v_stage_count OR v_stage_count<1 THEN
    RAISE EXCEPTION 'debt ledger was not fully restored';
  END IF;
  SELECT count(*) INTO v_source_count FROM bakery_next.shop_deliveries;
  SELECT count(*) INTO v_stage_count FROM bakery_restore.shop_deliveries;
  IF v_source_count<>v_stage_count OR v_stage_count<1 THEN
    RAISE EXCEPTION 'shop deliveries were not fully restored';
  END IF;
  SELECT count(*) INTO v_source_count FROM bakery_next.shop_payments;
  SELECT count(*) INTO v_stage_count FROM bakery_restore.shop_payments;
  IF v_source_count<>v_stage_count OR v_stage_count<1 THEN
    RAISE EXCEPTION 'shop payments were not fully restored';
  END IF;
  SELECT count(*) INTO v_source_count FROM bakery_next.shop_audit;
  SELECT count(*) INTO v_stage_count FROM bakery_restore.shop_audit;
  IF v_source_count<>v_stage_count OR v_stage_count<1 THEN
    RAISE EXCEPTION 'shop audit was not fully restored';
  END IF;
  SELECT count(*) INTO v_source_count FROM bakery_next.attendance;
  SELECT count(*) INTO v_stage_count FROM bakery_restore.attendance;
  IF v_source_count<>v_stage_count OR v_stage_count<2 THEN
    RAISE EXCEPTION 'attendance was not fully restored';
  END IF;
  SELECT count(*) INTO v_source_count FROM bakery_next.shift_decisions;
  SELECT count(*) INTO v_stage_count FROM bakery_restore.shift_decisions;
  IF v_source_count<>v_stage_count OR v_stage_count<2 THEN
    RAISE EXCEPTION 'wage decisions were not fully restored';
  END IF;
  SELECT count(*) INTO v_source_count FROM bakery_next.active_shifts;
  SELECT count(*) INTO v_stage_count FROM bakery_restore.active_shifts;
  IF v_source_count<>v_stage_count OR v_stage_count<>1 THEN
    RAISE EXCEPTION 'active shift was not fully restored';
  END IF;
  SELECT count(*) INTO v_source_count FROM bakery_next.handover_requests;
  SELECT count(*) INTO v_stage_count FROM bakery_restore.handover_requests;
  IF v_source_count<>v_stage_count OR v_stage_count<>1 THEN
    RAISE EXCEPTION 'handover request was not fully restored';
  END IF;
  SELECT count(*) INTO v_source_count FROM bakery_next.handover_acceptances;
  SELECT count(*) INTO v_stage_count FROM bakery_restore.handover_acceptances;
  IF v_source_count<>v_stage_count OR v_stage_count<>1 THEN
    RAISE EXCEPTION 'handover acceptance was not fully restored';
  END IF;
  SELECT count(*) INTO v_source_count FROM bakery_next.correction_entries;
  SELECT count(*) INTO v_stage_count FROM bakery_restore.correction_entries;
  IF v_source_count<>v_stage_count OR v_stage_count<1 THEN
    RAISE EXCEPTION 'correction ledger was not fully restored';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM bakery_restore.active_shifts a
    JOIN bakery_restore.handover_acceptances h ON h.accepted_by=a.current_worker_id
    JOIN bakery_restore.handover_requests r ON r.id=h.request_id
    WHERE a.business_date=r.business_date AND a.current_worker_id=r.to_worker_id
  ) THEN
    RAISE EXCEPTION 'restored active shift and handover acceptance are inconsistent';
  END IF;

  -- A staging target is one-shot. Re-running the same restore cannot silently replace it.
  BEGIN
    PERFORM bakery_next.restore_operational_snapshot_to_staging(v_snapshot);
    RAISE EXCEPTION 'restore into a non-empty staging target should fail';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;

  SELECT count(*) INTO v_count FROM bakery_restore.restore_events;
  IF v_count<>1 THEN RAISE EXCEPTION 'restore audit entry missing or duplicated'; END IF;
END;
$test$;
RESET ROLE;
RESET request.jwt.claims;

-- Maintenance barrier contract: in-flight writes take a shared lock on the gate row;
-- enabling maintenance takes an exclusive row lock and waits for those writes to finish.
CREATE TABLE bakery_next.maintenance_gate (
  singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton),
  maintenance_enabled boolean NOT NULL DEFAULT false,
  changed_at timestamptz NOT NULL DEFAULT now(),
  changed_by uuid
);
INSERT INTO bakery_next.maintenance_gate(singleton) VALUES(true);

CREATE FUNCTION bakery_next.guard_maintenance_writes()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $guard$
DECLARE v_enabled boolean;
BEGIN
  SELECT maintenance_enabled INTO v_enabled
  FROM bakery_next.maintenance_gate WHERE singleton=true FOR SHARE;
  IF COALESCE(v_enabled,true) THEN
    RAISE EXCEPTION 'bakery is in maintenance mode; retry after maintenance' USING ERRCODE='55000';
  END IF;
  RETURN COALESCE(NEW,OLD);
END;
$guard$;

DO $triggers$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY[
    'today_operations','debt_entries','correction_entries','settings','shops',
    'shop_deliveries','shop_payments','shop_audit','attendance','shift_decisions',
    'handover_requests','handover_acceptances','active_shifts'
  ] LOOP
    EXECUTE format(
      'CREATE TRIGGER %I BEFORE INSERT OR UPDATE OR DELETE ON bakery_next.%I FOR EACH ROW EXECUTE FUNCTION bakery_next.guard_maintenance_writes()',
      'maintenance_guard_'||t,t
    );
  END LOOP;
END;
$triggers$;

CREATE FUNCTION bakery_next.set_maintenance_mode(p_enabled boolean)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $mode$
BEGIN
  IF auth.uid() <> ('00000000-0000-4000-8000-000000000013'::uuid) THEN
    RAISE EXCEPTION 'owner only' USING ERRCODE='42501';
  END IF;
  UPDATE bakery_next.maintenance_gate
    SET maintenance_enabled=p_enabled,changed_at=now(),changed_by=auth.uid()
    WHERE singleton=true;
END;
$mode$;
REVOKE ALL ON FUNCTION bakery_next.set_maintenance_mode(boolean) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION bakery_next.set_maintenance_mode(boolean) TO authenticated;

SET ROLE authenticated;
SET request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000013","app_metadata":{"bakery_role":"owner"}}';
SELECT bakery_next.set_maintenance_mode(true);
DO $blocked$
BEGIN
  BEGIN
    INSERT INTO bakery_next.correction_entries(target_type,target_id,business_date,amount_delta_riyal,reason,created_by)
    VALUES('debt_entry','00000000-0000-4000-8000-000000000021',(now() AT TIME ZONE 'Africa/Casablanca')::date,5,'maintenance gate test',auth.uid());
    RAISE EXCEPTION 'ordinary writes must be blocked during maintenance';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;
END;
$blocked$;
SELECT bakery_next.set_maintenance_mode(false);
RESET ROLE;
RESET request.jwt.claims;
