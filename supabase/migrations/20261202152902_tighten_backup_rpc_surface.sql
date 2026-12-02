-- Keep the exposed RPC surface SECURITY INVOKER. The private implementations
-- remain SECURITY DEFINER with explicit owner checks and an empty search_path.
GRANT USAGE ON SCHEMA private TO authenticated;
GRANT EXECUTE ON FUNCTION private.export_bakery_backup() TO authenticated;
GRANT EXECUTE ON FUNCTION private.restore_bakery_backup(jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION private.get_bakery_restore_checkpoint(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.export_bakery_backup()
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $function$
  SELECT private.export_bakery_backup()
$function$;

CREATE OR REPLACE FUNCTION public.restore_bakery_backup(p_snapshot jsonb)
RETURNS jsonb
LANGUAGE sql
VOLATILE
SECURITY INVOKER
SET search_path = ''
AS $function$
  SELECT private.restore_bakery_backup(p_snapshot)
$function$;

CREATE OR REPLACE FUNCTION public.get_bakery_restore_checkpoint(p_checkpoint_id uuid)
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $function$
  SELECT private.get_bakery_restore_checkpoint(p_checkpoint_id)
$function$;

REVOKE ALL ON FUNCTION public.export_bakery_backup() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.restore_bakery_backup(jsonb) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.get_bakery_restore_checkpoint(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.export_bakery_backup() TO authenticated;
GRANT EXECUTE ON FUNCTION public.restore_bakery_backup(jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_bakery_restore_checkpoint(uuid) TO authenticated;

CREATE INDEX IF NOT EXISTS bakery_restore_checkpoints_actor_created_idx
  ON private.bakery_restore_checkpoints(actor_id,created_at DESC);
CREATE INDEX IF NOT EXISTS bakery_restore_events_actor_restored_idx
  ON private.bakery_restore_events(actor_id,restored_at DESC);
CREATE INDEX IF NOT EXISTS bakery_restore_events_checkpoint_idx
  ON private.bakery_restore_events(checkpoint_id);
