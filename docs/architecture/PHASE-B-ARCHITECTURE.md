# مخبزة الكوثر — Architecture & Safe Evolution Plan

**Status:** Phase B design baseline (documentation only)  
**Repository:** `eyu8hh/albaraka-bakery`  
**Production database:** Supabase project `svbrddhkhoqwztwxlbhj`  
**Branch:** `work/bakery-architecture-phase-b`  
**Rule:** This document does not authorize or perform a production schema migration, account change, password reset, or deployment.

## 1. Verified baseline

The inspected application is a single-page Arabic RTL application in `index.html`. It uses Supabase JS v2 from a CDN, browser `localStorage`, a shared JSONB state row, and dedicated shop tables.

The verified public tables are:

- `bakery_app_state`: singleton row (id=1), JSONB `payload`, `updated_at`, `updated_by`.
- `bakery_shops`: shop master data.
- `bakery_shop_deliveries`: shop delivery quantities and a stored `unit_price_riyal`.
- `bakery_shop_payments`: shop payments.

RLS is enabled on all four tables. Existing policies allow authenticated users whose trusted JWT `app_metadata.bakery_role` is either `owner` or `seller` to perform all operations on all four tables. This is shared access, not a fine-grained permission model.

The current application:
- Has one hard-coded owner login name and one hard-coded seller login name.
- Displays seller identity as `AYB&YSF`; password reset Edge Function targets one fixed seller email.
- Stores most daily operations in `bakery_app_state.payload` (JSONB).
- Uses optimistic timestamp-based saves and a client-side three-way merge.
- Calculates direct daily revenue from one global `settings.price` value (default 40).
- Creates shop deliveries using that same global price, despite the approved shop price being 34.
- Allows shop delivery/payment rows to be edited or deleted from the UI.
- Has no first-class seller shift or handover record.

The Supabase project is ACTIVE_HEALTHY on PostgreSQL 17.12. Three existing migrations are recorded:
- `20261123101426_bakery_shared_data_and_shops`
- `20261123101434_secure_bakery_trigger_search_path`
- `20261123102809_bakery_optimistic_shared_save`

No production data or schema was changed as part of this design branch.

## 2. Approved operating rules

### Currency and prices
- Store and calculate all operational amounts in whole Moroccan rials (1 dirham = 20 rials).
- Direct customer bread price: **40 rials per loaf**.
- Shop bread price: **34 rials per loaf**.
- Prices remain configurable by an authorized owner.
- Every financial operation stores the applied unit price and calculated total at creation time. A later price change must never rewrite historical transactions.

### Seller shifts
- Only one seller may be active at a time.
- A seller may work a full day or a partial day.
- A workday may contain sequential shifts; each shift belongs to one seller.
- A handover transfers the **entire counted cash balance** to the next seller and the **entire remaining bread stock** (morning/evening quantities separately).
- The outgoing seller records the delivered cash and bread quantities.
- The incoming seller confirms the received cash and quantities.
- Any discrepancy is explicitly recorded; it is never silently adjusted or hidden.
- The handover is a custody transfer, not a sale, expense, income, or new production event.
- The next seller cannot become active until the handover is accepted.
- The two shifts remain separately reportable and roll up into the same workday.

## 3. Target modular architecture

Keep a **Modular Monolith**. Do not introduce microservices, sharding, Redis, queues, or a separate API gateway without measured need.

Logical modules:
1. Identity and account administration.
2. Workdays and seller shifts.
3. Cash custody and cash movements.
4. Bread production, stock and movements.
5. Direct sales, debts and collections.
6. Shop deliveries and shop payments.
7. Pricing and price history.
8. Audit trail and reporting.
9. Sync/offline recovery.

The browser remains a thin client. Financial state transitions and custody transfers must be performed through transactional PostgreSQL functions/RPCs, not as multiple independent browser writes.

## 4. Proposed relational model (design only)

The following are target entities, not tables created by this change:

| Entity | Responsibility | Important constraints |
|---|---|---|
| `bakery_user_profiles` | Map Auth user UUID to stable username, role and active flag | Unique normalized username; role allow-list; deactivation is non-destructive |
| `bakery_workdays` | One business day in Africa/Casablanca | Unique business date; explicit open/closed state |
| `bakery_shifts` | Seller's full/partial work interval | One active seller shift globally; end after start; one seller per shift |
| `bakery_shift_handovers` | Handover between outgoing and incoming shifts | Unique handover per outgoing shift; state machine; immutable accepted record |
| `bakery_shift_handover_lines` | Counted cash and bread by stock category | Non-negative integer amounts/quantities; delivered and received values both retained |
| `bakery_cash_movements` | Append-only cash ledger | Integer rials; typed source; idempotency key |
| `bakery_bread_movements` | Append-only stock ledger | Integer loaf quantities; category (morning/evening); typed source |
| `bakery_price_history` | Effective-dated direct/shop prices | Non-overlapping effective periods; values in whole rials |
| `bakery_audit_log` | Who did what, when, and why | Append-only to app roles; before/after snapshots where appropriate |
| `bakery_idempotency_keys` | Prevent duplicate submissions | Unique key per authenticated actor and operation scope |

### Handover state machine

`draft -> submitted -> accepted`

- Draft: outgoing seller enters the counted cash and remaining bread.
- Submitted: values are frozen for review; no next active shift yet.
- Accepted: incoming seller confirms receipt. Store both sides' values and derived variances. In one database transaction, close the outgoing shift, post the custody transfer, and activate the incoming shift.
- If the incoming seller reports a difference, acceptance can still be recorded with a mandatory discrepancy note; the recorded delivered and received values remain distinct.
- A correction after acceptance is a compensating adjustment with actor, timestamp and reason. Never rewrite the original accepted handover.

The exact cash/bread amounts are not guessed from calculated expected balances. They are physically counted values entered at handover.

## 5. Transaction and concurrency rules

Critical transitions use a single PostgreSQL transaction and row locks:
- Starting a shift locks the workday/active-shift coordination row and checks that no other active seller shift exists.
- Submitting/accepting a handover locks both relevant shift records and the handover record.
- Unique constraints and partial unique indexes provide a database-level backstop for one active shift.
- RPC operations accept an idempotency key so retries after mobile network loss cannot duplicate a handover or movement.
- Cash and stock transfers are posted atomically; either all related records commit or none do.
- Do not use eventual consistency for cash, stock custody, accepted handovers, payments, or debt balances.

## 6. Authorization model

- Use trusted `app_metadata` or a server-controlled profile mapping; never use user-editable `user_metadata` for authorization.
- Owner: account administration, price configuration, correction approvals, full reporting.
- Seller: daily operations and own shift actions; may view shared operational information as approved by the business rules, but cannot manage users or alter price settings.
- Both existing parties retain visibility into shared bakery records where the current operating model requires it.
- Authorization must be enforced by RLS and transactional RPC checks, not only by hiding UI controls.
- Deactivating an account prevents future sign-in/operations but does not delete historical records.
- Avoid relying only on JWT role claims for immediate deactivation because existing JWTs can remain valid until refreshed; enforce active account status in sensitive server-side transitions.

## 7. Financial and inventory correctness

- Use integer rials for all money amounts and integer loaf counts.
- Never use JavaScript floating-point totals as the authoritative financial ledger.
- Snapshot `unit_price_riyal` and `total_riyal` on each direct sale/shop delivery/debt item.
- Distinguish produced, available, sold, debt-issued, donated, wasted, internally consumed, and handed-over stock.
- Handover lines move custody only; they do not create revenue or production.
- Do not infer old historical prices where the original transaction price cannot be proven. Mark uncertain legacy history as legacy/unverified rather than inventing values.

## 8. Safe migration strategy

1. Keep the current production app and `bakery_app_state` intact while designing.
2. Create additive relational tables first, with RLS enabled and no permissive blanket policies.
3. Add transactional RPCs and database tests.
4. Build a compatibility/read-only inspection path to compare legacy JSONB totals with the new ledger.
5. Backfill only data that can be mapped deterministically. Preserve the original JSONB payload as an immutable reference/export before any cutover.
6. Run shadow calculations and reconciliation across representative historical dates.
7. Switch one module at a time behind a feature flag; do not dual-write the same financial event from two independent code paths.
8. Retain a tested rollback path. Do not drop or rename legacy tables/columns during initial rollout.
9. Only after acceptance tests pass, schedule a controlled production cutover.

No production migration should be applied until schema, RLS, RPCs, test cases, backup and rollback are reviewed.

## 9. Required tests before rollout

- One active seller shift invariant under concurrent start requests.
- Handover cannot be submitted without cash and both bread counts.
- Incoming seller cannot start before handover acceptance.
- Delivered and received values remain separately auditable when different.
- Replaying the same idempotency key creates exactly one handover and one set of movements.
- Transaction failure leaves no partial cash or stock transfer.
- Accepted handovers cannot be edited/deleted by owner or seller through ordinary app APIs.
- Seller cannot create accounts, change prices, or alter another seller's identity.
- Owner can manage seller accounts without deleting historical ownership.
- Direct price 40 and shop price 34 are independently applied and snapshotted.
- Changing future prices does not alter prior transactions.
- Legacy day totals and new ledger totals reconcile before cutover.
- Offline retry and concurrent device sync do not duplicate financial movements.

## 10. Known risks and unresolved verification

- The current application stores most historical operations in a single JSONB payload; a complete field-by-field backfill mapping has not yet been established.
- The existing password-reset Edge Function targets a single fixed seller account and must be replaced only after actual Auth user IDs and current login compatibility are inspected.
- The current app's username-to-email mapping is hard-coded. The target design must move this mapping to an owner-managed, server-validated account registry.
- Shop tables currently reported zero rows during this inspection; verify again before migration.
- Existing shop delivery/payment update and delete controls conflict with an append-only financial audit model. Replace them with reversal/adjustment entries after the new model is proven.
- Current browser save/merge logic must not remain the authority for new financial transitions.
- Load tests at 100/500/1,000/5,000 concurrent users are a later infrastructure-dependent validation, not a current capability claim.

## 11. Next implementation sequence

1. Additive schema proposal and pgTAP/database invariants.
2. RLS and server-side role helpers.
3. Transactional shift lifecycle RPCs.
4. Cash and bread movement ledgers.
5. Price history and separate direct/shop price paths.
6. Seller account administration and safe identity migration.
7. UI integration behind a controlled feature flag.
8. Browser/API tests, reconciliation, security review and rollout.
