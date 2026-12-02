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
- Attendance identity must match the authenticated worker and Morocco-local business date. A unique business-date key plus an atomic trigger ensures only the first worker can claim the morning shift; a competing worker's attendance insert rolls back.
- The attendance trigger creates the active-shift row in the same transaction. A separate fixture verifies full-day wage 1000, while the active worker's midday half-day decision derives 500 server-side, ignoring any client-supplied wage.
- Only the currently active worker can submit a half-day decision or request a handover. A full-day decision does not open a handover path. The handover request must match the server-held cash and bread balances exactly; a worker cannot lower or inflate either amount. In this fixture those balances are seeded by the privileged test role; the production app still stores daily operations in a legacy JSONB payload. A production implementation must reconcile every cash/bread source and movement into a server-maintained balance before enabling handover, rather than trusting client-supplied totals.
- Only the authenticated designated recipient can accept; sender-side acceptance and duplicate acceptance are rejected. Acceptance atomically changes the active worker and transfers the exact cash-float and remaining-bread values to the active-shift record (it does not add them to totals).
- Shop updates create an owner-visible before/after audit event.
- Financial and workflow records are append-only; authenticated users receive no UPDATE/DELETE/TRUNCATE privileges on those tables.

These are database contract tests for a proposed model, not proof that the existing app or production schema already implements it. The schema is intentionally a prototype and still requires review for full business-day lifecycle, correction/reversal entries, and reconciliation against the actual legacy JSON payload before any rollout. The active-shift transfer is atomic in this disposable contract prototype only; it has not been deployed to production.

The `next-generation-backup-contracts.sql` test exports a version-2 operational snapshot covering today's operations, debts, settings, shops, shop deliveries/payments, shop audit, attendance, wage decisions, active shift, handover requests, acceptances, and additive correction entries. It verifies completeness, row counts, SHA-256 integrity, and tamper detection. This file verifies backup-payload completeness and integrity. The separate `next-generation-restore-contracts.sql` rehearsal now imports those records into a clean staging schema, and the runner separately verifies the two-session maintenance barrier. Neither test proves promotion into the live application schema or a restore against a separate Supabase project.


## Next-generation full restore rehearsal

The `next-generation-restore-contracts.sql` test exports the v2 operational snapshot and restores it into a separate, initially empty staging schema. It validates the format/project boundary, checksum and per-table row counts, foreign-key consistency, shift/handover relationships, all operational tables, and a one-shot restore audit entry. It rejects a second restore into a non-empty target rather than deleting or overwriting append-only history.

The restore test also adds a maintenance-gate contract to the disposable source schema. Every ordinary write path takes a shared lock on the gate row; enabling maintenance takes an exclusive row lock and blocks subsequent writes. The runner starts a real second PostgreSQL session, waits until its guarded write transaction is holding the shared lock, then verifies that maintenance activation blocks until that transaction commits.

**Important boundary:** CI now verifies a complete logical import into a clean staging schema, the maintenance write barrier, owner-only staging RLS, row-count/checksum validation, and rejection of cross-project, tampered, and repeated restores. It does not yet prove atomic promotion/swap of staging tables into the live application schema, actual production project identity, backup download/upload UX, or a restore on a separate Supabase project. Those remain release gates; nothing in this test touches production.
