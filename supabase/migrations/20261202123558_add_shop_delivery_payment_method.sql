-- Add explicit settlement mode to each shop delivery. Existing records remain debts
-- (the historical application treated every delivery as unpaid until a payment record).
ALTER TABLE public.bakery_shop_deliveries
  ADD COLUMN IF NOT EXISTS payment_method text NOT NULL DEFAULT 'debt';
ALTER TABLE public.bakery_shop_deliveries
  DROP CONSTRAINT IF EXISTS bakery_shop_deliveries_payment_method_check;
ALTER TABLE public.bakery_shop_deliveries
  ADD CONSTRAINT bakery_shop_deliveries_payment_method_check
  CHECK (payment_method IN ('cash','debt'));
COMMENT ON COLUMN public.bakery_shop_deliveries.payment_method IS
  'Settlement at delivery: cash means paid on receipt; debt contributes to shop receivables. Historical rows default to debt.';
