# مخبزة الكوثر — Phase C Database Audit

**Status:** Read-only production audit; findings verified on 2026-12-01  
**Project:** `svbrddhkhoqwztwxlbhj` (ACTIVE_HEALTHY)  
**PostgreSQL:** 17.12  
**Work branch:** `work/bakery-architecture-phase-b`  
**Scope:** Catalog, migration history, RLS policies, functions, triggers, indexes, constraints, row counts, and structural JSONB inspection.

> This report records observations and recommendations only. No production schema, data, policy, account, or setting was changed.

## 1. Verified production inventory

| Object | Rows observed | Notes |
|---|---:|---|
| `bakery_app_state` | 1 | Singleton row, id constrained to 1 |
| `bakery_shops` | 0 | Shop master table currently empty |
| `bakery_shop_deliveries` | 0 | Delivery table currently empty |
| `bakery_shop_payments` | 0 | Payment table currently empty |

The three existing migrations are:
- `20261123101426_bakery_shared_data_and_shops`
- `20261123101434_secure_bakery_trigger_search_path`
- `20261123102809_bakery_optimistic_shared_save`

The database is PostgreSQL 17.12 and the project status is ACTIVE_HEALTHY.

## 2. Legacy JSONB structure — inspected without exposing business values

The singleton `bakery_app_state.payload` has these top-level keys:
- `days`
- `ledger`
- `settings`

Observed structure:
- `days` is an object containing two date-keyed day records at audit time.
- Each day record exposes these field names: `charges`, `charity`, `counted`, `extras`, `float`, `loavesE`, `loavesM`, `shifts`, `waste`.
- `ledger` is an array and currently contains zero elements.
- `settings` contains `cook`, `dough`, `float`, `price`, and `seller`.

Only structure and counts were inspected here; the report intentionally does not copy financial values or personal details. The legacy payload must remain intact until a field-level mapping and reconciliation process is proven.

## 3. Existing access-control findings

RLS is enabled on all four public bakery tables.

Each table currently has one permissive `FOR ALL` policy for `authenticated`, allowing a JWT where `app_metadata.bakery_role` is either `owner` or `seller`.

Positive:
- Authorization reads the trusted `app_metadata` claim, not user-editable `user_metadata`.

Risk:
- Owner and seller have identical table-level command permissions. This does not enforce the intended separation for account management, price configuration, financial corrections, or immutable accepted handovers.
- A broad `ALL` policy is not a substitute for per-operation authorization.

Recommendation:
- Replace blanket access only after the frontend and transactional API are ready to use the new contract.
- Define explicit SELECT/INSERT/UPDATE/DELETE policies per table and role.
- Keep sensitive state transitions inside database transactions/RPCs with server-side checks.
- Check account active status in sensitive operations; role JWT claims can remain stale until token refresh.

## 4. Existing functions and triggers

Verified functions:
- `public.bakery_touch_updated_at()`: trigger function, SECURITY INVOKER, sets `updated_at`.
- `public.save_bakery_app_state(p_payload, p_expected_updated_at)`: SECURITY INVOKER; checks `app_metadata.bakery_role` and updates the singleton row only when `updated_at` matches the expected timestamp.

Verified triggers:
- `bakery_state_touch_updated_at` on `bakery_app_state`.
- `bakery_shops_touch_updated_at` on `bakery_shops`.

The optimistic timestamp save is useful for legacy shared-state concurrency. It does not provide atomic multi-record cash/stock handovers. Keep it for legacy data until the migration is complete; new financial transitions need dedicated transactional operations and idempotency.

## 5. Data types, constraints and indexes

- Shop delivery `quantity` is integer and constrained to be positive.
- Shop delivery `unit_price_riyal` is NUMERIC with a non-negative check; generated `total_riyal` is quantity × unit price.
- Shop payment `amount_riyal` is NUMERIC with a positive check.
- These NUMERIC fields do not currently enforce whole-riyal values. The target financial model should enforce integer rials (or NUMERIC with an explicit integer check) and snapshot the applied price and total.
- Shop names have a trimmed length check and a partial unique index for active names.
- Existing indexes cover shop/date and created_by lookups, in addition to primary keys.

The performance advisor reported five indexes as unused at audit time:
- `bakery_app_state_updated_by_idx`
- `bakery_shop_deliveries_shop_date_idx`
- `bakery_shop_deliveries_created_by_idx`
- `bakery_shop_payments_shop_date_idx`
- `bakery_shop_payments_created_by_idx`

Do not drop these based on a single low-traffic observation. Re-evaluate after realistic workload measurements and query-plan review.

## 6. Account metadata inventory

The Auth catalog reported two users, both carrying a trusted bakery role in `raw_app_meta_data`: one owner and one seller. No email addresses, UUIDs, or other identity details are included in this report.

The existing seller identity is therefore not yet a multi-seller registry. Future seller accounts require stable profile records and a non-destructive deactivation lifecycle.

## 7. Security and performance advisor results

Security advisor:
- `auth_leaked_password_protection`: warning — leaked password protection is disabled.

This should be enabled in Supabase Auth settings after checking compatibility with the current passwords and login experience. Do not change passwords or block existing accounts as part of this database migration.

Performance advisor:
- Five unused-index notices listed above.
- No index deletion is recommended without workload evidence.

## 8. Backup and restore evidence

The database audit tools used here did not return a project-specific last-backup timestamp or a completed restore-test record. Therefore backup freshness and recoverability remain **unverified**, not assumed.

Before any production migration:
1. Confirm the available backup method and retention for this exact project/plan.
2. Capture a fresh restorable backup/export appropriate to the plan.
3. Verify that a restore path is available and document the recovery point.
4. Keep the original JSONB state unchanged during initial additive rollout.

## 9. Safe database implementation order

1. Create an additive relational schema proposal; do not drop or rename legacy objects.
2. Establish stable user profiles and explicit owner/seller permissions.
3. Add append-only cash and bread movement tables with integer amounts/quantities, actor, timestamp, source, and idempotency key.
4. Add workday, shift, handover, and handover-line tables with database-enforced one-active-seller invariant.
5. Implement handover submission/acceptance as atomic transactional operations; accepted values become immutable and corrections are compensating entries.
6. Add effective-dated direct/shop price history; store applied unit price and total per transaction.
7. Explicitly verify Data API exposure/grants for each new table; RLS and API exposure are separate controls.
8. Add database tests for concurrency, role separation, idempotency, rollback, immutable handovers, and integer arithmetic.
9. Reconcile legacy JSONB by date and category before enabling any module.
10. Run security/performance advisors and verify backup/restore before a controlled production rollout.

## 10. Explicitly not done

- No production migration or DDL was applied.
- No RLS policy, grant, function, trigger, or index was changed.
- No production row was inserted, updated, or deleted.
- No Auth user or password was changed.
- No Supabase development branch was created; branch billing was not initiated.
- No deployment or application runtime code was changed.
- No backup/restore success or load capacity is claimed.

## 11. Gate before first schema migration

The next safe implementation artifact should be a reviewed additive schema proposal plus executable database tests. It must not be applied to production until the exact schema, RLS behavior, Data API grants, backup/restore evidence, and rollback plan are verified.


## 12. Runtime code cross-check (main branch, 2026-12-01)

A read-only review of the current runtime and the approved follow-up changes confirms:

- The visible application identity is now **مخبزة الكوثر**. This is an interface label; the Supabase project metadata and repository name were intentionally not renamed.
- Direct-sale bread price remains 40 rials by default. Each new operating day snapshots the configured direct-sale price. When the configured price is changed, existing day records without a snapshot are frozen at the previous setting before the new setting is saved. Daily revenue, waste, charity, worker bread values, owner/house bread values, and new bread-debt entries use the selected day's price.
- Shop deliveries use the separate `S.settings.shopPrice` setting (default 34 rials) and store the applied `unit_price_riyal` on each delivery. Later setting changes do not recalculate already stored delivery totals.
- The shop interface still exposes update/delete operations for posted deliveries and payments. The append-only correction model remains unimplemented; replace those controls only when correction records, transactional RPCs, audit, and RLS are ready.
- The existing in-app JSON backup still serializes only the shared operating-state object (settings, days, and ledger). It excludes the separate shops, deliveries, and payments tables. The interface now labels it as a partial backup and warns that restore replaces shared operating state and may sync it to the cloud.
- Whole-rial validation remains enforced by the UI, not fully by PostgreSQL. Delivery unit price and payment amount are still NUMERIC(12,2)/NUMERIC(14,2), so direct API writes can bypass the whole-rial rule.
- The shared-state JSONB save path and optimistic concurrency RPC remain active. Do not remove or replace them until a tested transactional alternative is deployed.

A disposable PostgreSQL 17 CI fixture is being added from the verified live catalog. It is a test-only mirror with minimal Auth stubs, not a migration and not a Supabase branch. Its purpose is to exercise the current RLS, function, constraints, and generated totals without writing to production.

These are code-level observations and test-fixture notes; they do not claim that the append-only model or complete cloud backup/restore has shipped.
