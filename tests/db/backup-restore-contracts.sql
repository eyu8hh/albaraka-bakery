-- Contracts for the production backup/restore migration. Runs only in disposable CI PostgreSQL.
\set ON_ERROR_STOP on
INSERT INTO auth.users(id) VALUES ('00000000-0000-4000-8000-000000000003') ON CONFLICT DO NOTHING;

-- Ensure the app-state payload satisfies the current application envelope.
UPDATE public.bakery_app_state
SET payload='{"days":{},"ledger":[],"settings":{}}'::jsonb,
    updated_at=now(),
    updated_by='00000000-0000-4000-8000-000000000002'
WHERE id=1;

SET ROLE authenticated;
SET request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000002","app_metadata":{"bakery_role":"owner"}}';

DO $backup$
DECLARE
  wrapper_secdef integer;
  private_secdef integer;
  snapshot jsonb;
  bad jsonb;
  digest_value text;
  result_value jsonb;
  checkpoint_value jsonb;
  shop_name text;
  n integer;
  revision_index integer;
BEGIN
  SELECT count(*) INTO wrapper_secdef FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
  WHERE n.nspname='public' AND p.proname IN ('export_bakery_backup','restore_bakery_backup','get_bakery_restore_checkpoint') AND p.prosecdef;
  SELECT count(*) INTO private_secdef FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
  WHERE n.nspname='private' AND p.proname IN ('export_bakery_backup','restore_bakery_backup','get_bakery_restore_checkpoint') AND p.prosecdef;
  IF wrapper_secdef<>0 OR private_secdef<>3 THEN RAISE EXCEPTION 'RPC wrapper/private security mode mismatch'; END IF;
  IF NOT has_function_privilege('authenticated','private.export_bakery_backup()','EXECUTE')
     OR NOT has_function_privilege('authenticated','private.restore_bakery_backup(jsonb)','EXECUTE')
     OR NOT has_function_privilege('authenticated','private.get_bakery_restore_checkpoint(uuid)','EXECUTE')
     OR has_function_privilege('anon','private.export_bakery_backup()','EXECUTE') THEN
    RAISE EXCEPTION 'Private backup function grants are not restricted correctly';
  END IF;
  snapshot:=public.export_bakery_backup();
  SELECT (entry.ordinality-1)::integer INTO revision_index
  FROM jsonb_array_elements(snapshot->'data'->'deliveries') WITH ORDINALITY AS entry(value,ordinality)
  WHERE entry.value->>'supersedes_id' IS NOT NULL LIMIT 1;
  IF revision_index IS NULL THEN RAISE EXCEPTION 'test snapshot must include a delivery correction'; END IF;
  snapshot:=jsonb_set(snapshot,ARRAY['data','deliveries',revision_index::text,'created_by'],to_jsonb('00000000-0000-4000-8000-000000000003'::text),true);
  digest_value:=encode(extensions.digest(convert_to((snapshot->'data')::text,'UTF8'),'sha256'),'hex');
  snapshot:=jsonb_set(snapshot,'{integrity,digest}',to_jsonb(digest_value),true);
  IF snapshot->>'format'<>'kawthar-bakery-backup'
     OR snapshot->>'version'<>'1'
     OR snapshot->>'source_project_ref'<>'svbrddhkhoqwztwxlbhj'
     OR jsonb_array_length(snapshot->'data'->'shops')<>3
     OR jsonb_array_length(snapshot->'data'->'deliveries')<>5
     OR jsonb_array_length(snapshot->'data'->'payments')<>2 THEN
    RAISE EXCEPTION 'consistent full export is incomplete: format %, version %, scope %, source %, shops %, deliveries %, payments %', snapshot->>'format',snapshot->>'version',snapshot->>'scope',snapshot->>'source_project_ref',jsonb_array_length(snapshot->'data'->'shops'),jsonb_array_length(snapshot->'data'->'deliveries'),jsonb_array_length(snapshot->'data'->'payments');
  END IF;

  bad:=jsonb_set(snapshot,'{source_project_ref}',to_jsonb('different-project'::text),true);
  BEGIN
    PERFORM public.restore_bakery_backup(bad);
    RAISE EXCEPTION 'cross-project restore should fail';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
  END;

  bad:=jsonb_set(snapshot,'{integrity,digest}',to_jsonb(repeat('0',64)),true);
  BEGIN
    PERFORM public.restore_bakery_backup(bad);
    RAISE EXCEPTION 'checksum mismatch should fail';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
  END;

  -- Invalid FK after a valid checksum must abort the entire restore transaction.
  bad:=jsonb_set(snapshot,'{data,deliveries,0,created_by}',to_jsonb('00000000-0000-4000-8000-000000000099'::text),true);
  digest_value:=encode(extensions.digest(convert_to((bad->'data')::text,'UTF8'),'sha256'),'hex');
  bad:=jsonb_set(bad,'{integrity,digest}',to_jsonb(digest_value),true);
  BEGIN
    PERFORM public.restore_bakery_backup(bad);
    RAISE EXCEPTION 'invalid actor FK should abort restore';
  EXCEPTION WHEN foreign_key_violation THEN NULL;
  END;

  SELECT name INTO shop_name FROM public.bakery_shops
   WHERE id='00000000-0000-4000-8000-000000000001';
  SELECT count(*) INTO n FROM public.bakery_shop_deliveries;
  IF shop_name<>'CI Bakery Shop' OR n<>5 THEN
    RAISE EXCEPTION 'failed restore changed live data';
  END IF;

  UPDATE public.bakery_shops SET name='Changed After Backup'
   WHERE id='00000000-0000-4000-8000-000000000001';

  result_value:=public.restore_bakery_backup(snapshot);
  checkpoint_value:=public.get_bakery_restore_checkpoint((result_value->>'checkpoint_id')::uuid);
  IF checkpoint_value->>'format'<>'kawthar-bakery-backup' OR checkpoint_value->'integrity'->>'digest' IS NULL THEN
    RAISE EXCEPTION 'pre-restore checkpoint could not be retrieved';
  END IF;
  SELECT name INTO shop_name FROM public.bakery_shops
   WHERE id='00000000-0000-4000-8000-000000000001';
  SELECT count(*) INTO n FROM public.bakery_shop_deliveries;
  IF result_value->>'restored'<>'true'
     OR shop_name<>'CI Bakery Shop'
     OR n<>5 THEN
    RAISE EXCEPTION 'full restore did not reinstate the consistent snapshot';
  END IF;

  IF result_value->>'checkpoint_id' IS NULL THEN RAISE EXCEPTION 'checkpoint ID missing from restore result'; END IF;
END
$backup$;

RESET ROLE;
SET ROLE authenticated;
SET request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000002","app_metadata":{"bakery_role":"seller"}}';
DO $seller$
BEGIN
  BEGIN
    PERFORM public.export_bakery_backup();
    RAISE EXCEPTION 'seller export should fail';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    PERFORM public.restore_bakery_backup('{}'::jsonb);
    RAISE EXCEPTION 'seller restore should fail';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
END
$seller$;

RESET ROLE;
SET ROLE anon;
SET request.jwt.claims='{}';
DO $anon$
BEGIN
  BEGIN
    PERFORM public.export_bakery_backup();
    RAISE EXCEPTION 'anon export should fail';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    PERFORM public.restore_bakery_backup('{}'::jsonb);
    RAISE EXCEPTION 'anon restore should fail';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
END
$anon$;
RESET ROLE;
RESET request.jwt.claims;

-- Private audit/checkpoint tables are inspected as the database owner only.
RESET ROLE;
DO $audit$
DECLARE n integer;
BEGIN
  SELECT count(*) INTO n FROM private.bakery_restore_checkpoints;
  IF n<>1 THEN RAISE EXCEPTION 'pre-restore checkpoint was not retained'; END IF;
  SELECT count(*) INTO n FROM private.bakery_restore_events;
  IF n<>1 THEN RAISE EXCEPTION 'restore audit event was not retained'; END IF;
END
$audit$;
