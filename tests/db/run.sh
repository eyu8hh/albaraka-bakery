#!/usr/bin/env bash
set -euo pipefail
container_name="bakery-postgres-contracts-${GITHUB_RUN_ID:-local}"
docker rm -f "$container_name" >/dev/null 2>&1 || true
cleanup() { docker rm -f "$container_name" >/dev/null 2>&1 || true; }
trap cleanup EXIT

docker run --detach --name "$container_name" --env POSTGRES_PASSWORD=postgres \
  --health-cmd="pg_isready -U postgres -d postgres" --health-interval=1s \
  --health-timeout=5s --health-retries=30 postgres:17 >/dev/null

ready=0
for _ in $(seq 1 60); do
  status="$(docker inspect --format='{{.State.Health.Status}}' "$container_name")"
  if [[ "$status" == "healthy" ]]; then ready=1; break; fi
  sleep 1
done
if [[ "$ready" -ne 1 ]]; then
  docker logs "$container_name"
  echo "PostgreSQL test container did not become healthy." >&2
  exit 1
fi

docker exec -i "$container_name" psql -v ON_ERROR_STOP=1 -U postgres -d postgres < tests/db/bootstrap.sql
docker exec -i "$container_name" psql -v ON_ERROR_STOP=1 -U postgres -d postgres < tests/db/contracts.sql

# Legacy prototype: compatibility fixture only. The production implementation and contracts run below.
docker exec -i "$container_name" psql -v ON_ERROR_STOP=1 -U postgres -d postgres < tests/db/backup-restore-prototype.sql

docker exec -i "$container_name" psql -v ON_ERROR_STOP=1 -U postgres -d postgres < supabase/migrations/20261202102910_secure_bakery_app_state_and_shop_history.sql
docker exec -i "$container_name" psql -v ON_ERROR_STOP=1 -U postgres -d postgres < supabase/migrations/20261202103126_add_backup_snapshot_primary_key.sql
docker exec -i "$container_name" psql -v ON_ERROR_STOP=1 -U postgres -d postgres < tests/db/secure-bakery-state.sql
docker exec -i "$container_name" psql -v ON_ERROR_STOP=1 -U postgres -d postgres < supabase/migrations/20261202142254_add_shop_delivery_revision_chain.sql
docker exec -i "$container_name" psql -v ON_ERROR_STOP=1 -U postgres -d postgres < tests/db/shop-delivery-revisions.sql
docker exec -i "$container_name" psql -v ON_ERROR_STOP=1 -U postgres -d postgres < tests/db/target-security-contracts.sql
docker exec -i "$container_name" psql -v ON_ERROR_STOP=1 -U postgres -d postgres < supabase/migrations/20261202152221_safe_full_backup_restore.sql
docker exec -i "$container_name" psql -v ON_ERROR_STOP=1 -U postgres -d postgres < supabase/migrations/20261202152902_tighten_backup_rpc_surface.sql
docker exec -i "$container_name" psql -v ON_ERROR_STOP=1 -U postgres -d postgres < tests/db/backup-restore-contracts.sql

docker exec -i "$container_name" psql -v ON_ERROR_STOP=1 -U postgres -d postgres < supabase/migrations/20261202175058_enforce_whole_rial_shop_amounts.sql
docker exec -i "$container_name" psql -v ON_ERROR_STOP=1 -U postgres -d postgres < tests/db/whole-rial-contracts.sql
