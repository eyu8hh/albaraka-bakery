-- Secure the legacy shared JSONB state without changing or rewriting existing production rows.
-- The browser may call only the scoped public RPCs. Direct table access is denied.
-- Authorization uses trusted app_metadata, never user_metadata.

CREATE SCHEMA IF NOT EXISTS private;
REVOKE ALL ON SCHEMA private FROM PUBLIC, anon;
GRANT USAGE ON SCHEMA private TO authenticated;

-- One-time in-database safety snapshot before changing privileges/functions.
-- This migration does not rewrite the operating data; the snapshot supports rollback verification.
CREATE TABLE IF NOT EXISTS private.bakery_predeploy_backup_20261202 (
  snapshot_at timestamptz NOT NULL DEFAULT now(),
  app_state jsonb NOT NULL,
  shops jsonb NOT NULL,
  deliveries jsonb NOT NULL,
  payments jsonb NOT NULL
);
INSERT INTO private.bakery_predeploy_backup_20261202(app_state,shops,deliveries,payments)
SELECT
  COALESCE((SELECT to_jsonb(state) FROM public.bakery_app_state AS state WHERE state.id=1),'{}'::jsonb),
  COALESCE((SELECT jsonb_agg(to_jsonb(shop) ORDER BY shop.id) FROM public.bakery_shops AS shop),'[]'::jsonb),
  COALESCE((SELECT jsonb_agg(to_jsonb(delivery) ORDER BY delivery.id) FROM public.bakery_shop_deliveries AS delivery),'[]'::jsonb),
  COALESCE((SELECT jsonb_agg(to_jsonb(payment) ORDER BY payment.id) FROM public.bakery_shop_payments AS payment),'[]'::jsonb)
WHERE NOT EXISTS (SELECT 1 FROM private.bakery_predeploy_backup_20261202);
REVOKE ALL ON TABLE private.bakery_predeploy_backup_20261202 FROM PUBLIC, anon, authenticated;
COMMENT ON TABLE private.bakery_predeploy_backup_20261202 IS
  'One-time pre-deployment snapshot of the four bakery tables before the 2026-12-02 RLS/RPC hardening migration; keep private until separately exported and verified.';

CREATE OR REPLACE FUNCTION private.bakery_assert_append_only(p_old jsonb, p_new jsonb, p_label text)
RETURNS void
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE
  v_item jsonb;
BEGIN
  IF jsonb_typeof(COALESCE(p_old, '[]'::jsonb)) IS DISTINCT FROM 'array'
     OR jsonb_typeof(COALESCE(p_new, '[]'::jsonb)) IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'invalid append-only array: %', p_label USING ERRCODE='22023';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM jsonb_array_elements(COALESCE(p_new, '[]'::jsonb)) AS item(value)
    WHERE NOT (item.value ? 'id') OR COALESCE(item.value->>'id','')=''
  ) THEN
    RAISE EXCEPTION 'every append-only record requires a stable id: %', p_label USING ERRCODE='22023';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM jsonb_array_elements(COALESCE(p_new, '[]'::jsonb)) AS item(value)
    WHERE item.value ? 'id'
    GROUP BY item.value->>'id'
    HAVING count(*) > 1
  ) THEN
    RAISE EXCEPTION 'duplicate record id in %', p_label USING ERRCODE='23505';
  END IF;

  IF p_label LIKE '%charityEntries' THEN
    FOR v_item IN
      SELECT item.value
      FROM jsonb_array_elements(COALESCE(p_new, '[]'::jsonb)) AS item(value)
      WHERE NOT (COALESCE(p_old,'[]'::jsonb) @> jsonb_build_array(item.value))
    LOOP
      IF COALESCE(v_item->>'createdAt','')='' OR COALESCE(v_item->>'n','')='' THEN
        RAISE EXCEPTION 'each charity entry requires an amount and creation timestamp' USING ERRCODE='22023';
      END IF;
      IF (v_item->>'n')::numeric<=0 OR trunc((v_item->>'n')::numeric)<>(v_item->>'n')::numeric THEN
        RAISE EXCEPTION 'charity bread quantity must be a positive whole number' USING ERRCODE='22023';
      END IF;
      PERFORM (v_item->>'createdAt')::timestamptz;
    END LOOP;
  END IF;

  FOR v_item IN
    SELECT item.value FROM jsonb_array_elements(COALESCE(p_old, '[]'::jsonb)) AS item(value)
  LOOP
    IF NOT (COALESCE(p_new, '[]'::jsonb) @> jsonb_build_array(v_item)) THEN
      RAISE EXCEPTION 'posted record in % is immutable; append a correction instead', p_label
        USING ERRCODE='55000';
    END IF;
  END LOOP;
END;
$function$;

CREATE OR REPLACE FUNCTION private.bakery_assert_names_append_only(p_old jsonb, p_new jsonb)
RETURNS void
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE
  v_name text;
BEGIN
  IF jsonb_typeof(COALESCE(p_old, '[]'::jsonb)) IS DISTINCT FROM 'array'
     OR jsonb_typeof(COALESCE(p_new, '[]'::jsonb)) IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'invalid worker name list' USING ERRCODE='22023';
  END IF;
  FOR v_name IN SELECT value FROM jsonb_array_elements_text(COALESCE(p_old, '[]'::jsonb)) AS x(value)
  LOOP
    IF NOT (COALESCE(p_new, '[]'::jsonb) @> jsonb_build_array(v_name)) THEN
      RAISE EXCEPTION 'worker names cannot be removed' USING ERRCODE='55000';
    END IF;
  END LOOP;
END;
$function$;

CREATE OR REPLACE FUNCTION private.bakery_get_state()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_role text;
  v_payload jsonb;
  v_updated_at timestamptz;
  v_today text;
  v_previous text;
  v_days jsonb := '{}'::jsonb;
  v_previous_day jsonb;
  v_today_day jsonb;
  v_filtered jsonb;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'authenticated bakery account required' USING ERRCODE='42501';
  END IF;

  v_role := COALESCE(auth.jwt()->'app_metadata'->>'bakery_role', '');
  IF v_role NOT IN ('owner','seller') THEN
    RAISE EXCEPTION 'not authorized' USING ERRCODE='42501';
  END IF;

  SELECT state.payload, state.updated_at
    INTO v_payload, v_updated_at
  FROM public.bakery_app_state AS state
  WHERE state.id = 1;

  IF NOT FOUND THEN
    RETURN NULL;
  END IF;

  IF v_role = 'owner' THEN
    RETURN jsonb_build_object('payload', v_payload, 'updated_at', v_updated_at);
  END IF;

  v_today := (now() AT TIME ZONE 'Africa/Casablanca')::date::text;
  SELECT max(day_key)
    INTO v_previous
  FROM jsonb_object_keys(COALESCE(v_payload->'days','{}'::jsonb)) AS days(day_key)
  WHERE day_key < v_today;

  IF v_previous IS NOT NULL THEN
    v_previous_day := v_payload->'days'->v_previous;
    v_days := v_days || jsonb_build_object(
      v_previous,
      jsonb_build_object('float', v_previous_day->'float')
    );
  END IF;

  IF COALESCE(v_payload->'days','{}'::jsonb) ? v_today THEN
    v_today_day := v_payload->'days'->v_today;
    v_days := v_days || jsonb_build_object(v_today, v_today_day - 'snap');
  END IF;

  v_filtered := jsonb_build_object(
    'settings', jsonb_build_object(
      'price', v_payload->'settings'->'price',
      'dough', v_payload->'settings'->'dough',
      'cook', v_payload->'settings'->'cook',
      'seller', v_payload->'settings'->'seller',
      'float', v_payload->'settings'->'float'
    ),
    'days', v_days,
    'ledger', COALESCE(v_payload->'ledger','[]'::jsonb),
    'workerNames', COALESCE(v_payload->'workerNames','[]'::jsonb)
  );

  RETURN jsonb_build_object('payload', v_filtered, 'updated_at', v_updated_at);
END;
$function$;

CREATE OR REPLACE FUNCTION private.bakery_save_state(p_payload jsonb, p_expected_updated_at timestamptz)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_role text;
  v_current jsonb;
  v_updated_at timestamptz;
  v_new_payload jsonb;
  v_old_day jsonb;
  v_new_day jsonb;
  v_days jsonb;
  v_ledger jsonb;
  v_old_ledger jsonb;
  v_workers jsonb;
  v_old_workers jsonb;
  v_today text;
  v_previous text;
  v_day_key text;
  v_field text;
  v_item jsonb;
  v_changed integer;
  v_expected_float jsonb;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'authenticated bakery account required' USING ERRCODE='42501';
  END IF;

  v_role := COALESCE(auth.jwt()->'app_metadata'->>'bakery_role', '');
  IF v_role NOT IN ('owner','seller') THEN
    RAISE EXCEPTION 'not authorized' USING ERRCODE='42501';
  END IF;

  IF jsonb_typeof(p_payload) IS DISTINCT FROM 'object'
     OR jsonb_typeof(p_payload->'days') IS DISTINCT FROM 'object'
     OR jsonb_typeof(COALESCE(p_payload->'ledger','[]'::jsonb)) IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'invalid bakery state payload' USING ERRCODE='22023';
  END IF;

  SELECT state.payload, state.updated_at
    INTO v_current, v_updated_at
  FROM public.bakery_app_state AS state
  WHERE state.id = 1
  FOR UPDATE;

  IF NOT FOUND THEN
    IF v_role <> 'owner' OR p_expected_updated_at IS NOT NULL THEN
      RETURN false;
    END IF;
    PERFORM private.bakery_assert_append_only('[]'::jsonb, COALESCE(p_payload->'ledger','[]'::jsonb), 'ledger');
    PERFORM private.bakery_assert_names_append_only('[]'::jsonb, COALESCE(p_payload->'workerNames','[]'::jsonb));
    INSERT INTO public.bakery_app_state(id,payload,updated_by)
    VALUES (1,p_payload,auth.uid());
    RETURN true;
  END IF;

  IF v_updated_at IS DISTINCT FROM p_expected_updated_at THEN
    RETURN false;
  END IF;

  v_old_ledger := COALESCE(v_current->'ledger','[]'::jsonb);
  v_ledger := COALESCE(p_payload->'ledger','[]'::jsonb);
  PERFORM private.bakery_assert_append_only(v_old_ledger,v_ledger,'ledger');

  v_old_workers := COALESCE(v_current->'workerNames','[]'::jsonb);
  v_workers := COALESCE(p_payload->'workerNames','[]'::jsonb);
  PERFORM private.bakery_assert_names_append_only(v_old_workers,v_workers);

  IF v_role = 'owner' THEN
    FOR v_day_key IN
      SELECT day_key FROM jsonb_object_keys(COALESCE(v_current->'days','{}'::jsonb)) AS days(day_key)
    LOOP
      IF NOT (p_payload->'days' ? v_day_key) THEN
        RAISE EXCEPTION 'daily records cannot be removed: %', v_day_key USING ERRCODE='55000';
      END IF;
      v_old_day := v_current->'days'->v_day_key;
      v_new_day := p_payload->'days'->v_day_key;
      FOREACH v_field IN ARRAY ARRAY['charges','waste','extras','charityEntries']
      LOOP
        PERFORM private.bakery_assert_append_only(
          COALESCE(v_old_day->v_field,'[]'::jsonb),
          COALESCE(v_new_day->v_field,'[]'::jsonb),
          v_day_key||'.'||v_field
        );
      END LOOP;
      IF COALESCE(v_old_day->'charity','""'::jsonb) IS DISTINCT FROM COALESCE(v_new_day->'charity','""'::jsonb) THEN
        RAISE EXCEPTION 'legacy charity totals are immutable; add a new dated charity entry' USING ERRCODE='55000';
      END IF;
    END LOOP;
    v_new_payload := p_payload;
  ELSE
    v_today := (now() AT TIME ZONE 'Africa/Casablanca')::date::text;
    SELECT max(day_key)
      INTO v_previous
    FROM jsonb_object_keys(COALESCE(v_current->'days','{}'::jsonb)) AS days(day_key)
    WHERE day_key < v_today;

    FOR v_day_key IN
      SELECT day_key FROM jsonb_object_keys(COALESCE(p_payload->'days','{}'::jsonb)) AS days(day_key)
    LOOP
      IF v_day_key <> v_today AND v_day_key IS DISTINCT FROM v_previous THEN
        RAISE EXCEPTION 'seller may only submit today and the opening-balance reference day' USING ERRCODE='42501';
      END IF;
    END LOOP;

    v_new_day := p_payload->'days'->v_today;
    IF jsonb_typeof(v_new_day) IS DISTINCT FROM 'object' THEN
      RAISE EXCEPTION 'today operation is required' USING ERRCODE='22023';
    END IF;
    v_old_day := COALESCE(v_current->'days'->v_today,'{}'::jsonb);
    IF NOT (v_new_day ? 'snap') AND (v_old_day ? 'snap') THEN
      v_new_day := v_new_day || jsonb_build_object('snap',v_old_day->'snap');
    END IF;

    FOREACH v_field IN ARRAY ARRAY['charges','waste','extras','charityEntries']
    LOOP
      PERFORM private.bakery_assert_append_only(
        COALESCE(v_old_day->v_field,'[]'::jsonb),
        COALESCE(v_new_day->v_field,'[]'::jsonb),
        'today.'||v_field
      );
    END LOOP;

    IF COALESCE(v_old_day->'charity','null'::jsonb) IS DISTINCT FROM COALESCE(v_new_day->'charity','null'::jsonb) THEN
      RAISE EXCEPTION 'legacy charity totals are immutable; add a new dated charity entry' USING ERRCODE='55000';
    END IF;

    IF v_old_day ? 'price' THEN
      IF v_new_day->'price' IS DISTINCT FROM v_old_day->'price' THEN
        RAISE EXCEPTION 'seller cannot change the daily price' USING ERRCODE='42501';
      END IF;
    ELSIF v_new_day->'price' IS DISTINCT FROM v_current->'settings'->'price' THEN
      RAISE EXCEPTION 'seller cannot change the daily price' USING ERRCODE='42501';
    END IF;

    IF v_old_day ? 'float' THEN
      IF v_new_day->'float' IS DISTINCT FROM v_old_day->'float' THEN
        RAISE EXCEPTION 'seller cannot change the opening cash float' USING ERRCODE='42501';
      END IF;
    ELSE
      v_expected_float := COALESCE(
        v_current->'days'->COALESCE(v_previous,'') -> 'float',
        v_current->'settings'->'float'
      );
      IF v_new_day->'float' IS DISTINCT FROM v_expected_float THEN
        RAISE EXCEPTION 'seller cannot change the opening cash float' USING ERRCODE='42501';
      END IF;
    END IF;

    FOR v_item IN
      SELECT entry.value
      FROM jsonb_array_elements(v_ledger) AS entry(value)
      WHERE NOT (v_old_ledger @> jsonb_build_array(entry.value))
    LOOP
      IF v_item->>'date' IS DISTINCT FROM v_today
         OR COALESCE(v_item->>'type','') NOT IN ('debt','pay')
         OR COALESCE(v_item->>'name','') = ''
         OR COALESCE((v_item->>'amt')::numeric,0) <= 0 THEN
        RAISE EXCEPTION 'seller may append only valid debt/payment entries dated today' USING ERRCODE='42501';
      END IF;
    END LOOP;

    v_days := COALESCE(v_current->'days','{}'::jsonb) || jsonb_build_object(v_today,v_new_day);
    v_new_payload := v_current || jsonb_build_object(
      'days',v_days,
      'ledger',v_ledger,
      'workerNames',v_workers
    );
  END IF;

  UPDATE public.bakery_app_state
     SET payload = v_new_payload,
         updated_by = auth.uid()
   WHERE id = 1 AND updated_at = v_updated_at;
  GET DIAGNOSTICS v_changed = ROW_COUNT;
  RETURN v_changed = 1;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_bakery_app_state()
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $function$
  SELECT private.bakery_get_state();
$function$;

CREATE OR REPLACE FUNCTION public.save_bakery_app_state(p_payload jsonb, p_expected_updated_at timestamptz)
RETURNS boolean
LANGUAGE sql
SECURITY INVOKER
SET search_path = ''
AS $function$
  SELECT private.bakery_save_state(p_payload,p_expected_updated_at);
$function$;

REVOKE ALL ON FUNCTION private.bakery_assert_append_only(jsonb,jsonb,text) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.bakery_assert_names_append_only(jsonb,jsonb) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.bakery_get_state() FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION private.bakery_save_state(jsonb,timestamptz) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION private.bakery_get_state() TO authenticated;
GRANT EXECUTE ON FUNCTION private.bakery_save_state(jsonb,timestamptz) TO authenticated;

REVOKE ALL ON FUNCTION public.get_bakery_app_state() FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION public.save_bakery_app_state(jsonb,timestamptz) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.get_bakery_app_state() TO authenticated;
GRANT EXECUTE ON FUNCTION public.save_bakery_app_state(jsonb,timestamptz) TO authenticated;

DROP POLICY IF EXISTS bakery_state_two_roles_all ON public.bakery_app_state;
DROP POLICY IF EXISTS bakery_shops_two_roles_all ON public.bakery_shops;
DROP POLICY IF EXISTS bakery_deliveries_two_roles_all ON public.bakery_shop_deliveries;
DROP POLICY IF EXISTS bakery_payments_two_roles_all ON public.bakery_shop_payments;

ALTER TABLE public.bakery_app_state ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.bakery_shops ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.bakery_shop_deliveries ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.bakery_shop_payments ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.bakery_app_state FROM PUBLIC,anon,authenticated;
REVOKE ALL ON TABLE public.bakery_shops FROM PUBLIC,anon,authenticated;
REVOKE ALL ON TABLE public.bakery_shop_deliveries FROM PUBLIC,anon,authenticated;
REVOKE ALL ON TABLE public.bakery_shop_payments FROM PUBLIC,anon,authenticated;

GRANT SELECT,INSERT,UPDATE ON TABLE public.bakery_shops TO authenticated;
GRANT SELECT,INSERT ON TABLE public.bakery_shop_deliveries TO authenticated;
GRANT SELECT,INSERT ON TABLE public.bakery_shop_payments TO authenticated;

CREATE POLICY bakery_shops_owner_select ON public.bakery_shops
  FOR SELECT TO authenticated
  USING ((SELECT auth.jwt())->'app_metadata'->>'bakery_role'='owner');
CREATE POLICY bakery_shops_owner_insert ON public.bakery_shops
  FOR INSERT TO authenticated
  WITH CHECK ((SELECT auth.jwt())->'app_metadata'->>'bakery_role'='owner');
CREATE POLICY bakery_shops_owner_update ON public.bakery_shops
  FOR UPDATE TO authenticated
  USING ((SELECT auth.jwt())->'app_metadata'->>'bakery_role'='owner')
  WITH CHECK ((SELECT auth.jwt())->'app_metadata'->>'bakery_role'='owner');

CREATE POLICY bakery_deliveries_owner_select ON public.bakery_shop_deliveries
  FOR SELECT TO authenticated
  USING ((SELECT auth.jwt())->'app_metadata'->>'bakery_role'='owner');
CREATE POLICY bakery_deliveries_owner_insert ON public.bakery_shop_deliveries
  FOR INSERT TO authenticated
  WITH CHECK ((SELECT auth.jwt())->'app_metadata'->>'bakery_role'='owner');

CREATE POLICY bakery_payments_owner_select ON public.bakery_shop_payments
  FOR SELECT TO authenticated
  USING ((SELECT auth.jwt())->'app_metadata'->>'bakery_role'='owner');
CREATE POLICY bakery_payments_owner_insert ON public.bakery_shop_payments
  FOR INSERT TO authenticated
  WITH CHECK ((SELECT auth.jwt())->'app_metadata'->>'bakery_role'='owner');

CREATE OR REPLACE FUNCTION private.reject_bakery_history_mutation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
BEGIN
  RAISE EXCEPTION 'posted bakery history is immutable; append a correction entry instead'
    USING ERRCODE='55000';
END;
$function$;
REVOKE ALL ON FUNCTION private.reject_bakery_history_mutation() FROM PUBLIC,anon,authenticated;

DROP TRIGGER IF EXISTS bakery_shop_deliveries_immutable ON public.bakery_shop_deliveries;
CREATE TRIGGER bakery_shop_deliveries_immutable
  BEFORE UPDATE OR DELETE ON public.bakery_shop_deliveries
  FOR EACH ROW EXECUTE FUNCTION private.reject_bakery_history_mutation();

DROP TRIGGER IF EXISTS bakery_shop_payments_immutable ON public.bakery_shop_payments;
CREATE TRIGGER bakery_shop_payments_immutable
  BEFORE UPDATE OR DELETE ON public.bakery_shop_payments
  FOR EACH ROW EXECUTE FUNCTION private.reject_bakery_history_mutation();

DO $publication$
BEGIN
  IF EXISTS (
    SELECT 1 FROM pg_publication_tables
    WHERE pubname='supabase_realtime' AND schemaname='public' AND tablename='bakery_app_state'
  ) THEN
    ALTER PUBLICATION supabase_realtime DROP TABLE public.bakery_app_state;
  END IF;
END;
$publication$;
