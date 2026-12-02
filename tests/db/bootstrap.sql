-- Disposable PostgreSQL 17 mirror of the verified production schema. Test only; never apply to production.
CREATE ROLE anon NOLOGIN;
CREATE ROLE authenticated NOLOGIN;
CREATE ROLE service_role NOLOGIN BYPASSRLS;
CREATE SCHEMA auth;
CREATE SCHEMA extensions;
CREATE EXTENSION pgcrypto WITH SCHEMA extensions;
CREATE TABLE auth.users (id uuid PRIMARY KEY);
CREATE FUNCTION auth.jwt() RETURNS jsonb LANGUAGE sql STABLE AS $$
  SELECT COALESCE(NULLIF(current_setting('request.jwt.claims', true), '')::jsonb, '{}'::jsonb);
$$;
CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS $$
  SELECT NULLIF(auth.jwt() ->> 'sub', '')::uuid;
$$;
GRANT USAGE ON SCHEMA auth TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION auth.jwt() TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION auth.uid() TO anon, authenticated, service_role;
GRANT USAGE ON SCHEMA public TO anon, authenticated, service_role;

CREATE TABLE public.bakery_app_state (
  id smallint NOT NULL DEFAULT 1,
  payload jsonb NOT NULL DEFAULT '{"days": {}, "ledger": [], "settings": {"cook": 0, "dough": 0, "float": 0, "price": 0, "seller": 0}}'::jsonb,
  updated_at timestamptz NOT NULL DEFAULT now(),
  updated_by uuid REFERENCES auth.users(id),
  CONSTRAINT bakery_app_state_pkey PRIMARY KEY (id),
  CONSTRAINT bakery_app_state_id_check CHECK (id = 1)
);
CREATE TABLE public.bakery_shops (
  id uuid NOT NULL DEFAULT gen_random_uuid(),
  name text NOT NULL,
  is_active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT bakery_shops_pkey PRIMARY KEY (id),
  CONSTRAINT bakery_shops_name_check CHECK (length(trim(name)) >= 1 AND length(trim(name)) <= 120)
);
CREATE TABLE public.bakery_shop_deliveries (
  id uuid NOT NULL DEFAULT gen_random_uuid(),
  shop_id uuid NOT NULL REFERENCES public.bakery_shops(id),
  quantity integer NOT NULL CHECK (quantity > 0),
  unit_price_riyal numeric(12,2) NOT NULL CHECK (unit_price_riyal >= 0),
  payment_method text NOT NULL DEFAULT 'debt' CHECK (payment_method IN ('cash','debt')),
  total_riyal numeric(14,2) GENERATED ALWAYS AS (quantity::numeric * unit_price_riyal) STORED,
  delivered_at timestamptz NOT NULL DEFAULT now(),
  delivery_date date NOT NULL DEFAULT ((now() AT TIME ZONE 'Africa/Casablanca')::date),
  note text,
  created_by uuid REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT bakery_shop_deliveries_pkey PRIMARY KEY (id)
);
CREATE TABLE public.bakery_shop_payments (
  id uuid NOT NULL DEFAULT gen_random_uuid(),
  shop_id uuid NOT NULL REFERENCES public.bakery_shops(id),
  amount_riyal numeric(14,2) NOT NULL CHECK (amount_riyal > 0),
  paid_at timestamptz NOT NULL DEFAULT now(),
  payment_date date NOT NULL DEFAULT ((now() AT TIME ZONE 'Africa/Casablanca')::date),
  note text,
  created_by uuid REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT bakery_shop_payments_pkey PRIMARY KEY (id)
);

CREATE INDEX bakery_app_state_updated_by_idx ON public.bakery_app_state(updated_by);
CREATE INDEX bakery_deliveries_shop_date_idx ON public.bakery_shop_deliveries(shop_id, delivery_date DESC, delivered_at DESC);
CREATE INDEX bakery_shop_deliveries_created_by_idx ON public.bakery_shop_deliveries(created_by);
CREATE INDEX bakery_shop_payments_created_by_idx ON public.bakery_shop_payments(created_by);
CREATE INDEX bakery_shop_payments_shop_date_idx ON public.bakery_shop_payments(shop_id, payment_date DESC, paid_at DESC);
CREATE UNIQUE INDEX bakery_shops_active_name_uq ON public.bakery_shops(lower(trim(name))) WHERE is_active = true;

ALTER TABLE public.bakery_app_state ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.bakery_shops ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.bakery_shop_deliveries ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.bakery_shop_payments ENABLE ROW LEVEL SECURITY;

CREATE POLICY bakery_state_two_roles_all ON public.bakery_app_state FOR ALL TO authenticated
USING ((((SELECT auth.jwt()) -> 'app_metadata') ->> 'bakery_role') IN ('owner','seller'))
WITH CHECK ((((SELECT auth.jwt()) -> 'app_metadata') ->> 'bakery_role') IN ('owner','seller'));
CREATE POLICY bakery_shops_two_roles_all ON public.bakery_shops FOR ALL TO authenticated
USING ((((SELECT auth.jwt()) -> 'app_metadata') ->> 'bakery_role') IN ('owner','seller'))
WITH CHECK ((((SELECT auth.jwt()) -> 'app_metadata') ->> 'bakery_role') IN ('owner','seller'));
CREATE POLICY bakery_deliveries_two_roles_all ON public.bakery_shop_deliveries FOR ALL TO authenticated
USING ((((SELECT auth.jwt()) -> 'app_metadata') ->> 'bakery_role') IN ('owner','seller'))
WITH CHECK ((((SELECT auth.jwt()) -> 'app_metadata') ->> 'bakery_role') IN ('owner','seller'));
CREATE POLICY bakery_payments_two_roles_all ON public.bakery_shop_payments FOR ALL TO authenticated
USING ((((SELECT auth.jwt()) -> 'app_metadata') ->> 'bakery_role') IN ('owner','seller'))
WITH CHECK ((((SELECT auth.jwt()) -> 'app_metadata') ->> 'bakery_role') IN ('owner','seller'));

GRANT SELECT, INSERT, UPDATE, DELETE ON public.bakery_app_state, public.bakery_shops, public.bakery_shop_deliveries, public.bakery_shop_payments TO authenticated;

CREATE FUNCTION public.bakery_touch_updated_at() RETURNS trigger LANGUAGE plpgsql SET search_path TO '' AS $$
BEGIN NEW.updated_at = now(); RETURN NEW; END;
$$;
CREATE TRIGGER bakery_state_touch_updated_at BEFORE UPDATE ON public.bakery_app_state FOR EACH ROW EXECUTE FUNCTION public.bakery_touch_updated_at();
CREATE TRIGGER bakery_shops_touch_updated_at BEFORE UPDATE ON public.bakery_shops FOR EACH ROW EXECUTE FUNCTION public.bakery_touch_updated_at();

CREATE FUNCTION public.save_bakery_app_state(p_payload jsonb, p_expected_updated_at timestamptz)
RETURNS boolean LANGUAGE plpgsql SECURITY INVOKER SET search_path TO '' AS $$
DECLARE changed integer;
BEGIN
  IF (auth.jwt() -> 'app_metadata' ->> 'bakery_role') NOT IN ('owner','seller') THEN
    RAISE EXCEPTION 'not authorized' USING errcode = '42501';
  END IF;
  UPDATE public.bakery_app_state
     SET payload = p_payload, updated_at = now(), updated_by = auth.uid()
   WHERE id = 1 AND updated_at = p_expected_updated_at;
  GET DIAGNOSTICS changed = ROW_COUNT;
  RETURN changed = 1;
END;
$$;
GRANT EXECUTE ON FUNCTION public.save_bakery_app_state(jsonb,timestamptz) TO authenticated;

GRANT USAGE ON SCHEMA extensions TO authenticated;
GRANT EXECUTE ON FUNCTION extensions.digest(bytea,text) TO authenticated;
