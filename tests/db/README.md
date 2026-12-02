# PostgreSQL contract tests

These tests use a disposable PostgreSQL 17 container in GitHub Actions. They are free for this public repository and do not connect to production Supabase.

## Source of truth

The fixture was reconstructed from a read-only inspection of the connected production project: the four bakery tables, columns/defaults/constraints, generated delivery total, indexes, RLS policies, triggers, and shared-state save function. The earliest three production migrations predate the repository's tracked SQL files; subsequent migrations are tracked with filenames aligned to their applied Supabase versions.

## Scope and limits

The fixture stubs only the Auth surface needed by current policies (JWT claims, user ID, and a minimal users table). It does not emulate the Supabase API gateway, Auth service, Realtime, or Management API.

The base fixture begins with whole-rial shop prices and payments. The later production migration `20261202174500_enforce_whole_rial_shop_amounts.sql` adds validated database CHECK constraints, closing the fractional-rial bypass that previously existed if a caller bypassed the UI.

No production rows, policies, functions, grants, migrations, or Auth accounts are changed by this test suite. All SQL runs against a disposable PostgreSQL 17 container.

## Legacy backup/restore prototype

`backup-restore-prototype.sql` remains only as a compatibility fixture for the earlier design. It is not the production implementation and is not the migration applied to Supabase.

## Live backup/restore implementation

The production implementation is tracked in `supabase/migrations/20261202152221_safe_full_backup_restore.sql` and `supabase/migrations/20261202152902_tighten_backup_rpc_surface.sql`, and is exercised by `backup-restore-contracts.sql`.

The production design provides:
- A single transaction-snapshot export RPC for app state, shops, deliveries, and payments.
- Same-project binding, 20 MB and row-count limits, SHA-256 integrity, duplicate-ID checks, and database constraint validation.
- Owner-only restore through a narrowly scoped SECURITY DEFINER wrapper with an empty search_path and private implementation.
- A private pre-restore checkpoint and append-only audit event, with an owner-only checkpoint retrieval RPC.
- A row-lock maintenance barrier covering inserts/updates/deletes and TRUNCATE on all four live tables.
- Parent-first delivery revision restoration, including historical actor IDs.
- One atomic transaction; any failed insert or constraint check rolls back the replacement.

CI tests cover successful export/restore, cross-project rejection, checksum tampering, foreign-key failure with rollback, historical revision chains, checkpoint retrieval, and owner/seller/anonymous authorization. Both source contracts and isolated PostgreSQL 17 contracts are required to pass.

The migration has been applied to the connected production project and the live owner-authorized export RPC has been verified. A destructive restore has intentionally not been executed against production data; it was exercised only in the disposable PostgreSQL environment.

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

The production-shaped fixture now applies `supabase/migrations/20261202102910_secure_bakery_app_state_and_shop_history.sql` after the legacy compatibility checks, then runs `secure-bakery-state.sql`.

It verifies that:
- Raw shared JSONB state is not directly readable or writable through PostgREST table privileges.
- Owner reads the complete state; seller reads only today's operation, the minimal prior-day cash-float reference, worker names and the debt ledger.
- Seller writes are server-scoped to today's operation and debt/payment entries dated today; settings and historic days are retained server-side.
- Ledger, charity, charges, waste, extras, worker-name records, and prior days are append-only.
- Shop history is owner-only and cannot be updated or deleted; shops themselves have no delete grant.
- The ordinary application RPC wrappers are SECURITY INVOKER; narrowly scoped private implementations are SECURITY DEFINER with an empty search_path and explicit authenticated role checks. The backup/restore wrappers are separately owner-gated SECURITY DEFINER functions with private implementations.

The CI fixture applies the tracked migrations only to the disposable PostgreSQL container; the live migration history is verified separately against the connected production Supabase project.


## Whole-rial amount enforcement

The final tracked migration adds validated CHECK constraints to delivery unit prices and shop payment amounts. Delivery quantity is already an INTEGER. CI verifies whole-rial inserts succeed and fractional values (34.5 and 20.5) are rejected by PostgreSQL itself.
