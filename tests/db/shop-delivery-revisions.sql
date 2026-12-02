-- Contract tests for owner-only, append-only shop delivery corrections.
\set ON_ERROR_STOP on

SET ROLE authenticated;
SET request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000002","app_metadata":{"bakery_role":"owner"}}';

DO $$
DECLARE original public.bakery_shop_deliveries%ROWTYPE;
        corrected uuid;
        active_count integer;
        active_total numeric;
BEGIN
  SELECT * INTO original
  FROM public.bakery_shop_deliveries
  WHERE quantity=10
  ORDER BY created_at
  LIMIT 1;

  INSERT INTO public.bakery_shop_deliveries(
    shop_id,quantity,unit_price_riyal,payment_method,note,created_by,
    delivered_at,delivery_date,supersedes_id
  ) VALUES (
    original.shop_id,12,35,'cash','CI correction',
    '00000000-0000-4000-8000-000000000002',
    original.delivered_at,original.delivery_date,original.id
  ) RETURNING id INTO corrected;

  SELECT count(*),sum(total_riyal) INTO active_count,active_total
  FROM public.bakery_shop_deliveries d
  WHERE d.shop_id=original.shop_id
    AND NOT EXISTS (
      SELECT 1 FROM public.bakery_shop_deliveries newer
      WHERE newer.supersedes_id=d.id
    );

  IF active_count<>3 THEN
    RAISE EXCEPTION 'Expected three active deliveries after replacing one historical row, got %',active_count;
  END IF;

  IF active_total IS DISTINCT FROM 522.50::numeric THEN
    RAISE EXCEPTION 'Active totals must use the corrected 12 x 35 delivery once; expected 522.50, got %',active_total;
  END IF;

  BEGIN
    INSERT INTO public.bakery_shop_deliveries(
      shop_id,quantity,unit_price_riyal,payment_method,created_by,
      delivered_at,delivery_date,supersedes_id
    ) VALUES (
      original.shop_id,8,35,'debt',
      '00000000-0000-4000-8000-000000000002',
      original.delivered_at,original.delivery_date,original.id
    );
    RAISE EXCEPTION 'A delivery may not be corrected twice from the same version';
  EXCEPTION WHEN unique_violation THEN NULL;
  END;

  BEGIN
    UPDATE public.bakery_shop_deliveries SET quantity=99 WHERE id=original.id;
    RAISE EXCEPTION 'Direct delivery updates must remain forbidden';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
END $$;

RESET ROLE;
SET ROLE authenticated;
SET request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000002","app_metadata":{"bakery_role":"seller"}}';
DO $$
DECLARE original public.bakery_shop_deliveries%ROWTYPE;
BEGIN
  BEGIN
    INSERT INTO public.bakery_shop_deliveries(
      shop_id,quantity,unit_price_riyal,payment_method,created_by,
      delivered_at,delivery_date,supersedes_id
    ) VALUES (
      '00000000-0000-4000-8000-000000000001',13,35,'cash',
      '00000000-0000-4000-8000-000000000002',now(),(now() AT TIME ZONE 'Africa/Casablanca')::date,
      '00000000-0000-4000-8000-000000000099'
    );
    RAISE EXCEPTION 'Seller must not create delivery corrections';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
END $$;
RESET ROLE;
