# Phase F — Financial Integrity & Append-Only Shop Accounting

**Status:** Engineering specification only; not an executable migration.  
**Production impact:** None. No schema, data, Auth, RLS, Edge Function, or runtime changes are performed by this document.  
**Prerequisites:** Isolated PostgreSQL/Supabase test environment, reviewed backup/restore path, database tests, and rollout approval.

## 1. Verified production baseline (read-only inspection)

The current Supabase project is ACTIVE_HEALTHY on PostgreSQL 17.12. The four application tables have RLS enabled.

Verified shop-related columns:

- `bakery_shop_deliveries.quantity`: integer, constrained to values greater than zero.
- `bakery_shop_deliveries.unit_price_riyal`: numeric, currently constrained only to values greater than or equal to zero.
- `bakery_shop_deliveries.total_riyal`: generated numeric value equal to quantity multiplied by unit price.
- `bakery_shop_payments.amount_riyal`: numeric, constrained only to values greater than zero.

The current UI now validates whole positive rials for new shop payments, edited payments, edited delivery prices, and the two configured bread prices. This is client-side validation only. The database still accepts fractional numeric values if a caller bypasses the UI.

At the time of this inspection, both shop tables contained zero rows. This is a point-in-time observation, not a guarantee about later state.

The current shop UI still allows editing and deleting delivery and payment rows. The existing RLS policies permit broad authenticated owner/seller operations. There is no append-only shop financial audit model yet.

## 2. Non-negotiable financial invariants

1. All operational money values are whole Moroccan rials; no fractional rial values.
2. Shop delivery quantity is a positive integer.
3. Shop delivery unit price is a positive integer rial amount.
4. Shop payment amount is a positive integer rial amount.
5. Generated delivery totals must remain consistent with quantity × stored historical unit price.
6. Historical transaction prices and amounts must never be recalculated from current settings.
7. A posted financial transaction must not be silently overwritten or deleted.
8. Corrections must preserve the original record and be represented by linked compensating/reversal records with actor, timestamp, reason, and reference to the original.
9. All critical writes must be transactional and idempotent.
10. RLS and database function checks must enforce authorization; UI visibility alone is not authorization.

## 3. Database hardening proposal

After testing against the exact current schema, add database constraints equivalent to:

- `bakery_shop_deliveries.unit_price_riyal > 0`
- `bakery_shop_deliveries.unit_price_riyal = trunc(unit_price_riyal)`
- `bakery_shop_payments.amount_riyal > 0`
- `bakery_shop_payments.amount_riyal = trunc(amount_riyal)`

Prefer additive, explicitly named constraints first. Validate existing rows before enabling constraints. Do not change numeric columns to integer as a shortcut: retain exact existing column semantics unless tests prove a type migration is necessary and lossless.

The `bakery_app_state.payload` JSONB contains additional daily money values. Its validation must be designed from a field-by-field inventory of the actual payload and existing calculation rules. Do not apply a blanket JSON numeric constraint or rewrite legacy values without that inventory.

## 4. Append-only correction model

Design dedicated correction records for shop deliveries and payments. Each correction must include:

- stable correction ID and idempotency key;
- original transaction ID;
- correction type (full reversal or explicit adjustment);
- signed amount/quantity effect where appropriate;
- reason and optional note;
- authenticated actor and server timestamp;
- link to any replacement transaction.

The original delivery/payment remains unchanged and visible in history. The displayed shop balance is derived from original entries plus posted corrections. A correction and its audit record must commit atomically.

Do not implement a generic client-side edit/delete operation for posted financial entries. Replace these controls only when the correction RPCs, RLS policies, audit trail, and reconciliation tests are ready.

## 5. Required tests

- Fractional unit price rejected by the database even when inserted outside the UI.
- Fractional payment amount rejected by the database even when inserted outside the UI.
- Zero and negative financial amounts rejected.
- Positive whole-rial values accepted.
- Generated total equals quantity × stored unit price.
- Current price changes do not alter historical deliveries.
- A correction cannot target a different shop's transaction.
- A repeated idempotency key does not create duplicate corrections.
- A failed correction leaves original and balance unchanged.
- Ordinary app roles cannot update/delete posted financial transactions.
- Authorized correction preserves original data and complete actor/reason/timestamp history.
- Owner and seller visibility remains consistent with the approved shared-visibility model.
- Concurrent corrections cannot double-reverse the same transaction.

## 6. Safe implementation sequence

1. Capture and review a complete backup/restore artifact before any schema work.
2. Provision an isolated test database only after its cost is known and accepted; a free local PostgreSQL environment is preferred where feasible.
3. Reproduce the exact production schema in the test environment.
4. Add whole-rial constraints and run positive/negative database tests.
5. Design and test correction tables, transactional RPCs, idempotency, audit, and RLS.
6. Update the UI to create corrections rather than editing/deleting posted records.
7. Reconcile shop balances and verify historical price preservation.
8. Run security, concurrency, restore, and rollback drills.
9. Deploy additively with a tested rollback plan. Do not disable or remove existing operations until the replacement is verified.

## 7. Explicit non-actions

This phase does not authorize:

- production migrations or direct SQL changes;
- deleting or resetting production data;
- changing Auth users, passwords, or metadata;
- changing RLS policies or grants in production;
- enabling paid infrastructure without explicit cost approval;
- treating client-side validation as database enforcement;
- claiming the append-only correction model is already implemented.
