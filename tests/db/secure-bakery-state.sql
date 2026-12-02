-- Apply only after the production-shaped fixture and its legacy contracts.
\set ON_ERROR_STOP on

INSERT INTO auth.users(id) VALUES ('00000000-0000-4000-8000-000000000003')
ON CONFLICT DO NOTHING;

-- Seed a realistic state after the legacy compatibility checks have completed.
UPDATE public.bakery_app_state
SET payload = jsonb_build_object(
  'settings',jsonb_build_object('price',40,'dough',10,'cook',10,'seller',1000,'float',7000,'shopPrice',34),
  'days',jsonb_build_object(
    ((now() AT TIME ZONE 'Africa/Casablanca')::date-1)::text,
    jsonb_build_object('float',7000,'snap',jsonb_build_object('net',200,'p',jsonb_build_object('Baker',jsonb_build_object('due',100,'paid',0)))),
    (now() AT TIME ZONE 'Africa/Casablanca')::date::text,
    jsonb_build_object(
      'float',7000,'price',40,'charity',0,
      'charityEntries',jsonb_build_array(jsonb_build_object('id','old-charity','n',1,'createdAt','2026-12-02T07:00:00Z')),
      'charges','[]'::jsonb,'waste','[]'::jsonb,'extras','[]'::jsonb,
      'shifts','{}'::jsonb,'snap',jsonb_build_object('net',100,'p',jsonb_build_object('Baker',jsonb_build_object('due',100,'paid',0)))
    )
  ),
  'ledger',jsonb_build_array(jsonb_build_object('id','legacy-debt','date',(now() AT TIME ZONE 'Africa/Casablanca')::date::text,'name','Customer','type','debt','amt',100)),
  'workerNames',jsonb_build_array('Baker','Cook')
),
updated_by='00000000-0000-4000-8000-000000000003'
WHERE id=1;

DO $backup$
DECLARE
  v_backup_count integer;
BEGIN
  SELECT count(*) INTO v_backup_count FROM private.bakery_predeploy_backup_20261202;
  IF v_backup_count<>1 THEN RAISE EXCEPTION 'pre-deployment snapshot must contain exactly one row'; END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_index i
    JOIN pg_class c ON c.oid=i.indrelid
    JOIN pg_namespace n ON n.oid=c.relnamespace
    WHERE n.nspname='private' AND c.relname='bakery_predeploy_backup_20261202' AND i.indisprimary
  ) THEN RAISE EXCEPTION 'pre-deployment snapshot must have a primary key'; END IF;
  IF NOT EXISTS (
    SELECT 1 FROM private.bakery_predeploy_backup_20261202
    WHERE app_state->>'id'='1' AND jsonb_typeof(shops)='array'
      AND jsonb_typeof(deliveries)='array' AND jsonb_typeof(payments)='array'
  ) THEN RAISE EXCEPTION 'pre-deployment snapshot is incomplete'; END IF;
END $backup$;

DO $security$
DECLARE
  v_public_get_definer boolean;
  v_private_get_definer boolean;
  v_private_save_definer boolean;
  v_search_path text[];
BEGIN
  SELECT prosecdef,proconfig INTO v_public_get_definer,v_search_path
  FROM pg_proc WHERE oid='public.get_bakery_app_state()'::regprocedure;
  IF v_public_get_definer IS DISTINCT FROM false OR NOT ('search_path=""'=ANY(v_search_path)) THEN
    RAISE EXCEPTION 'public read wrapper must be SECURITY INVOKER with an empty search_path';
  END IF;
  SELECT prosecdef INTO v_private_get_definer FROM pg_proc WHERE oid='private.bakery_get_state()'::regprocedure;
  SELECT prosecdef INTO v_private_save_definer FROM pg_proc WHERE oid='private.bakery_save_state(jsonb,timestamp with time zone)'::regprocedure;
  IF v_private_get_definer IS DISTINCT FROM true OR v_private_save_definer IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'private RPC implementation must be SECURITY DEFINER';
  END IF;
END $security$;

-- Seller gets only today's operation, a minimal previous-day float reference, and the debt ledger.
SET ROLE authenticated;
SET request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000002","app_metadata":{"bakery_role":"seller"}}';
DO $$
DECLARE
  v_state jsonb;
  v_payload jsonb;
  v_day jsonb;
  v_today text := (now() AT TIME ZONE 'Africa/Casablanca')::date::text;
  v_previous text := ((now() AT TIME ZONE 'Africa/Casablanca')::date-1)::text;
  v_ok boolean;
  v_expected timestamptz;
BEGIN
  BEGIN
    EXECUTE 'SELECT count(*) FROM public.bakery_app_state';
    RAISE EXCEPTION 'seller must not read the raw shared-state table';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;

  RAISE NOTICE 'seller scope: read rpc';
  SELECT public.get_bakery_app_state() INTO v_state;
  RAISE NOTICE 'seller scope: read rpc ok';
  v_payload:=v_state->'payload';
  IF v_payload->'days' ? '2026-11-01' THEN RAISE EXCEPTION 'seller received unrelated historical days'; END IF;
  IF NOT (v_payload->'days' ? v_today) OR NOT (v_payload->'days' ? v_previous) THEN
    RAISE EXCEPTION 'seller must receive today and the minimal opening-balance reference';
  END IF;
  IF (v_payload->'days'->v_today) ? 'snap' THEN RAISE EXCEPTION 'seller must not receive historical payroll snapshots'; END IF;
  IF v_payload->'settings' ? 'shopPrice' THEN RAISE EXCEPTION 'seller must not receive owner-only settings'; END IF;
  IF jsonb_array_length(v_payload->'ledger')<>1 THEN RAISE EXCEPTION 'seller must receive the debt ledger'; END IF;

  v_expected:=(v_state->>'updated_at')::timestamptz;
  v_day:=v_payload->'days'->v_today;
  v_day:=jsonb_set(v_day,'{charityEntries}',(v_day->'charityEntries')||jsonb_build_array(
    jsonb_build_object('id','new-charity','n',3,'createdAt',now()::text)
  ),true);
  v_payload:=jsonb_set(v_payload,ARRAY['days',v_today],v_day,true);
  v_payload:=jsonb_set(v_payload,'{ledger}',(v_payload->'ledger')||jsonb_build_array(
    jsonb_build_object('id','new-debt','date',v_today,'name','Another customer','type','debt','amt',50)
  ),true);
  v_payload:=jsonb_set(v_payload,'{workerNames}',(v_payload->'workerNames')||jsonb_build_array('New worker'),true);
  RAISE NOTICE 'seller scope: save append-only';
  v_ok:=public.save_bakery_app_state(v_payload,v_expected);
  RAISE NOTICE 'seller scope: save append-only ok';
  IF v_ok IS DISTINCT FROM true THEN RAISE EXCEPTION 'seller append-only save should succeed'; END IF;

  v_state:=public.get_bakery_app_state();
  IF jsonb_array_length(v_state->'payload'->'days'->v_today->'charityEntries')<>2 THEN
    RAISE EXCEPTION 'new charity record was not saved';
  END IF;
  IF jsonb_array_length(v_state->'payload'->'ledger')<>2 THEN
    RAISE EXCEPTION 'new debt record was not saved';
  END IF;

  -- New charity entries must include their own timestamp and a positive whole bread count.
  v_payload:=v_state->'payload';
  v_day:=v_payload->'days'->v_today;
  v_day:=jsonb_set(v_day,'{charityEntries}',(v_day->'charityEntries')||jsonb_build_array(
    jsonb_build_object('id','bad-charity','n',2)
  ),true);
  v_payload:=jsonb_set(v_payload,ARRAY['days',v_today],v_day,true);
  BEGIN
    PERFORM public.save_bakery_app_state(v_payload,(v_state->>'updated_at')::timestamptz);
    RAISE EXCEPTION 'charity without timestamp must be rejected';
  EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
  END;

  -- Seller cannot post a debt for another business date.
  v_payload:=v_state->'payload';
  v_payload:=jsonb_set(v_payload,'{ledger}',(v_payload->'ledger')||jsonb_build_array(
    jsonb_build_object('id','wrong-date-debt','date',v_previous,'name','Bad date','type','debt','amt',10)
  ),true);
  BEGIN
    PERFORM public.save_bakery_app_state(v_payload,(v_state->>'updated_at')::timestamptz);
    RAISE EXCEPTION 'seller must not post debt outside today';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;

  -- Seller cannot remove or rewrite a previously posted debt.
  v_state:=public.get_bakery_app_state();
  v_payload:=jsonb_set(v_state->'payload','{ledger}','[]'::jsonb,true);
  BEGIN
    PERFORM public.save_bakery_app_state(v_payload,(v_state->>'updated_at')::timestamptz);
    RAISE EXCEPTION 'seller must not remove posted debt entries';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
  END;

  -- Seller cannot submit an additional historical day.
  v_state:=public.get_bakery_app_state();
  v_payload:=jsonb_set(v_state->'payload',ARRAY['days','2026-11-01'],'{}'::jsonb,true);
  BEGIN
    PERFORM public.save_bakery_app_state(v_payload,(v_state->>'updated_at')::timestamptz);
    RAISE EXCEPTION 'seller must not submit historical days';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;

  IF (SELECT count(*) FROM public.bakery_shops)<>0 THEN
    RAISE EXCEPTION 'seller must not see shops';
  END IF;
  IF (SELECT count(*) FROM public.bakery_shop_deliveries)<>0 OR (SELECT count(*) FROM public.bakery_shop_payments)<>0 THEN
    RAISE EXCEPTION 'seller must not see shop financial records';
  END IF;
END $$;
RESET ROLE;
RESET request.jwt.claims;

-- The server retained all historical days and original entries after seller writes.
DO $$
DECLARE v_payload jsonb; v_today text := (now() AT TIME ZONE 'Africa/Casablanca')::date::text;
BEGIN
  SELECT payload INTO v_payload FROM public.bakery_app_state WHERE id=1;
  IF NOT (v_payload->'days' ? ((now() AT TIME ZONE 'Africa/Casablanca')::date-1)::text) THEN
    RAISE EXCEPTION 'seller write removed a historical day';
  END IF;
  IF v_payload->'settings'->>'shopPrice'<>'34' THEN RAISE EXCEPTION 'seller changed owner settings'; END IF;
  IF NOT (v_payload->'ledger' @> jsonb_build_array(jsonb_build_object('id','legacy-debt','date',v_today,'name','Customer','type','debt','amt',100))) THEN
    RAISE EXCEPTION 'seller write changed the original debt';
  END IF;
  IF jsonb_array_length(v_payload->'days'->v_today->'charityEntries')<>2 THEN
    RAISE EXCEPTION 'seller write did not append charity without replacing the old record';
  END IF;
END $$;

-- Owner retains full visibility and can append; posted history remains immutable.
SET ROLE authenticated;
SET request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000003","app_metadata":{"bakery_role":"owner"}}';
DO $$
DECLARE
  v_state jsonb;
  v_payload jsonb;
  v_day jsonb;
  v_today text := (now() AT TIME ZONE 'Africa/Casablanca')::date::text;
  v_ok boolean;
  v_expected timestamptz;
  v_shop uuid;
BEGIN
  v_state:=public.get_bakery_app_state();
  IF NOT (v_state->'payload'->'days' ? ((now() AT TIME ZONE 'Africa/Casablanca')::date-1)::text) THEN
    RAISE EXCEPTION 'owner must retain full history';
  END IF;
  IF NOT (v_state->'payload'->'settings' ? 'shopPrice') THEN RAISE EXCEPTION 'owner settings were filtered'; END IF;

  v_payload:=v_state->'payload';
  v_day:=v_payload->'days'->v_today;
  v_day:=jsonb_set(v_day,'{charityEntries}',(v_day->'charityEntries')||jsonb_build_array(
    jsonb_build_object('id','owner-charity','n',2,'createdAt',now()::text)
  ),true);
  v_payload:=jsonb_set(v_payload,ARRAY['days',v_today],v_day,true);
  v_expected:=(v_state->>'updated_at')::timestamptz;
  v_ok:=public.save_bakery_app_state(v_payload,v_expected);
  IF v_ok IS DISTINCT FROM true THEN RAISE EXCEPTION 'owner append-only save should succeed'; END IF;

  INSERT INTO public.bakery_shops(name) VALUES ('Owner shop') RETURNING id INTO v_shop;
  INSERT INTO public.bakery_shop_deliveries(shop_id,quantity,unit_price_riyal,created_by)
    VALUES(v_shop,2,34,auth.uid());
  INSERT INTO public.bakery_shop_payments(shop_id,amount_riyal,created_by)
    VALUES(v_shop,100,auth.uid());

  BEGIN
    UPDATE public.bakery_shop_deliveries SET quantity=3 WHERE shop_id=v_shop;
    RAISE EXCEPTION 'shop deliveries must be immutable';
  EXCEPTION WHEN insufficient_privilege OR SQLSTATE '55000' THEN NULL;
  END;
  BEGIN
    DELETE FROM public.bakery_shop_payments WHERE shop_id=v_shop;
    RAISE EXCEPTION 'shop payments must not be deleted';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  UPDATE public.bakery_shops SET name='Owner shop updated' WHERE id=v_shop;
END $$;
RESET ROLE;
RESET request.jwt.claims;

-- Unapproved roles and anon cannot use either RPC or raw tables.
SET ROLE authenticated;
SET request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000002","app_metadata":{"bakery_role":"guest"}}';
DO $$
BEGIN
  BEGIN
    PERFORM public.get_bakery_app_state();
    RAISE EXCEPTION 'guest role must not read bakery state';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
END $$;
RESET ROLE;
RESET request.jwt.claims;

SET ROLE anon;
SET request.jwt.claims='{}';
DO $$
BEGIN
  BEGIN
    PERFORM public.get_bakery_app_state();
    RAISE EXCEPTION 'anon must not read bakery state';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    EXECUTE 'SELECT count(*) FROM public.bakery_app_state';
    RAISE EXCEPTION 'anon must not read raw bakery state';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
END $$;
RESET ROLE;
RESET request.jwt.claims;
