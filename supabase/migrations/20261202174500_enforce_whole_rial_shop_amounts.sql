-- The bakery records money in whole Moroccan rials, never fractional rials.
-- quantity is already INTEGER; enforce whole-rial unit prices and payments in PostgreSQL
-- so alternate clients cannot bypass the frontend's Number.isSafeInteger checks.

ALTER TABLE public.bakery_shop_deliveries
  ADD CONSTRAINT bakery_shop_deliveries_unit_price_whole_rial_check
  CHECK (unit_price_riyal = trunc(unit_price_riyal)) NOT VALID;

ALTER TABLE public.bakery_shop_payments
  ADD CONSTRAINT bakery_shop_payments_amount_whole_rial_check
  CHECK (amount_riyal = trunc(amount_riyal)) NOT VALID;

ALTER TABLE public.bakery_shop_deliveries
  VALIDATE CONSTRAINT bakery_shop_deliveries_unit_price_whole_rial_check;

ALTER TABLE public.bakery_shop_payments
  VALIDATE CONSTRAINT bakery_shop_payments_amount_whole_rial_check;
