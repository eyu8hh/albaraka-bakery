# PostgreSQL contract tests

These tests use a disposable PostgreSQL 17 container in GitHub Actions. They are free for this public repository and do not connect to production Supabase.

## Source of truth

The fixture was reconstructed from a read-only inspection of the connected production project on 2026-12-01: the four bakery tables, columns/defaults/constraints, generated delivery total, indexes, RLS policies, triggers, and shared-state save function.

The production migration history reports three migrations, but their SQL files are not present in this repository. This fixture is a test baseline, not a replacement migration history and not an instruction to apply anything to production.

## Scope and limits

The fixture stubs only the Auth surface needed by current policies (JWT claims, user ID, and a minimal users table). It does not emulate the Supabase API gateway, Auth service, Realtime, or Management API.

The tests intentionally preserve a known database gap: shop prices and payment amounts use NUMERIC with two decimal places and no whole-rial constraint. Fractional values can still reach the database if a caller bypasses the UI. Frontend whole-rial validation exists, but database enforcement remains future work.

No production rows, policies, functions, grants, migrations, or Auth accounts are changed by this test suite.
