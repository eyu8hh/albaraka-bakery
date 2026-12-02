-- Keep the one-time pre-deployment snapshot addressable and verifiable.
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM pg_index i
    JOIN pg_class c ON c.oid=i.indrelid
    JOIN pg_namespace n ON n.oid=c.relnamespace
    WHERE n.nspname='private'
      AND c.relname='bakery_predeploy_backup_20261202'
      AND i.indisprimary
  ) THEN
    ALTER TABLE private.bakery_predeploy_backup_20261202
      ADD CONSTRAINT bakery_predeploy_backup_20261202_pkey PRIMARY KEY(snapshot_at);
  END IF;
END
$$;
