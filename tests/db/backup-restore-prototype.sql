-- Disposable prototype only. This is not a production migration.
CREATE SCHEMA bakery_private;
GRANT USAGE ON SCHEMA bakery_private TO authenticated;
CREATE TABLE bakery_private.backup_restore_events (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 digest text NOT NULL CHECK (digest ~ '^[0-9a-f]{64}$'),
 actor_id uuid NOT NULL REFERENCES auth.users(id),
 restored_at timestamptz NOT NULL DEFAULT now(),
 counts jsonb NOT NULL
);
ALTER TABLE bakery_private.backup_restore_events ENABLE ROW LEVEL SECURITY;
CREATE POLICY backup_events_owner_read ON bakery_private.backup_restore_events FOR SELECT TO authenticated
 USING (COALESCE(auth.jwt()->'app_metadata'->>'bakery_role','')='owner');
CREATE POLICY backup_events_owner_insert ON bakery_private.backup_restore_events FOR INSERT TO authenticated
 WITH CHECK (COALESCE(auth.jwt()->'app_metadata'->>'bakery_role','')='owner');
GRANT SELECT,INSERT ON bakery_private.backup_restore_events TO authenticated;

CREATE FUNCTION public.export_bakery_backup()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path TO ''
AS $$
DECLARE d jsonb; h text; c jsonb; snapshot jsonb;
BEGIN
 IF COALESCE(auth.jwt()->'app_metadata'->>'bakery_role','') <> 'owner' THEN
  RAISE EXCEPTION 'not authorized' USING errcode='42501';
 END IF;
 SELECT jsonb_build_object(
  'app_state',(SELECT to_jsonb(s) FROM public.bakery_app_state s WHERE s.id=1),
  'shops',COALESCE((SELECT jsonb_agg(to_jsonb(s) ORDER BY s.id) FROM public.bakery_shops s),'[]'::jsonb),
  'deliveries',COALESCE((SELECT jsonb_agg(to_jsonb(x) ORDER BY x.id) FROM public.bakery_shop_deliveries x),'[]'::jsonb),
  'payments',COALESCE((SELECT jsonb_agg(to_jsonb(x) ORDER BY x.id) FROM public.bakery_shop_payments x),'[]'::jsonb)
 ) INTO d;
 IF d->'app_state' IS NULL THEN RAISE EXCEPTION 'shared state missing' USING errcode='55000'; END IF;
 h:=encode(extensions.digest(convert_to(d::text,'UTF8'),'sha256'),'hex');
 c:=jsonb_build_object('shops',jsonb_array_length(d->'shops'),'deliveries',jsonb_array_length(d->'deliveries'),'payments',jsonb_array_length(d->'payments'));
 IF jsonb_array_length(d->'shops')>5000 OR jsonb_array_length(d->'deliveries')>100000 OR jsonb_array_length(d->'payments')>100000 THEN
  RAISE EXCEPTION 'backup row limit exceeded' USING errcode='22023';
 END IF;
 snapshot:=jsonb_build_object('format','kawthar-bakery-backup','version',1,'scope','same-project','source_project_ref','ci-local',
  'created_at',transaction_timestamp(),'data',d,'integrity',jsonb_build_object('algorithm','sha256','digest',h,'counts',c));
 IF octet_length(snapshot::text)>20971520 THEN RAISE EXCEPTION 'backup exceeds the 20 MB restore limit' USING errcode='22023'; END IF;
 RETURN snapshot;
END $$;
REVOKE ALL ON FUNCTION public.export_bakery_backup() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.export_bakery_backup() TO authenticated;

CREATE FUNCTION public.restore_bakery_backup(p_snapshot jsonb)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SECURITY INVOKER SET search_path TO ''
AS $$
DECLARE d jsonb; h text; actual text; c jsonb;
BEGIN
 IF COALESCE(auth.jwt()->'app_metadata'->>'bakery_role','') <> 'owner' THEN
  RAISE EXCEPTION 'not authorized' USING errcode='42501';
 END IF;
 IF p_snapshot IS NULL OR octet_length(p_snapshot::text)>20971520
  OR p_snapshot->>'format' IS DISTINCT FROM 'kawthar-bakery-backup'
  OR p_snapshot->>'version' IS DISTINCT FROM '1'
  OR p_snapshot->>'scope' IS DISTINCT FROM 'same-project'
  OR p_snapshot->>'source_project_ref' IS DISTINCT FROM 'ci-local' THEN
  RAISE EXCEPTION 'unsupported or oversized backup' USING errcode='22023';
 END IF;
 d:=p_snapshot->'data';
 IF jsonb_typeof(d) IS DISTINCT FROM 'object'
  OR jsonb_typeof(d->'app_state') IS DISTINCT FROM 'object'
  OR jsonb_typeof(d->'app_state'->'payload') IS DISTINCT FROM 'object'
  OR jsonb_typeof(d->'app_state'->'payload'->'days') IS DISTINCT FROM 'object'
  OR jsonb_typeof(d->'app_state'->'payload'->'ledger') IS DISTINCT FROM 'array'
  OR jsonb_typeof(d->'app_state'->'payload'->'settings') IS DISTINCT FROM 'object'
  OR d->'app_state'->>'id' IS DISTINCT FROM '1'
  OR jsonb_typeof(d->'shops') IS DISTINCT FROM 'array'
  OR jsonb_typeof(d->'deliveries') IS DISTINCT FROM 'array'
  OR jsonb_typeof(d->'payments') IS DISTINCT FROM 'array' THEN
  RAISE EXCEPTION 'invalid backup structure' USING errcode='22023';
 END IF;
 IF jsonb_array_length(d->'shops')>5000 OR jsonb_array_length(d->'deliveries')>100000
  OR jsonb_array_length(d->'payments')>100000 THEN
  RAISE EXCEPTION 'backup row limit exceeded' USING errcode='22023';
 END IF;
 c:=jsonb_build_object('shops',jsonb_array_length(d->'shops'),'deliveries',jsonb_array_length(d->'deliveries'),'payments',jsonb_array_length(d->'payments'));
 IF p_snapshot->'integrity'->>'algorithm' IS DISTINCT FROM 'sha256'
  OR p_snapshot->'integrity'->'counts' IS DISTINCT FROM c THEN
  RAISE EXCEPTION 'invalid backup integrity metadata' USING errcode='22023';
 END IF;
 h:=p_snapshot->'integrity'->>'digest';
 actual:=encode(extensions.digest(convert_to(d::text,'UTF8'),'sha256'),'hex');
 IF h IS DISTINCT FROM actual THEN RAISE EXCEPTION 'backup checksum mismatch' USING errcode='22023'; END IF;
 IF EXISTS (SELECT 1 FROM jsonb_array_elements(d->'deliveries') x
  WHERE (x->>'total_riyal')::numeric IS DISTINCT FROM ((x->>'quantity')::numeric*(x->>'unit_price_riyal')::numeric)) THEN
  RAISE EXCEPTION 'delivery total mismatch' USING errcode='22023';
 END IF;

 PERFORM pg_advisory_xact_lock(2059981,1);
 DELETE FROM public.bakery_shop_payments;
 DELETE FROM public.bakery_shop_deliveries;
 DELETE FROM public.bakery_shops;
 DELETE FROM public.bakery_app_state;

 INSERT INTO public.bakery_shops(id,name,is_active,created_at,updated_at)
 SELECT r.id,r.name,r.is_active,r.created_at,r.updated_at
 FROM jsonb_populate_recordset(NULL::public.bakery_shops,d->'shops') r;
 INSERT INTO public.bakery_shop_deliveries(id,shop_id,quantity,unit_price_riyal,payment_method,delivered_at,delivery_date,note,created_by,created_at)
 SELECT r.id,r.shop_id,r.quantity,r.unit_price_riyal,r.payment_method,r.delivered_at,r.delivery_date,r.note,r.created_by,r.created_at
 FROM jsonb_populate_recordset(NULL::public.bakery_shop_deliveries,d->'deliveries') r;
 INSERT INTO public.bakery_shop_payments(id,shop_id,amount_riyal,paid_at,payment_date,note,created_by,created_at)
 SELECT r.id,r.shop_id,r.amount_riyal,r.paid_at,r.payment_date,r.note,r.created_by,r.created_at
 FROM jsonb_populate_recordset(NULL::public.bakery_shop_payments,d->'payments') r;
 INSERT INTO public.bakery_app_state(id,payload,updated_at,updated_by)
 SELECT r.id,r.payload,r.updated_at,r.updated_by
 FROM jsonb_populate_record(NULL::public.bakery_app_state,d->'app_state') r;

 INSERT INTO bakery_private.backup_restore_events(digest,actor_id,counts) VALUES(h,auth.uid(),c);
 RETURN jsonb_build_object('restored',true,'digest',h,'counts',c);
END $$;
REVOKE ALL ON FUNCTION public.restore_bakery_backup(jsonb) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.restore_bakery_backup(jsonb) TO authenticated;

SET ROLE authenticated;
SET request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000002","app_metadata":{"bakery_role":"owner"}}';
UPDATE public.bakery_app_state SET payload='{"days":{},"ledger":[],"settings":{}}'::jsonb WHERE id=1;
DO $bk$
DECLARE s jsonb; bad jsonb; h text; n integer; shop_name text; result jsonb;
BEGIN
 s:=public.export_bakery_backup();
 IF s->>'format'<>'kawthar-bakery-backup' OR s->>'version'<>'1'
  OR jsonb_array_length(s->'data'->'shops')<>2
  OR jsonb_array_length(s->'data'->'deliveries')<>3
  OR jsonb_array_length(s->'data'->'payments')<>1 THEN RAISE EXCEPTION 'incomplete export'; END IF;

 bad:=jsonb_set(s,'{source_project_ref}',to_jsonb('other-project'::text),true);
 BEGIN PERFORM public.restore_bakery_backup(bad); RAISE EXCEPTION 'cross-project restore should fail';
 EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;

 bad:=jsonb_set(s,'{integrity,digest}',to_jsonb(repeat('0',64)),true);
 BEGIN PERFORM public.restore_bakery_backup(bad); RAISE EXCEPTION 'checksum should fail';
 EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;

 bad:=jsonb_set(s,'{data,deliveries,0,created_by}',to_jsonb('00000000-0000-4000-8000-000000000099'::text),true);
 h:=encode(extensions.digest(convert_to((bad->'data')::text,'UTF8'),'sha256'),'hex');
 bad:=jsonb_set(bad,'{integrity,digest}',to_jsonb(h),true);
 BEGIN PERFORM public.restore_bakery_backup(bad); RAISE EXCEPTION 'FK should abort restore';
 EXCEPTION WHEN foreign_key_violation THEN NULL; END;
 SELECT name INTO shop_name FROM public.bakery_shops WHERE id='00000000-0000-4000-8000-000000000001';
 SELECT count(*) INTO n FROM public.bakery_shop_deliveries;
 IF shop_name<>'CI Bakery Shop' OR n<>3 THEN RAISE EXCEPTION 'failed restore was not rolled back'; END IF;

 UPDATE public.bakery_shops SET name='Changed After Backup' WHERE id='00000000-0000-4000-8000-000000000001';
 DELETE FROM public.bakery_shop_deliveries WHERE quantity=10;
 result:=public.restore_bakery_backup(s);
 SELECT name INTO shop_name FROM public.bakery_shops WHERE id='00000000-0000-4000-8000-000000000001';
 SELECT count(*) INTO n FROM public.bakery_shop_deliveries;
 IF result->>'restored'<>'true' OR shop_name<>'CI Bakery Shop' OR n<>3 THEN
  RAISE EXCEPTION 'full restore did not reinstate the snapshot';
 END IF;
 SELECT count(*) INTO n FROM bakery_private.backup_restore_events WHERE digest=s->'integrity'->>'digest';
 IF n<>1 THEN RAISE EXCEPTION 'restore audit entry missing'; END IF;
 IF has_table_privilege('authenticated','bakery_private.backup_restore_events','UPDATE')
  OR has_table_privilege('authenticated','bakery_private.backup_restore_events','DELETE') THEN
  RAISE EXCEPTION 'restore audit must be append-only';
 END IF;
END $bk$;

SET request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000002","app_metadata":{"bakery_role":"seller"}}';
DO $$
BEGIN
 BEGIN PERFORM public.export_bakery_backup(); RAISE EXCEPTION 'seller export should fail';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN PERFORM public.restore_bakery_backup('{}'::jsonb); RAISE EXCEPTION 'seller restore should fail';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;

RESET ROLE;
SET ROLE anon;
SET request.jwt.claims='{}';
DO $$
BEGIN
 BEGIN PERFORM public.export_bakery_backup(); RAISE EXCEPTION 'anon export should fail';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN PERFORM public.restore_bakery_backup('{}'::jsonb); RAISE EXCEPTION 'anon restore should fail';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
RESET request.jwt.claims;
