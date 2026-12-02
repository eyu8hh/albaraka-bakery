-- Whole-rial database constraints. Disposable PostgreSQL only.
\set ON_ERROR_STOP on

SET ROLE authenticated;
SET request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000002","app_metadata":{"bakery_role":"owner"}}';

DO $whole_rial$
DECLARE
  shop_id_value uuid := '00000000-0000-4000-8000-000000000001';
  actor_id_value uuid := '00000000-0000-4000-8000-000000000002';
  now_value timestamptz := now();
  today_value date := (now() AT TIME ZONE 'Africa/Casablanca')::date;
BEGIN
  INSERT INTO public.bakery_shop_deliveries(
    shop_id,quantity,unit_price_riyal,payment_method,created_by,delivered_at,delivery_date
  ) VALUES (shop_id_value,1,34,'debt',actor_id_value,now_value,today_value);
  INSERT INTO public.bakery_shop_payments(
    shop_id,amount_riyal,created_by,paid_at,payment_date
  ) VALUES (shop_id_value,20,actor_id_value,now_value,today_value);

  BEGIN
    INSERT INTO public.bakery_shop_deliveries(
      shop_id,quantity,unit_price_riyal,payment_method,created_by,delivered_at,delivery_date
    ) VALUES (shop_id_value,1,34.5,'debt',actor_id_value,now_value,today_value);
    RAISE EXCEPTION 'fractional delivery unit price must be rejected';
  EXCEPTION WHEN check_violation THEN NULL;
  END;

  BEGIN
    INSERT INTO public.bakery_shop_payments(
      shop_id,amount_riyal,created_by,paid_at,payment_date
    ) VALUES (shop_id_value,20.5,actor_id_value,now_value,today_value);
    RAISE EXCEPTION 'fractional payment amount must be rejected';
  EXCEPTION WHEN check_violation THEN NULL;
  END;
END
$whole_rial$;

RESET ROLE;
RESET request.jwt.claims;

DO $catalog$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conrelid='public.bakery_shop_deliveries'::regclass
      AND conname='bakery_shop_deliveries_unit_price_whole_rial_check'
      AND convalidated
  ) THEN RAISE EXCEPTION 'delivery whole-rial constraint is missing or unvalidated'; END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conrelid='public.bakery_shop_payments'::regclass
      AND conname='bakery_shop_payments_amount_whole_rial_check'
      AND convalidated
  ) THEN RAISE EXCEPTION 'payment whole-rial constraint is missing or unvalidated'; END IF;
END
$catalog$;
