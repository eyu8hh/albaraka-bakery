-- Preserve shop delivery history while allowing the owner to correct a recorded delivery.
ALTER TABLE public.bakery_shop_deliveries
  ADD COLUMN IF NOT EXISTS supersedes_id uuid;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conrelid='public.bakery_shop_deliveries'::regclass
      AND conname='bakery_shop_deliveries_supersedes_id_fkey'
  ) THEN
    ALTER TABLE public.bakery_shop_deliveries
      ADD CONSTRAINT bakery_shop_deliveries_supersedes_id_fkey
      FOREIGN KEY (supersedes_id)
      REFERENCES public.bakery_shop_deliveries(id)
      ON DELETE RESTRICT;
  END IF;
END $$;

CREATE UNIQUE INDEX IF NOT EXISTS bakery_shop_deliveries_one_revision_per_record
  ON public.bakery_shop_deliveries(supersedes_id)
  WHERE supersedes_id IS NOT NULL;

CREATE OR REPLACE FUNCTION private.bakery_validate_shop_delivery_revision()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  source_row public.bakery_shop_deliveries%ROWTYPE;
BEGIN
  IF NEW.supersedes_id IS NULL THEN
    RETURN NEW;
  END IF;

  IF (SELECT auth.jwt()->'app_metadata'->>'bakery_role') IS DISTINCT FROM 'owner' THEN
    RAISE EXCEPTION 'Only the bakery owner may correct shop deliveries'
      USING ERRCODE='42501';
  END IF;

  IF auth.uid() IS NULL OR NEW.created_by IS DISTINCT FROM auth.uid() THEN
    RAISE EXCEPTION 'Delivery correction actor must match the authenticated owner'
      USING ERRCODE='42501';
  END IF;

  SELECT * INTO source_row
  FROM public.bakery_shop_deliveries
  WHERE id=NEW.supersedes_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'The delivery being corrected does not exist'
      USING ERRCODE='23503';
  END IF;

  IF source_row.shop_id IS DISTINCT FROM NEW.shop_id THEN
    RAISE EXCEPTION 'A delivery correction must belong to the same shop'
      USING ERRCODE='23514';
  END IF;

  IF source_row.delivered_at IS DISTINCT FROM NEW.delivered_at
     OR source_row.delivery_date IS DISTINCT FROM NEW.delivery_date THEN
    RAISE EXCEPTION 'A correction must preserve the original delivery date and time'
      USING ERRCODE='23514';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.bakery_shop_deliveries
    WHERE supersedes_id=source_row.id
  ) THEN
    RAISE EXCEPTION 'This delivery has already been corrected'
      USING ERRCODE='23505';
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS bakery_shop_delivery_revision_guard
  ON public.bakery_shop_deliveries;

CREATE TRIGGER bakery_shop_delivery_revision_guard
BEFORE INSERT ON public.bakery_shop_deliveries
FOR EACH ROW
EXECUTE FUNCTION private.bakery_validate_shop_delivery_revision();

REVOKE ALL ON FUNCTION private.bakery_validate_shop_delivery_revision()
  FROM PUBLIC, anon, authenticated;
