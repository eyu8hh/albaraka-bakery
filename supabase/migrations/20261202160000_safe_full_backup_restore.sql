-- Atomic, same-project backup export and restore for مخبزة الكوثر.
-- Restore is owner-only, validates the complete envelope, checkpoints the live
-- dataset, and serializes against every normal write path through row locks.
CREATE SCHEMA IF NOT EXISTS private;

CREATE TABLE IF NOT EXISTS private.bakery_restore_gate (
  id boolean PRIMARY KEY DEFAULT true CHECK (id),
  touched_at timestamptz NOT NULL DEFAULT now()
);
INSERT INTO private.bakery_restore_gate(id) VALUES (true) ON CONFLICT (id) DO NOTHING;
REVOKE ALL ON private.bakery_restore_gate FROM PUBLIC, anon, authenticated;

CREATE TABLE IF NOT EXISTS private.bakery_restore_checkpoints (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  actor_id uuid NOT NULL REFERENCES auth.users(id),
  digest text NOT NULL CHECK (digest ~ '^[0-9a-f]{64}$'),
  snapshot jsonb NOT NULL
);
REVOKE ALL ON private.bakery_restore_checkpoints FROM PUBLIC, anon, authenticated;

CREATE TABLE IF NOT EXISTS private.bakery_restore_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  restored_at timestamptz NOT NULL DEFAULT now(),
  actor_id uuid NOT NULL REFERENCES auth.users(id),
  source_digest text NOT NULL CHECK (source_digest ~ '^[0-9a-f]{64}$'),
  checkpoint_id uuid NOT NULL REFERENCES private.bakery_restore_checkpoints(id),
  counts jsonb NOT NULL
);
REVOKE ALL ON private.bakery_restore_events FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION private.bakery_restore_write_gate()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE v_id boolean;
BEGIN
  SELECT g.id INTO v_id
  FROM private.bakery_restore_gate AS g
  WHERE g.id = true
  FOR SHARE;
  IF v_id IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'bakery restore gate is unavailable' USING ERRCODE='55000';
  END IF;
  IF TG_LEVEL = 'ROW' THEN
    IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
    RETURN NEW;
  END IF;
  RETURN NULL;
END;
$function$;
REVOKE ALL ON FUNCTION private.bakery_restore_write_gate() FROM PUBLIC, anon, authenticated;

DO $triggers$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['bakery_app_state','bakery_shops','bakery_shop_deliveries','bakery_shop_payments'] LOOP
    EXECUTE format('DROP TRIGGER IF EXISTS bakery_restore_write_gate ON public.%I',t);
    EXECUTE format('CREATE TRIGGER bakery_restore_write_gate BEFORE INSERT OR UPDATE OR DELETE ON public.%I FOR EACH ROW EXECUTE FUNCTION private.bakery_restore_write_gate()',t);
    EXECUTE format('DROP TRIGGER IF EXISTS bakery_restore_truncate_gate ON public.%I',t);
    EXECUTE format('CREATE TRIGGER bakery_restore_truncate_gate BEFORE TRUNCATE ON public.%I FOR EACH STATEMENT EXECUTE FUNCTION private.bakery_restore_write_gate()',t);
  END LOOP;
END
$triggers$;

CREATE OR REPLACE FUNCTION private.export_bakery_backup()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE d jsonb; digest_value text; counts_value jsonb; result_value jsonb;
BEGIN
  IF auth.uid() IS NULL OR COALESCE(auth.jwt()->'app_metadata'->>'bakery_role','') <> 'owner' THEN
    RAISE EXCEPTION 'not authorized' USING ERRCODE='42501';
  END IF;

  SELECT jsonb_build_object(
    'app_state',(SELECT to_jsonb(s) FROM public.bakery_app_state AS s WHERE s.id=1),
    'shops',COALESCE((SELECT jsonb_agg(to_jsonb(s) ORDER BY s.id) FROM public.bakery_shops AS s),'[]'::jsonb),
    'deliveries',COALESCE((SELECT jsonb_agg(to_jsonb(x) ORDER BY x.id) FROM public.bakery_shop_deliveries AS x),'[]'::jsonb),
    'payments',COALESCE((SELECT jsonb_agg(to_jsonb(x) ORDER BY x.id) FROM public.bakery_shop_payments AS x),'[]'::jsonb)
  ) INTO d;

  IF d->'app_state' IS NULL OR d->'app_state'='null'::jsonb THEN
    RAISE EXCEPTION 'shared state missing' USING ERRCODE='55000';
  END IF;
  IF jsonb_typeof(d->'shops') IS DISTINCT FROM 'array'
     OR jsonb_typeof(d->'deliveries') IS DISTINCT FROM 'array'
     OR jsonb_typeof(d->'payments') IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'backup dataset is invalid' USING ERRCODE='55000';
  END IF;

  IF jsonb_array_length(d->'shops')>5000
     OR jsonb_array_length(d->'deliveries')>100000
     OR jsonb_array_length(d->'payments')>100000 THEN
    RAISE EXCEPTION 'backup row limit exceeded' USING ERRCODE='22023';
  END IF;

  digest_value:=encode(extensions.digest(convert_to(d::text,'UTF8'),'sha256'),'hex');
  counts_value:=jsonb_build_object(
    'shops',jsonb_array_length(d->'shops'),
    'deliveries',jsonb_array_length(d->'deliveries'),
    'payments',jsonb_array_length(d->'payments')
  );
  result_value:=jsonb_build_object(
    'format','kawthar-bakery-backup',
    'version',1,
    'scope','same-project',
    'source_project_ref','svbrddhkhoqwztwxlbhj',
    'created_at',transaction_timestamp(),
    'data',d,
    'integrity',jsonb_build_object('algorithm','sha256','digest',digest_value,'counts',counts_value)
  );
  IF octet_length(result_value::text)>20971520 THEN
    RAISE EXCEPTION 'backup exceeds the 20 MB limit' USING ERRCODE='22023';
  END IF;
  RETURN result_value;
END
$function$;
REVOKE ALL ON FUNCTION private.export_bakery_backup() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION private.restore_bakery_backup(p_snapshot jsonb)
RETURNS jsonb
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  d jsonb;
  expected_digest text;
  actual_digest text;
  counts_value jsonb;
  checkpoint_value jsonb;
  checkpoint_id_value uuid;
BEGIN
  IF auth.uid() IS NULL OR COALESCE(auth.jwt()->'app_metadata'->>'bakery_role','') <> 'owner' THEN
    RAISE EXCEPTION 'not authorized' USING ERRCODE='42501';
  END IF;
  IF p_snapshot IS NULL OR octet_length(p_snapshot::text)>20971520
     OR p_snapshot->>'format' IS DISTINCT FROM 'kawthar-bakery-backup'
     OR p_snapshot->>'version' IS DISTINCT FROM '1'
     OR p_snapshot->>'scope' IS DISTINCT FROM 'same-project'
     OR p_snapshot->>'source_project_ref' IS DISTINCT FROM 'svbrddhkhoqwztwxlbhj' THEN
    RAISE EXCEPTION 'unsupported, cross-project or oversized backup' USING ERRCODE='22023';
  END IF;

  d:=p_snapshot->'data';
  IF jsonb_typeof(d) IS DISTINCT FROM 'object'
     OR jsonb_typeof(d->'app_state') IS DISTINCT FROM 'object'
     OR d->'app_state'->>'id' IS DISTINCT FROM '1'
     OR jsonb_typeof(d->'app_state'->'payload') IS DISTINCT FROM 'object'
     OR jsonb_typeof(d->'app_state'->'payload'->'settings') IS DISTINCT FROM 'object'
     OR jsonb_typeof(d->'app_state'->'payload'->'days') IS DISTINCT FROM 'object'
     OR jsonb_typeof(d->'app_state'->'payload'->'ledger') IS DISTINCT FROM 'array'
     OR jsonb_typeof(d->'shops') IS DISTINCT FROM 'array'
     OR jsonb_typeof(d->'deliveries') IS DISTINCT FROM 'array'
     OR jsonb_typeof(d->'payments') IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'invalid backup structure' USING ERRCODE='22023';
  END IF;

  IF jsonb_array_length(d->'shops')>5000
     OR jsonb_array_length(d->'deliveries')>100000
     OR jsonb_array_length(d->'payments')>100000 THEN
    RAISE EXCEPTION 'backup row limit exceeded' USING ERRCODE='22023';
  END IF;

  counts_value:=jsonb_build_object(
    'shops',jsonb_array_length(d->'shops'),
    'deliveries',jsonb_array_length(d->'deliveries'),
    'payments',jsonb_array_length(d->'payments')
  );
  IF p_snapshot->'integrity'->>'algorithm' IS DISTINCT FROM 'sha256'
     OR p_snapshot->'integrity'->'counts' IS DISTINCT FROM counts_value THEN
    RAISE EXCEPTION 'backup integrity manifest mismatch' USING ERRCODE='22023';
  END IF;
  expected_digest:=p_snapshot->'integrity'->>'digest';
  actual_digest:=encode(extensions.digest(convert_to(d::text,'UTF8'),'sha256'),'hex');
  IF expected_digest IS DISTINCT FROM actual_digest THEN
    RAISE EXCEPTION 'backup checksum mismatch' USING ERRCODE='22023';
  END IF;

  IF EXISTS (
    SELECT 1 FROM jsonb_array_elements(d->'shops') x
    GROUP BY x->>'id' HAVING count(*)>1
  ) OR EXISTS (
    SELECT 1 FROM jsonb_array_elements(d->'deliveries') x
    GROUP BY x->>'id' HAVING count(*)>1
  ) OR EXISTS (
    SELECT 1 FROM jsonb_array_elements(d->'payments') x
    GROUP BY x->>'id' HAVING count(*)>1
  ) THEN
    RAISE EXCEPTION 'duplicate record identifiers in backup' USING ERRCODE='22023';
  END IF;

  IF EXISTS (
    SELECT 1 FROM jsonb_array_elements(d->'deliveries') x
    WHERE (x->>'total_riyal')::numeric IS DISTINCT FROM
      ((x->>'quantity')::numeric*(x->>'unit_price_riyal')::numeric)
  ) THEN
    RAISE EXCEPTION 'delivery total mismatch' USING ERRCODE='22023';
  END IF;

  -- Exclusive row lock waits for all in-flight writes and blocks new writes
  -- through the row/statement triggers until this transaction commits.
  PERFORM 1 FROM private.bakery_restore_gate WHERE id=true FOR UPDATE;

  -- Keep a server-side pre-restore checkpoint in the same transaction.
  checkpoint_value:=private.export_bakery_backup();
  INSERT INTO private.bakery_restore_checkpoints(actor_id,digest,snapshot)
  VALUES (
    auth.uid(),
    checkpoint_value->'integrity'->>'digest',
    checkpoint_value
  ) RETURNING id INTO checkpoint_id_value;

  -- TRUNCATE is atomic within this function transaction and avoids violating
  -- the append-only history triggers and self-referencing delivery revisions.
  TRUNCATE TABLE
    public.bakery_shop_payments,
    public.bakery_shop_deliveries,
    public.bakery_shops,
    public.bakery_app_state;

  INSERT INTO public.bakery_shops(id,name,is_active,created_at,updated_at)
  SELECT r.id,r.name,r.is_active,r.created_at,r.updated_at
  FROM jsonb_populate_recordset(NULL::public.bakery_shops,d->'shops') AS r;

  INSERT INTO public.bakery_shop_deliveries(
    id,shop_id,quantity,unit_price_riyal,payment_method,delivered_at,
    delivery_date,note,created_by,created_at,supersedes_id
  )
  SELECT r.id,r.shop_id,r.quantity,r.unit_price_riyal,r.payment_method,r.delivered_at,
         r.delivery_date,r.note,r.created_by,r.created_at,r.supersedes_id
  FROM jsonb_populate_recordset(NULL::public.bakery_shop_deliveries,d->'deliveries') AS r;

  INSERT INTO public.bakery_shop_payments(
    id,shop_id,amount_riyal,paid_at,payment_date,note,created_by,created_at
  )
  SELECT r.id,r.shop_id,r.amount_riyal,r.paid_at,r.payment_date,r.note,r.created_by,r.created_at
  FROM jsonb_populate_recordset(NULL::public.bakery_shop_payments,d->'payments') AS r;

  INSERT INTO public.bakery_app_state(id,payload,updated_at,updated_by)
  SELECT r.id,r.payload,now(),auth.uid()
  FROM jsonb_populate_record(NULL::public.bakery_app_state,d->'app_state') AS r;

  INSERT INTO private.bakery_restore_events(actor_id,source_digest,checkpoint_id,counts)
  VALUES(auth.uid(),actual_digest,checkpoint_id_value,counts_value);

  RETURN jsonb_build_object(
    'restored',true,
    'digest',actual_digest,
    'counts',counts_value,
    'checkpoint_id',checkpoint_id_value
  );
END
$function$;
REVOKE ALL ON FUNCTION private.restore_bakery_backup(jsonb) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.export_bakery_backup()
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $function$
  SELECT private.export_bakery_backup()
$function$;

CREATE OR REPLACE FUNCTION public.restore_bakery_backup(p_snapshot jsonb)
RETURNS jsonb
LANGUAGE sql
VOLATILE
SECURITY INVOKER
SET search_path = ''
AS $function$
  SELECT private.restore_bakery_backup(p_snapshot)
$function$;

REVOKE ALL ON FUNCTION public.export_bakery_backup() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.restore_bakery_backup(jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.export_bakery_backup() TO authenticated;
GRANT EXECUTE ON FUNCTION public.restore_bakery_backup(jsonb) TO authenticated;
