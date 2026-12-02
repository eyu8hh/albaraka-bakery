# PostgreSQL contract tests

These tests use a disposable PostgreSQL 17 container in GitHub Actions. They are free for this public repository and do not connect to production Supabase.

## Source of truth

The fixture was reconstructed from a read-only inspection of the connected production project on 2026-12-01: the four bakery tables, columns/defaults/constraints, generated delivery total, indexes, RLS policies, triggers, and shared-state save function.

The production migration history reports three migrations, but their SQL files are not present in this repository. This fixture is a test baseline, not a replacement migration history and not an instruction to apply anything to production.

## Scope and limits

The fixture stubs only the Auth surface needed by current policies (JWT claims, user ID, and a minimal users table). It does not emulate the Supabase API gateway, Auth service, Realtime, or Management API.

The tests intentionally preserve a known database gap: shop prices and payment amounts use NUMERIC with two decimal places and no whole-rial constraint. Fractional values can still reach the database if a caller bypasses the UI. Frontend whole-rial validation exists, but database enforcement remains future work.

No production rows, policies, functions, grants, migrations, or Auth accounts are changed by this test suite.


## Full backup/restore prototype

The separate backup-restore-prototype.sql file exercises a proposed same-project snapshot envelope in the disposable database only:
- owner-only export and restore RPCs using SECURITY INVOKER and an empty search_path;
- all four current data stores, ordered JSONB arrays, row counts, and SHA-256 integrity via the already-installed pgcrypto extension;
- validation before destructive work, a serialized restore lock, and a single transactional replacement;
- a private append-only restore audit table;
- rejection of checksum tampering, foreign-key failures, seller/anon access, and successful rollback/recovery.

This is an executable design prototype, not a production migration or live feature. The real rollout still requires an actual restorable production backup, reviewed migration, API exposure/grants, a controlled restore drill, and a tested rollback plan.


### Additional production gates

The local fixture uses a placeholder source project reference ("ci-local"); a real production migration must embed the exact target project reference and reject snapshots from another project. Export enforces the same 20 MB and row limits as restore.

The prototype is intentionally not deployable yet: its advisory lock serializes restore calls but does not prevent normal application writes from racing with a restore. A production rollout must add and test a maintenance barrier that blocks all ordinary writes while restoration is in progress, then release it atomically. The live application currently writes both the shared JSONB state and shop tables through separate paths, so this barrier must cover every path.


## Target worker/security workflow contracts

The `target-security-contracts.sql` script builds an isolated prototype schema named `bakery_next` in the disposable PostgreSQL 17 container. It is deliberately separate from the production-shaped `public` fixture.

It tests the intended next authorization boundary:
- Seller can read/write only their own current-day operation and debt entries.
- Seller cannot read shops, shop audit events, or owner settings.
- Attendance identity must match the authenticated worker.
- Full/half-day wage is derived by a database trigger (1000/500 rials), ignoring the client-supplied wage.
- Only a worker whose recorded decision is half-day may create a handover request.
- Only the authenticated designated recipient may accept; sender-side acceptance and duplicate acceptance are rejected.
- Shop updates create an owner-visible before/after audit event.
- Financial and workflow records are append-only; authenticated users receive no UPDATE/DELETE/TRUNCATE privileges on those tables.

These are database contract tests for a proposed model, not proof that the existing app or production schema already implements it. The schema is intentionally a prototype and still requires review for atomic state transitions, idempotency, full business-day lifecycle, correction/reversal entries, and reconciliation against the actual legacy JSON payload before any rollout.


## Live-app security migration contract

The production-shaped fixture now applies `supabase/migrations/20261202101500_secure_bakery_app_state_and_shop_history.sql` after the legacy compatibility checks, then runs `secure-bakery-state.sql`.

It verifies that:
- Raw shared JSONB state is not directly readable or writable through PostgREST table privileges.
- Owner reads the complete state; seller reads only today's operation, the minimal prior-day cash-float reference, worker names and the debt ledger.
- Seller writes are server-scoped to today's operation and debt/payment entries dated today; settings and historic days are retained server-side.
- Ledger, charity, charges, waste, extras, worker-name records, and prior days are append-only.
- Shop history is owner-only and cannot be updated or deleted; shops themselves have no delete grant.
- The browser's public RPC wrappers are SECURITY INVOKER; the narrowly scoped private implementations are SECURITY DEFINER with an empty search_path and explicit authenticated role checks.

The CI migration is applied only to the disposable PostgreSQL container. It does not modify the connected production Supabase project.
