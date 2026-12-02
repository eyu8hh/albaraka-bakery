-- Target authorization and workflow contracts. Disposable PostgreSQL CI only.
-- This is a separate prototype schema; it does not alter the production-shaped public fixture.
\set ON_ERROR_STOP on

CREATE SCHEMA bakery_next;
GRANT USAGE ON SCHEMA bakery_next TO authenticated;
GRANT USAGE ON SCHEMA bakery_next TO service_role;

CREATE TABLE bakery_next.today_operations (
  business_date date PRIMARY KEY,
  worker_id uuid NOT NULL REFERENCES auth.users(id),
  note text NOT NULL DEFAULT '',
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE bakery_next.debt_entries (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  customer_label text NOT NULL,
  amount_riyal integer NOT NULL CHECK (amount_riyal > 0),
  entry_kind text NOT NULL CHECK (entry_kind IN ('debt','payment')),
  created_by uuid NOT NULL REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE bakery_next.correction_entries (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  target_type text NOT NULL CHECK (target_type IN ('debt_entry','daily_operation','shop_delivery','shop_payment')),
  target_id uuid NOT NULL,
  business_date date NOT NULL,
  amount_delta_riyal integer NOT NULL DEFAULT 0,
  quantity_delta integer NOT NULL DEFAULT 0,
  reason text NOT NULL CHECK (length(trim(reason))>=3),
  created_by uuid NOT NULL REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (amount_delta_riyal<>0 OR quantity_delta<>0)
);
CREATE TABLE bakery_next.settings (
  id smallint PRIMARY KEY DEFAULT 1 CHECK (id=1),
  direct_price integer NOT NULL CHECK (direct_price > 0)
);
CREATE TABLE bakery_next.shops (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL,
  is_active boolean NOT NULL DEFAULT true,
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE bakery_next.shop_deliveries (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  shop_id uuid NOT NULL REFERENCES bakery_next.shops(id),
  quantity integer NOT NULL CHECK (quantity>0),
  unit_price_riyal integer NOT NULL CHECK (unit_price_riyal>0),
  total_riyal integer GENERATED ALWAYS AS (quantity*unit_price_riyal) STORED,
  delivery_date date NOT NULL,
  created_by uuid NOT NULL REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE bakery_next.shop_payments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  shop_id uuid NOT NULL REFERENCES bakery_next.shops(id),
  amount_riyal integer NOT NULL CHECK (amount_riyal>0),
  payment_date date NOT NULL,
  created_by uuid NOT NULL REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE bakery_next.shop_audit (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  shop_id uuid NOT NULL,
  action text NOT NULL,
  before_data jsonb,
  after_data jsonb,
  actor_id uuid NOT NULL,
  occurred_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE bakery_next.attendance (
  business_date date PRIMARY KEY,
  worker_id uuid NOT NULL REFERENCES auth.users(id),
  attended_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (business_date, worker_id)
);
CREATE TABLE bakery_next.shift_decisions (
  business_date date NOT NULL,
  worker_id uuid NOT NULL REFERENCES auth.users(id),
  decision text NOT NULL CHECK (decision IN ('full','half')),
  wage_riyal integer NOT NULL,
  decided_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (business_date, worker_id),
  FOREIGN KEY (business_date, worker_id) REFERENCES bakery_next.attendance(business_date, worker_id)
);
CREATE TABLE bakery_next.handover_requests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  business_date date NOT NULL,
  from_worker_id uuid NOT NULL REFERENCES auth.users(id),
  to_worker_id uuid NOT NULL REFERENCES auth.users(id),
  cash_riyal integer NOT NULL CHECK (cash_riyal >= 0),
  bread_quantity integer NOT NULL CHECK (bread_quantity >= 0),
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (from_worker_id <> to_worker_id),
  UNIQUE (business_date)
);
CREATE TABLE bakery_next.handover_acceptances (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  request_id uuid NOT NULL UNIQUE REFERENCES bakery_next.handover_requests(id),
  accepted_by uuid NOT NULL REFERENCES auth.users(id),
  accepted_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE bakery_next.active_shifts (
  business_date date PRIMARY KEY,
  current_worker_id uuid NOT NULL REFERENCES auth.users(id),
  cash_riyal integer NOT NULL DEFAULT 0 CHECK (cash_riyal>=0),
  bread_quantity integer NOT NULL DEFAULT 0 CHECK (bread_quantity>=0),
  updated_at timestamptz NOT NULL DEFAULT now()
);

-- The first authenticated attendance registration atomically claims the day's shift.
-- The date primary key serializes competing workers; a losing registration rolls back.
CREATE FUNCTION bakery_next.activate_morning_worker()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $morning$
BEGIN
  INSERT INTO bakery_next.active_shifts(business_date,current_worker_id)
  VALUES(NEW.business_date,NEW.worker_id);
  RETURN NEW;
EXCEPTION WHEN unique_violation THEN
  RAISE EXCEPTION 'another worker has already registered for this business day'
    USING ERRCODE='23505';
END;
$morning$;
REVOKE ALL ON FUNCTION bakery_next.activate_morning_worker() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER attendance_claims_daily_shift
AFTER INSERT ON bakery_next.attendance
FOR EACH ROW EXECUTE FUNCTION bakery_next.activate_morning_worker();

-- Server-derived wages: clients cannot choose a wage amount.
CREATE FUNCTION bakery_next.derive_shift_wage()
RETURNS trigger LANGUAGE plpgsql SET search_path TO '' AS $$
BEGIN
  NEW.wage_riyal := CASE NEW.decision WHEN 'full' THEN 1000 WHEN 'half' THEN 500 ELSE NULL END;
  NEW.decided_at := now();
  RETURN NEW;
END;
$$;
CREATE TRIGGER shift_wage_before_insert
BEFORE INSERT ON bakery_next.shift_decisions
FOR EACH ROW EXECUTE FUNCTION bakery_next.derive_shift_wage();

-- A shop change produces an owner-visible audit event in the same transaction.
CREATE FUNCTION bakery_next.audit_shop_change()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE actor uuid := auth.uid();
BEGIN
  IF TG_OP='INSERT' THEN
    INSERT INTO bakery_next.shop_audit(shop_id,action,after_data,actor_id)
    VALUES (NEW.id,'created',to_jsonb(NEW),actor);
    RETURN NEW;
  END IF;
  INSERT INTO bakery_next.shop_audit(shop_id,action,before_data,after_data,actor_id)
  VALUES (NEW.id,'updated',to_jsonb(OLD),to_jsonb(NEW),actor);
  RETURN NEW;
END;
$$;
CREATE TRIGGER shop_audit_after_insert
AFTER INSERT ON bakery_next.shops
FOR EACH ROW EXECUTE FUNCTION bakery_next.audit_shop_change();
CREATE TRIGGER shop_audit_after_update
AFTER UPDATE ON bakery_next.shops
FOR EACH ROW EXECUTE FUNCTION bakery_next.audit_shop_change();

-- Append-only records reject UPDATE and DELETE even if a future grant is added by mistake.
CREATE FUNCTION bakery_next.reject_mutation()
RETURNS trigger LANGUAGE plpgsql SET search_path TO '' AS $body$
BEGIN
  RAISE EXCEPTION 'posted bakery records are immutable; append a correction' USING ERRCODE='55000';
END;
$body$;

CREATE FUNCTION bakery_next.accept_handover(p_request_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $body$
DECLARE
  v_request bakery_next.handover_requests%ROWTYPE;
  v_active bakery_next.active_shifts%ROWTYPE;
  v_actor uuid := auth.uid();
BEGIN
  IF v_actor IS NULL
    OR COALESCE(auth.jwt()->'app_metadata'->>'bakery_role','')<>'seller' THEN
    RAISE EXCEPTION 'authenticated worker account required' USING ERRCODE='42501';
  END IF;
  SELECT * INTO v_request FROM bakery_next.handover_requests
    WHERE id=p_request_id FOR UPDATE;
  IF NOT FOUND OR v_request.to_worker_id IS DISTINCT FROM v_actor THEN
    RAISE EXCEPTION 'only the designated recipient may accept' USING ERRCODE='42501';
  END IF;
  IF EXISTS (SELECT 1 FROM bakery_next.handover_acceptances a WHERE a.request_id=p_request_id) THEN
    RAISE EXCEPTION 'handover already accepted' USING ERRCODE='23505';
  END IF;
  SELECT * INTO v_active FROM bakery_next.active_shifts
    WHERE business_date=v_request.business_date FOR UPDATE;
  IF NOT FOUND OR v_active.current_worker_id IS DISTINCT FROM v_request.from_worker_id THEN
    RAISE EXCEPTION 'handover sender is not the active worker' USING ERRCODE='55000';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM bakery_next.shift_decisions d
    WHERE d.business_date=v_request.business_date
      AND d.worker_id=v_request.from_worker_id AND d.decision='half'
  ) THEN RAISE EXCEPTION 'half-day decision required' USING ERRCODE='55000'; END IF;
  INSERT INTO bakery_next.handover_acceptances(request_id,accepted_by)
    VALUES (p_request_id,v_actor);
  UPDATE bakery_next.active_shifts
    SET current_worker_id=v_actor,
        cash_riyal=v_request.cash_riyal,
        bread_quantity=v_request.bread_quantity,
        updated_at=now()
    WHERE business_date=v_request.business_date
      AND current_worker_id=v_request.from_worker_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'active shift changed concurrently' USING ERRCODE='40001'; END IF;
END;
$body$;
REVOKE ALL ON FUNCTION bakery_next.accept_handover(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION bakery_next.accept_handover(uuid) TO authenticated;
DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['debt_entries','shop_audit','attendance','shift_decisions','handover_requests','handover_acceptances','correction_entries','shop_deliveries','shop_payments'] LOOP
    EXECUTE format('CREATE TRIGGER %I BEFORE UPDATE OR DELETE ON bakery_next.%I FOR EACH ROW EXECUTE FUNCTION bakery_next.reject_mutation()',t||'_immutable',t);
  END LOOP;
END $$;

ALTER TABLE bakery_next.today_operations ENABLE ROW LEVEL SECURITY;
ALTER TABLE bakery_next.debt_entries ENABLE ROW LEVEL SECURITY;
ALTER TABLE bakery_next.correction_entries ENABLE ROW LEVEL SECURITY;
ALTER TABLE bakery_next.settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE bakery_next.shops ENABLE ROW LEVEL SECURITY;
ALTER TABLE bakery_next.shop_deliveries ENABLE ROW LEVEL SECURITY;
ALTER TABLE bakery_next.shop_payments ENABLE ROW LEVEL SECURITY;
ALTER TABLE bakery_next.shop_audit ENABLE ROW LEVEL SECURITY;
ALTER TABLE bakery_next.attendance ENABLE ROW LEVEL SECURITY;
ALTER TABLE bakery_next.shift_decisions ENABLE ROW LEVEL SECURITY;
ALTER TABLE bakery_next.handover_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE bakery_next.handover_acceptances ENABLE ROW LEVEL SECURITY;
ALTER TABLE bakery_next.active_shifts ENABLE ROW LEVEL SECURITY;

-- Owner policies.
CREATE POLICY owner_today_all ON bakery_next.today_operations FOR ALL TO authenticated
USING ((SELECT auth.jwt())->'app_metadata'->>'bakery_role'='owner')
WITH CHECK ((SELECT auth.jwt())->'app_metadata'->>'bakery_role'='owner');
CREATE POLICY owner_debts_all ON bakery_next.debt_entries FOR ALL TO authenticated
USING ((SELECT auth.jwt())->'app_metadata'->>'bakery_role'='owner')
WITH CHECK ((SELECT auth.jwt())->'app_metadata'->>'bakery_role'='owner');
CREATE POLICY owner_corrections_all ON bakery_next.correction_entries FOR ALL TO authenticated
USING ((SELECT auth.jwt())->'app_metadata'->>'bakery_role'='owner')
WITH CHECK ((SELECT auth.jwt())->'app_metadata'->>'bakery_role'='owner');
CREATE POLICY owner_settings_all ON bakery_next.settings FOR ALL TO authenticated
USING ((SELECT auth.jwt())->'app_metadata'->>'bakery_role'='owner')
WITH CHECK ((SELECT auth.jwt())->'app_metadata'->>'bakery_role'='owner');
CREATE POLICY owner_shops_all ON bakery_next.shops FOR ALL TO authenticated
USING ((SELECT auth.jwt())->'app_metadata'->>'bakery_role'='owner')
WITH CHECK ((SELECT auth.jwt())->'app_metadata'->>'bakery_role'='owner');
CREATE POLICY owner_shop_deliveries_all ON bakery_next.shop_deliveries FOR ALL TO authenticated
USING ((SELECT auth.jwt())->'app_metadata'->>'bakery_role'='owner')
WITH CHECK ((SELECT auth.jwt())->'app_metadata'->>'bakery_role'='owner');
CREATE POLICY owner_shop_payments_all ON bakery_next.shop_payments FOR ALL TO authenticated
USING ((SELECT auth.jwt())->'app_metadata'->>'bakery_role'='owner')
WITH CHECK ((SELECT auth.jwt())->'app_metadata'->>'bakery_role'='owner');
CREATE POLICY owner_audit_read ON bakery_next.shop_audit FOR SELECT TO authenticated
USING ((SELECT auth.jwt())->'app_metadata'->>'bakery_role'='owner');
CREATE POLICY owner_attendance_read ON bakery_next.attendance FOR SELECT TO authenticated
USING ((SELECT auth.jwt())->'app_metadata'->>'bakery_role'='owner');
CREATE POLICY owner_decisions_read ON bakery_next.shift_decisions FOR SELECT TO authenticated
USING ((SELECT auth.jwt())->'app_metadata'->>'bakery_role'='owner');
CREATE POLICY owner_handover_read ON bakery_next.handover_requests FOR SELECT TO authenticated
USING ((SELECT auth.jwt())->'app_metadata'->>'bakery_role'='owner');
CREATE POLICY owner_acceptance_read ON bakery_next.handover_acceptances FOR SELECT TO authenticated
USING ((SELECT auth.jwt())->'app_metadata'->>'bakery_role'='owner');
CREATE POLICY owner_active_shift_read ON bakery_next.active_shifts FOR SELECT TO authenticated
USING ((SELECT auth.jwt())->'app_metadata'->>'bakery_role'='owner');
CREATE POLICY seller_active_shift_read ON bakery_next.active_shifts FOR SELECT TO authenticated
USING ((SELECT auth.jwt())->'app_metadata'->>'bakery_role'='seller' AND current_worker_id=auth.uid());

-- Worker: today's own operation and debt ledger only.
CREATE POLICY seller_today_read ON bakery_next.today_operations FOR SELECT TO authenticated
USING (
  (SELECT auth.jwt())->'app_metadata'->>'bakery_role'='seller'
  AND worker_id=auth.uid()
  AND business_date=(now() AT TIME ZONE 'Africa/Casablanca')::date
);
CREATE POLICY seller_today_insert ON bakery_next.today_operations FOR INSERT TO authenticated
WITH CHECK (
  (SELECT auth.jwt())->'app_metadata'->>'bakery_role'='seller'
  AND worker_id=auth.uid()
  AND business_date=(now() AT TIME ZONE 'Africa/Casablanca')::date
);
CREATE POLICY seller_debts_read ON bakery_next.debt_entries FOR SELECT TO authenticated
USING ((SELECT auth.jwt())->'app_metadata'->>'bakery_role'='seller');
CREATE POLICY seller_debts_insert ON bakery_next.debt_entries FOR INSERT TO authenticated
WITH CHECK (
  (SELECT auth.jwt())->'app_metadata'->>'bakery_role'='seller'
  AND created_by=auth.uid()
);

-- Worker attendance can only be recorded for the logged-in worker, today.
CREATE POLICY seller_attendance_read ON bakery_next.attendance FOR SELECT TO authenticated
USING (
  (SELECT auth.jwt())->'app_metadata'->>'bakery_role'='seller'
  AND worker_id=auth.uid()
  AND business_date=(now() AT TIME ZONE 'Africa/Casablanca')::date
);
CREATE POLICY seller_attendance_insert ON bakery_next.attendance FOR INSERT TO authenticated
WITH CHECK (
  (SELECT auth.jwt())->'app_metadata'->>'bakery_role'='seller'
  AND worker_id=auth.uid()
  AND business_date=(now() AT TIME ZONE 'Africa/Casablanca')::date
);
CREATE POLICY seller_decision_read ON bakery_next.shift_decisions FOR SELECT TO authenticated
USING (
  (SELECT auth.jwt())->'app_metadata'->>'bakery_role'='seller'
  AND worker_id=auth.uid()
);
CREATE POLICY seller_decision_insert ON bakery_next.shift_decisions FOR INSERT TO authenticated
WITH CHECK (
  (SELECT auth.jwt())->'app_metadata'->>'bakery_role'='seller'
  AND worker_id=auth.uid()
  AND shift_decisions.business_date=(now() AT TIME ZONE 'Africa/Casablanca')::date
  AND EXISTS (
    SELECT 1 FROM bakery_next.attendance a
    WHERE a.business_date=shift_decisions.business_date
      AND a.worker_id=auth.uid()
  )
  AND EXISTS (
    SELECT 1 FROM bakery_next.active_shifts s
    WHERE s.business_date=shift_decisions.business_date
      AND s.current_worker_id=auth.uid()
  )
);
CREATE POLICY seller_handover_read ON bakery_next.handover_requests FOR SELECT TO authenticated
USING (
  (SELECT auth.jwt())->'app_metadata'->>'bakery_role'='seller'
  AND (from_worker_id=auth.uid() OR to_worker_id=auth.uid())
);
CREATE POLICY seller_handover_insert ON bakery_next.handover_requests FOR INSERT TO authenticated
WITH CHECK (
  (SELECT auth.jwt())->'app_metadata'->>'bakery_role'='seller'
  AND from_worker_id=auth.uid()
  AND to_worker_id<>auth.uid()
  AND handover_requests.business_date=(now() AT TIME ZONE 'Africa/Casablanca')::date
  AND EXISTS (
    SELECT 1 FROM bakery_next.shift_decisions d
    WHERE d.business_date=handover_requests.business_date
      AND d.worker_id=auth.uid() AND d.decision='half'
  )
  AND EXISTS (
    SELECT 1 FROM bakery_next.active_shifts s
    WHERE s.business_date=handover_requests.business_date
      AND s.current_worker_id=auth.uid()
      AND s.cash_riyal=handover_requests.cash_riyal
      AND s.bread_quantity=handover_requests.bread_quantity
  )
);
CREATE POLICY seller_acceptance_read ON bakery_next.handover_acceptances FOR SELECT TO authenticated
USING (
  (SELECT auth.jwt())->'app_metadata'->>'bakery_role'='seller'
  AND accepted_by=auth.uid()
);
CREATE POLICY seller_acceptance_insert ON bakery_next.handover_acceptances FOR INSERT TO authenticated
WITH CHECK (
  (SELECT auth.jwt())->'app_metadata'->>'bakery_role'='seller'
  AND accepted_by=auth.uid()
  AND EXISTS (
    SELECT 1 FROM bakery_next.handover_requests h
    WHERE h.id=handover_acceptances.request_id
      AND h.to_worker_id=auth.uid()
  )
);

-- Grant only the SQL operations that each role can legitimately attempt.
GRANT SELECT, INSERT ON bakery_next.today_operations TO authenticated;
GRANT SELECT, INSERT ON bakery_next.debt_entries TO authenticated;
GRANT SELECT, INSERT ON bakery_next.correction_entries TO authenticated;
GRANT SELECT ON bakery_next.settings, bakery_next.shops, bakery_next.shop_audit,
  bakery_next.shop_deliveries, bakery_next.shop_payments TO authenticated;
GRANT INSERT, UPDATE ON bakery_next.shops TO authenticated;
GRANT INSERT ON bakery_next.shop_deliveries, bakery_next.shop_payments TO authenticated;
GRANT SELECT, INSERT ON bakery_next.attendance, bakery_next.shift_decisions,
  bakery_next.handover_requests TO authenticated;
GRANT SELECT ON bakery_next.handover_acceptances, bakery_next.active_shifts TO authenticated;
REVOKE UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER ON ALL TABLES IN SCHEMA bakery_next FROM authenticated;
REVOKE INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER ON bakery_next.handover_acceptances FROM authenticated;
REVOKE INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER ON bakery_next.active_shifts FROM authenticated;
GRANT UPDATE ON bakery_next.shops TO authenticated;

INSERT INTO auth.users(id) VALUES
 ('00000000-0000-4000-8000-000000000011'),
 ('00000000-0000-4000-8000-000000000012'),
 ('00000000-0000-4000-8000-000000000013');
INSERT INTO bakery_next.settings(id,direct_price) VALUES (1,40);
-- The active shift is created only by the first worker's attendance trigger.
ALTER TABLE bakery_next.shops DISABLE TRIGGER shop_audit_after_insert;
INSERT INTO bakery_next.shops(id,name) VALUES ('00000000-0000-4000-8000-000000000099','Shop Before');
ALTER TABLE bakery_next.shops ENABLE TRIGGER shop_audit_after_insert;

-- Verify server-derived full-day wage independently on a second fixture date.
-- This seed runs as postgres; sellers cannot create attendance for another date.
DO $$
DECLARE tomorrow date := (now() AT TIME ZONE 'Africa/Casablanca')::date + 1; n integer;
BEGIN
  INSERT INTO bakery_next.attendance(business_date,worker_id)
  VALUES(tomorrow,'00000000-0000-4000-8000-000000000011');
  INSERT INTO bakery_next.shift_decisions(business_date,worker_id,decision,wage_riyal)
  VALUES(tomorrow,'00000000-0000-4000-8000-000000000011','full',1);
  SELECT wage_riyal INTO n FROM bakery_next.shift_decisions
  WHERE business_date=tomorrow AND worker_id='00000000-0000-4000-8000-000000000011';
  IF n<>1000 THEN RAISE EXCEPTION 'Full-day wage must be server-derived as 1000'; END IF;
END $$;

-- Seller A: may read/insert own current-day operations and debts; cannot access owner data.
SET ROLE authenticated;
SET request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000011","app_metadata":{"bakery_role":"seller"}}';
DO $$
DECLARE n integer; today date := (now() AT TIME ZONE 'Africa/Casablanca')::date;
BEGIN
  SELECT count(*) INTO n FROM bakery_next.settings;
  IF n<>0 THEN RAISE EXCEPTION 'Seller must not see settings'; END IF;
  SELECT count(*) INTO n FROM bakery_next.shops;
  IF n<>0 THEN RAISE EXCEPTION 'Seller must not see shops'; END IF;
  SELECT count(*) INTO n FROM bakery_next.shop_deliveries;
  IF n<>0 THEN RAISE EXCEPTION 'Seller must not see shop deliveries'; END IF;
  SELECT count(*) INTO n FROM bakery_next.shop_payments;
  IF n<>0 THEN RAISE EXCEPTION 'Seller must not see shop payments'; END IF;
  SELECT count(*) INTO n FROM bakery_next.shop_audit;
  IF n<>0 THEN RAISE EXCEPTION 'Seller must not see owner audit'; END IF;

  INSERT INTO bakery_next.today_operations(business_date,worker_id,note)
  VALUES(today,auth.uid(),'daily shift');
  INSERT INTO bakery_next.debt_entries(id,customer_label,amount_riyal,entry_kind,created_by)
  VALUES('00000000-0000-4000-8000-000000000021','Test customer',200,'debt',auth.uid());

  BEGIN
    INSERT INTO bakery_next.correction_entries(target_type,target_id,business_date,amount_delta_riyal,reason,created_by)
    VALUES('debt_entry','00000000-0000-4000-8000-000000000021',today,-10,'worker must not correct',auth.uid());
    RAISE EXCEPTION 'Seller must not create owner-only correction entries';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;

  BEGIN
    INSERT INTO bakery_next.attendance(business_date,worker_id)
    VALUES(today,'00000000-0000-4000-8000-000000000012');
    RAISE EXCEPTION 'Seller must not register attendance for another worker';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;

  BEGIN
    INSERT INTO bakery_next.handover_requests(business_date,from_worker_id,to_worker_id,cash_riyal,bread_quantity)
    VALUES(today,auth.uid(),'00000000-0000-4000-8000-000000000012',500,30);
    RAISE EXCEPTION 'Worker without active attendance and half-day decision cannot hand over';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;

  BEGIN
    INSERT INTO bakery_next.today_operations(business_date,worker_id,note)
    VALUES(today-1,auth.uid(),'yesterday');
    RAISE EXCEPTION 'Seller must not create a past day operation';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;

  BEGIN
    DELETE FROM bakery_next.debt_entries;
    RAISE EXCEPTION 'Seller DELETE must be denied';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    UPDATE bakery_next.debt_entries SET amount_riyal=1;
    RAISE EXCEPTION 'Seller UPDATE must be denied';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
END $$;

-- Seller B registers first in the morning, becomes the only active worker,
-- decides half-day at midday, and requests a complete cash/bread handover.
SET request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000012","app_metadata":{"bakery_role":"seller"}}';
DO $sellerhalf$
DECLARE request_id uuid; n integer; today date := (now() AT TIME ZONE 'Africa/Casablanca')::date;
BEGIN
  INSERT INTO bakery_next.attendance(business_date,worker_id) VALUES(today,auth.uid());
  IF NOT EXISTS (SELECT 1 FROM bakery_next.active_shifts
    WHERE business_date=today AND current_worker_id=auth.uid()) THEN
    RAISE EXCEPTION 'Morning attendance must atomically assign the active worker';
  END IF;

  INSERT INTO bakery_next.shift_decisions(business_date,worker_id,decision,wage_riyal)
  VALUES(today,auth.uid(),'half',9999);
  SELECT wage_riyal INTO n FROM bakery_next.shift_decisions
  WHERE business_date=today AND worker_id=auth.uid();
  IF n<>500 THEN RAISE EXCEPTION 'Half-day wage must be server-derived as 500'; END IF;

END $sellerhalf$;

-- Seed the measured midday balances through the privileged fixture role. The
-- handover request policy below requires exact equality with these server-side values.
RESET ROLE;
RESET request.jwt.claims;
UPDATE bakery_next.active_shifts
SET cash_riyal=500,bread_quantity=30
WHERE business_date=(now() AT TIME ZONE 'Africa/Casablanca')::date
  AND current_worker_id='00000000-0000-4000-8000-000000000012';
SET ROLE authenticated;
SET request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000012","app_metadata":{"bakery_role":"seller"}}';
DO $handover$
DECLARE request_id uuid; today date := (now() AT TIME ZONE 'Africa/Casablanca')::date;
BEGIN
  BEGIN
    INSERT INTO bakery_next.handover_requests(business_date,from_worker_id,to_worker_id,cash_riyal,bread_quantity)
    VALUES(today,auth.uid(),'00000000-0000-4000-8000-000000000011',499,30);
    RAISE EXCEPTION 'Sender must not alter the transferred cash float';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  INSERT INTO bakery_next.handover_requests(business_date,from_worker_id,to_worker_id,cash_riyal,bread_quantity)
  VALUES(today,auth.uid(),'00000000-0000-4000-8000-000000000011',500,30)
  RETURNING id INTO request_id;
  BEGIN
    PERFORM bakery_next.accept_handover(request_id);
    RAISE EXCEPTION 'Sender must not accept own handover';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
END $handover$;

-- A second worker cannot register attendance once today's shift is claimed.
SET request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000011","app_metadata":{"bakery_role":"seller"}}';
DO $$
DECLARE today date := (now() AT TIME ZONE 'Africa/Casablanca')::date; n integer;
BEGIN
  BEGIN
    INSERT INTO bakery_next.attendance(business_date,worker_id) VALUES(today,auth.uid());
    RAISE EXCEPTION 'A second worker must not claim the same business day';
  EXCEPTION WHEN unique_violation THEN NULL;
  END;
  -- RLS intentionally hides the other worker's attendance row; the duplicate-key
  -- rejection above proves that the day has already been claimed without exposing it.
END $$;

-- Only the designated recipient accepts; acceptance transfers, rather than adds,
-- the exact full cash float and remaining bread to the active-shift record.
DO $$
DECLARE request_id uuid; n integer; today date := (now() AT TIME ZONE 'Africa/Casablanca')::date;
BEGIN
  SELECT id INTO request_id FROM bakery_next.handover_requests
  WHERE to_worker_id=auth.uid();
  IF request_id IS NULL THEN RAISE EXCEPTION 'Recipient cannot see addressed handover'; END IF;
  PERFORM bakery_next.accept_handover(request_id);
  SELECT count(*) INTO n FROM bakery_next.handover_acceptances WHERE accepted_by=auth.uid();
  IF n<>1 THEN RAISE EXCEPTION 'Recipient acceptance was not recorded'; END IF;
  IF NOT EXISTS (SELECT 1 FROM bakery_next.active_shifts
    WHERE business_date=today
      AND current_worker_id=auth.uid()
      AND cash_riyal=500
      AND bread_quantity=30) THEN
    RAISE EXCEPTION 'Handover must transfer the exact cash and bread balances';
  END IF;
  BEGIN
    PERFORM bakery_next.accept_handover(request_id);
    RAISE EXCEPTION 'Duplicate handover acceptance must fail';
  EXCEPTION WHEN unique_violation THEN NULL;
  END;
END $$;

-- Owner can manage shops; every change produces an audit event. No record deletion.
SET request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000013","app_metadata":{"bakery_role":"owner"}}';
DO $$
DECLARE n integer;
BEGIN
  UPDATE bakery_next.shops SET name='Shop After' WHERE name='Shop Before';
  SELECT count(*) INTO n FROM bakery_next.shop_audit WHERE action='updated';
  IF n<>1 THEN RAISE EXCEPTION 'Shop update must create an audit event'; END IF;
  SELECT count(*) INTO n FROM bakery_next.shop_audit
  WHERE before_data->>'name'='Shop Before' AND after_data->>'name'='Shop After';
  IF n<>1 THEN RAISE EXCEPTION 'Shop audit must retain before and after values'; END IF;

  INSERT INTO bakery_next.shop_deliveries(shop_id,quantity,unit_price_riyal,delivery_date,created_by)
  VALUES('00000000-0000-4000-8000-000000000099',10,34,(now() AT TIME ZONE 'Africa/Casablanca')::date,auth.uid());
  INSERT INTO bakery_next.shop_payments(shop_id,amount_riyal,payment_date,created_by)
  VALUES('00000000-0000-4000-8000-000000000099',100,(now() AT TIME ZONE 'Africa/Casablanca')::date,auth.uid());
  BEGIN
    UPDATE bakery_next.shop_deliveries SET quantity=11;
    RAISE EXCEPTION 'Shop delivery history must not be updated';
  EXCEPTION WHEN insufficient_privilege OR SQLSTATE '55000' THEN NULL;
  END;
  BEGIN
    DELETE FROM bakery_next.shop_payments;
    RAISE EXCEPTION 'Shop payment history must not be deleted';
  EXCEPTION WHEN insufficient_privilege OR SQLSTATE '55000' THEN NULL;
  END;

  INSERT INTO bakery_next.correction_entries(target_type,target_id,business_date,amount_delta_riyal,reason,created_by)
  VALUES('debt_entry','00000000-0000-4000-8000-000000000021',(now() AT TIME ZONE 'Africa/Casablanca')::date,-20,'تصحيح مبلغ مسجل بالخطأ',auth.uid());
  SELECT count(*) INTO n FROM bakery_next.correction_entries;
  IF n<>1 THEN RAISE EXCEPTION 'Owner correction entry was not recorded'; END IF;
  SELECT amount_riyal INTO n FROM bakery_next.debt_entries WHERE id='00000000-0000-4000-8000-000000000021';
  IF n<>200 THEN RAISE EXCEPTION 'Correction must not mutate original debt entry'; END IF;
  BEGIN
    UPDATE bakery_next.correction_entries SET reason='tampered';
    RAISE EXCEPTION 'Correction entries must be immutable';
  EXCEPTION WHEN insufficient_privilege OR SQLSTATE '55000' THEN NULL;
  END;
  BEGIN
    DELETE FROM bakery_next.correction_entries;
    RAISE EXCEPTION 'Correction entries must not be deleted';
  EXCEPTION WHEN insufficient_privilege OR SQLSTATE '55000' THEN NULL;
  END;
  BEGIN
    DELETE FROM bakery_next.shop_audit;
    RAISE EXCEPTION 'Owner DELETE must be denied';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    UPDATE bakery_next.shop_audit SET action='tampered';
    RAISE EXCEPTION 'Owner UPDATE must be denied';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
END $$;

RESET ROLE;
RESET request.jwt.claims;
