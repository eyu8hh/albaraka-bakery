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

docker exec -i "$container_name" psql -v ON_ERROR_STOP=1 -U postgres -d postgres < tests/db/backup-restore-prototype.sql
docker exec -i "$container_name" psql -v ON_ERROR_STOP=1 -U postgres -d postgres < tests/db/target-security-contracts.sql
docker exec -i "$container_name" psql -v ON_ERROR_STOP=1 -U postgres -d postgres < tests/db/next-generation-backup-contracts.sql
docker exec -i "$container_name" psql -v ON_ERROR_STOP=1 -U postgres -d postgres < tests/db/next-generation-restore-contracts.sql

# A transaction that has entered a guarded write path must finish before
# maintenance mode can acquire the gate row exclusively.
docker exec -i "$container_name" psql -v ON_ERROR_STOP=1 -U postgres -d postgres < tests/db/maintenance-lock-holder.sql &
holder_pid=$!
holder_ready=0
for _ in $(seq 1 30); do
  active_holder="$(docker exec "$container_name" psql -At -U postgres -d postgres -c "SELECT count(*) FROM pg_stat_activity WHERE datname='postgres' AND state='active' AND query LIKE 'SELECT pg_sleep(2)%';" | tr -d '[:space:]')"
  if [[ "${active_holder:-0}" -ge 1 ]]; then holder_ready=1; break; fi
  sleep 0.1
done
if [[ "$holder_ready" -ne 1 ]]; then
  echo "The guarded write transaction did not reach its hold point." >&2
  exit 1
fi
maintenance_start_ns="$(date +%s%N)"
docker exec -i "$container_name" psql -v ON_ERROR_STOP=1 -U postgres -d postgres < tests/db/maintenance-enable.sql
maintenance_elapsed_ms="$((($(date +%s%N)-maintenance_start_ns)/1000000))"
wait "$holder_pid"
if [[ "$maintenance_elapsed_ms" -lt 1000 ]]; then
  echo "Maintenance gate did not wait for the in-flight write transaction." >&2
  exit 1
fi
docker exec -i "$container_name" psql -v ON_ERROR_STOP=1 -U postgres -d postgres <<'SQL'
SET ROLE authenticated;
SET request.jwt.claims='{"sub":"00000000-0000-4000-8000-000000000013","app_metadata":{"bakery_role":"owner"}}';
SELECT bakery_next.set_maintenance_mode(false);
RESET ROLE;
RESET request.jwt.claims;
SQL

