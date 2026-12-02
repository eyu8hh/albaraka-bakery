CREATE OR REPLACE FUNCTION private.bakery_guard_handover()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_day text;
  v_old_h jsonb;
  v_new_h jsonb;
  v_old_status text;
  v_new_status text;
  v_role text;
  v_username text;
  v_allow text;
BEGIN
  v_role := COALESCE(auth.jwt()->'app_metadata'->>'bakery_role','');
  SELECT u.raw_app_meta_data->>'bakery_username'
    INTO v_username
  FROM auth.users AS u
  WHERE u.id = auth.uid()
    AND u.raw_app_meta_data->>'bakery_role' = 'seller'
    AND u.deleted_at IS NULL
    AND (u.banned_until IS NULL OR u.banned_until < now());

  v_allow := COALESCE(pg_catalog.current_setting('bakery.allow_handover_accept', true), '');

  FOR v_day IN
    SELECT day_key
    FROM (
      SELECT jsonb_object_keys(COALESCE(OLD.payload->'days','{}'::jsonb)) AS day_key
      UNION
      SELECT jsonb_object_keys(COALESCE(NEW.payload->'days','{}'::jsonb)) AS day_key
    ) AS day_keys
  LOOP
    v_old_h := COALESCE(OLD.payload->'days'->v_day->'handover','{}'::jsonb);
    v_new_h := COALESCE(NEW.payload->'days'->v_day->'handover','{}'::jsonb);
    v_old_status := COALESCE(v_old_h->>'status','');
    v_new_status := COALESCE(v_new_h->>'status','');

    IF v_old_status IN ('pending','accepted') THEN
      IF v_new_h IS DISTINCT FROM v_old_h THEN
        IF NOT (
          v_old_status = 'pending'
          AND v_new_status = 'accepted'
          AND v_allow = 'true'
          AND auth.uid() IS NOT NULL
          AND v_role = 'seller'
          AND v_username IS NOT NULL
          AND v_new_h->>'to' = v_username
          AND v_new_h->>'acceptedBy' = auth.uid()::text
          AND v_new_h->>'confirmedBy' = auth.uid()::text
          AND COALESCE((v_new_h->>'confirmed')::boolean,false) = true
          AND v_old_h->>'requestedBy' IS DISTINCT FROM auth.uid()::text
        ) THEN
          RAISE EXCEPTION 'handover requests and accepted handovers are immutable' USING ERRCODE='55000';
        END IF;
      END IF;
    ELSIF v_new_status = 'pending' THEN
      IF auth.uid() IS NULL OR v_role <> 'seller' OR v_username IS NULL
         OR v_new_h->>'from' IS DISTINCT FROM v_username
         OR v_new_h->>'requestedBy' IS DISTINCT FROM auth.uid()::text
         OR COALESCE(v_new_h->>'to','') = ''
         OR v_new_h->>'to' = v_username THEN
        RAISE EXCEPTION 'only the signed-in seller can create their own handover request' USING ERRCODE='42501';
      END IF;

      IF NOT EXISTS (
        SELECT 1 FROM auth.users AS recipient
        WHERE recipient.raw_app_meta_data->>'bakery_role' = 'seller'
          AND recipient.raw_app_meta_data->>'bakery_username' = v_new_h->>'to'
          AND recipient.deleted_at IS NULL
          AND (recipient.banned_until IS NULL OR recipient.banned_until < now())
      ) THEN
        RAISE EXCEPTION 'handover recipient must be an active seller account' USING ERRCODE='42501';
      END IF;
    ELSIF v_new_status = 'accepted' THEN
      RAISE EXCEPTION 'handover acceptance must use the dedicated acceptance RPC' USING ERRCODE='42501';
    END IF;
  END LOOP;

  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.bakery_accept_handover(p_day text)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_username text;
  v_payload jsonb;
  v_handover jsonb;
  v_updated_handover jsonb;
  v_today text;
  v_now timestamptz := clock_timestamp();
BEGIN
  IF auth.uid() IS NULL OR COALESCE(auth.jwt()->'app_metadata'->>'bakery_role','') <> 'seller' THEN
    RAISE EXCEPTION 'signed-in seller account required' USING ERRCODE='42501';
  END IF;

  SELECT u.raw_app_meta_data->>'bakery_username'
    INTO v_username
  FROM auth.users AS u
  WHERE u.id = auth.uid()
    AND u.raw_app_meta_data->>'bakery_role' = 'seller'
    AND u.deleted_at IS NULL
    AND (u.banned_until IS NULL OR u.banned_until < now());

  IF v_username IS NULL OR v_username = '' THEN
    RAISE EXCEPTION 'active seller account not found' USING ERRCODE='42501';
  END IF;

  v_today := (now() AT TIME ZONE 'Africa/Casablanca')::date::text;
  IF p_day IS DISTINCT FROM v_today THEN
    RAISE EXCEPTION 'handover acceptance is only available for today' USING ERRCODE='42501';
  END IF;

  SELECT state.payload INTO v_payload
  FROM public.bakery_app_state AS state
  WHERE state.id = 1
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'bakery state not found' USING ERRCODE='P0002';
  END IF;

  v_handover := COALESCE(v_payload->'days'->p_day->'handover','{}'::jsonb);
  IF v_handover->>'status' IS DISTINCT FROM 'pending'
     OR v_handover->>'to' IS DISTINCT FROM v_username
     OR v_handover->>'from' IS NULL
     OR v_handover->>'from' = v_username
     OR v_handover->>'requestedBy' IS NULL
     OR v_handover->>'requestedBy' = auth.uid()::text THEN
    RAISE EXCEPTION 'no pending handover addressed to this seller account' USING ERRCODE='55000';
  END IF;

  v_updated_handover := v_handover || pg_catalog.jsonb_build_object(
    'status','accepted','confirmed',true,'confirmedAt',v_now,
    'confirmedBy',auth.uid(),'acceptedBy',auth.uid()
  );
  PERFORM pg_catalog.set_config('bakery.allow_handover_accept','true',true);

  UPDATE public.bakery_app_state
     SET payload = pg_catalog.jsonb_set(payload,ARRAY['days',p_day,'handover'],v_updated_handover,false),
         updated_by = auth.uid()
   WHERE id = 1;
  RETURN FOUND;
END;
$function$;

CREATE OR REPLACE FUNCTION public.accept_bakery_handover(p_day text)
RETURNS boolean
LANGUAGE sql
SECURITY INVOKER
SET search_path = ''
AS $function$
  SELECT private.bakery_accept_handover(p_day);
$function$;

REVOKE ALL ON FUNCTION private.bakery_guard_handover() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.bakery_accept_handover(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.bakery_accept_handover(text) TO authenticated;
REVOKE ALL ON FUNCTION public.accept_bakery_handover(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.accept_bakery_handover(text) TO authenticated;

DROP TRIGGER IF EXISTS bakery_state_guard_handover ON public.bakery_app_state;
CREATE TRIGGER bakery_state_guard_handover
BEFORE UPDATE OF payload ON public.bakery_app_state
FOR EACH ROW EXECUTE FUNCTION private.bakery_guard_handover();
