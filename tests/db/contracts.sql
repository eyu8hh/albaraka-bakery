-- Assertions against the disposable PostgreSQL mirror.
\set ON_ERROR_STOP on
INSERT INTO auth.users(id) VALUES ('00000000-0000-4000-8000-000000000002');
INSERT INTO public.bakery_app_state(id,payload,updated_by)
VALUES (1,'{"days":{},"ledger":[],"settings":{}}','00000000-0000-4000-8000-000000000002');

DO $$
DECLARE n integer; secdef boolean; cfg text[];
BEGIN
 SELECT count(*) INTO n FROM pg_class c JOIN pg_namespace s ON s.oid=c.relnamespace
 WHERE s.nspname='public' AND c.relname LIKE 'bakery_%' AND c.relrowsecurity;
 IF n<>4 THEN RAISE EXCEPTION 'Expected RLS on four bakery tables, found %',n; END IF;
 SELECT p.prosecdef,p.proconfig INTO secdef,cfg FROM pg_proc p JOIN pg_namespace s ON s.oid=p.pronamespace
 WHERE s.nspname='public' AND p.proname='save_bakery_app_state';
 IF secdef IS DISTINCT FROM false THEN RAISE EXCEPTION 'Save RPC must remain SECURITY INVOKER'; END IF;
 IF NOT ('search_path=""'=ANY(cfg)) THEN RAISE EXCEPTION 'Save RPC must use empty search_path'; END IF;
END $$;

SET ROLE authenticated;
SET request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000002","app_metadata":{"bakery_role":"seller"}}';
DO $$
DECLARE expected timestamptz; ok boolean; actor uuid; n integer;
BEGIN
 SELECT count(*) INTO n FROM public.bakery_app_state;
 IF n<>1 THEN RAISE EXCEPTION 'Seller cannot see shared state'; END IF;
 SELECT updated_at INTO expected FROM public.bakery_app_state WHERE id=1;
 ok:=public.save_bakery_app_state('{"from":"seller-ci"}',expected);
 IF ok IS DISTINCT FROM true THEN RAISE EXCEPTION 'Expected optimistic save to succeed'; END IF;
 SELECT updated_by INTO actor FROM public.bakery_app_state WHERE id=1;
 IF actor IS DISTINCT FROM '00000000-0000-4000-8000-000000000002'::uuid THEN RAISE EXCEPTION 'updated_by actor mismatch'; END IF;
 ok:=public.save_bakery_app_state('{"stale":true}',expected);
 IF ok IS DISTINCT FROM false THEN RAISE EXCEPTION 'Stale save must return false'; END IF;
END $$;

INSERT INTO public.bakery_shops(id,name) VALUES ('00000000-0000-4000-8000-000000000001','CI Bakery Shop');
INSERT INTO public.bakery_shop_deliveries(shop_id,quantity,unit_price_riyal,created_by) VALUES
 ('00000000-0000-4000-8000-000000000001',10,34,'00000000-0000-4000-8000-000000000002'),
 ('00000000-0000-4000-8000-000000000001',1,34,'00000000-0000-4000-8000-000000000002');
INSERT INTO public.bakery_shop_deliveries(shop_id,quantity,unit_price_riyal,payment_method,created_by) VALUES
 ('00000000-0000-4000-8000-000000000001',2,34,'cash','00000000-0000-4000-8000-000000000002');
INSERT INTO public.bakery_shop_payments(shop_id,amount_riyal,created_by)
VALUES ('00000000-0000-4000-8000-000000000001',100,'00000000-0000-4000-8000-000000000002');

DO $$
DECLARE total numeric; fractional integer; cash_method integer;
BEGIN
 SELECT total_riyal INTO total FROM public.bakery_shop_deliveries WHERE quantity=10 AND unit_price_riyal=34;
 IF total IS DISTINCT FROM 340::numeric THEN RAISE EXCEPTION 'Generated delivery total is incorrect'; END IF;
 SELECT count(*) INTO fractional FROM public.bakery_shop_deliveries WHERE unit_price_riyal=34.50;
 IF fractional<>0 THEN RAISE EXCEPTION 'Fixture must use whole-rial values before the whole-rial migration'; END IF;
 SELECT count(*) INTO cash_method FROM public.bakery_shop_deliveries WHERE payment_method='cash';
 IF cash_method<>1 THEN RAISE EXCEPTION 'Cash-at-delivery method must be stored distinctly'; END IF;
END $$;

DO $$
BEGIN
 BEGIN
  INSERT INTO public.bakery_shops(name) VALUES (' ci bakery shop ');
  RAISE EXCEPTION 'Expected duplicate active shop name to fail';
 EXCEPTION WHEN unique_violation THEN NULL;
 END;
END $$;
INSERT INTO public.bakery_shops(name,is_active) VALUES ('CI Bakery Shop',false);

SET request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000002","app_metadata":{"bakery_role":"owner"}}';
DO $$
DECLARE shops integer; deliveries integer; payments integer;
BEGIN
 SELECT count(*) INTO shops FROM public.bakery_shops;
 SELECT count(*) INTO deliveries FROM public.bakery_shop_deliveries;
 SELECT count(*) INTO payments FROM public.bakery_shop_payments;
 IF shops<>2 OR deliveries<>3 OR payments<>1 THEN RAISE EXCEPTION 'Owner and seller visibility must be shared'; END IF;
END $$;

SET request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000002","app_metadata":{"bakery_role":"guest"}}';
DO $$
DECLARE n integer; expected timestamptz;
BEGIN
 SELECT count(*) INTO n FROM public.bakery_app_state;
 IF n<>0 THEN RAISE EXCEPTION 'Unapproved role must not see bakery state'; END IF;
 SELECT now() INTO expected;
 BEGIN
  PERFORM public.save_bakery_app_state('{"unauthorized":true}',expected);
  RAISE EXCEPTION 'Expected unauthorized save to fail';
 EXCEPTION WHEN insufficient_privilege THEN NULL;
 END;
END $$;

RESET ROLE;
SET ROLE anon;
SET request.jwt.claims='{}';
DO $$
BEGIN
 BEGIN
  PERFORM count(*) FROM public.bakery_app_state;
  RAISE EXCEPTION 'Expected anon table access to be denied';
 EXCEPTION WHEN insufficient_privilege THEN NULL;
 END;
END $$;
RESET ROLE;
RESET request.jwt.claims;
