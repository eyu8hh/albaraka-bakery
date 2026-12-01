# Phase C — Legacy Data Migration and Cutover Plan

**Repository:** `eyu8hh/albaraka-bakery`  
**Branch:** `work/bakery-architecture-phase-b`  
**Status:** Proposed plan only — no migration or production data changes have been applied.

## 1. Objective

Move gradually from the current browser-local state plus the singleton `bakery_app_state.payload` JSONB record toward normalized relational records, while preserving historical meaning, identifiers, financial values, and the ability to return to the legacy read path.

The migration must not be a big-bang rewrite. The existing application remains the operational baseline until the replacement has passed isolated migration, reconciliation, authorization, concurrency, and recovery tests.

## 2. Current source-of-truth map

| Existing data | Current storage | Target direction |
|---|---|---|
| Settings | `S.settings` in local storage / singleton JSONB | Versioned bakery settings and price history |
| Daily operating records | `S.days[date]` in local storage / singleton JSONB | Workday and daily operational records |
| Charges and waste | Nested arrays inside each day | Append-only expense and waste ledgers |
| Old worker period entries | `days[date].shifts.M/E` | Historical worker-period records, distinct from seller shifts |
| Debt and repayment | `S.ledger[]` in local storage / singleton JSONB | Debt and repayment ledger |
| Shop master data | `bakery_shops` | Normalized shop records |
| Shop deliveries | `bakery_shop_deliveries` | Immutable delivery records with historical unit-price snapshot |
| Shop payments | `bakery_shop_payments` | Append-only payment records |
| Closed-day summary | Nested `days[date].snap` | Reproducible derived snapshot plus preserved legacy snapshot |
| Local merge base | Browser key `bakery_v1_cloud_base` | Temporary synchronization metadata only; not business history |

The legacy application uses non-UUID IDs generated in the browser. Migration source identifiers must therefore remain text (for example, `source_id`) unless a separately verified mapping is maintained.

## 3. Semantics that must be preserved

1. `loavesM` and `loavesE` are used by the current code as revenue-basis counts. The source does not prove that they mean produced quantity, sold quantity, or transferable stock. Do not rename or migrate them as production or inventory without a verified business definition.
2. Legacy `shifts.M/E` are morning/evening worker-pay slots for dough, cook, and seller roles. They are not the new seller duty shifts and must not be converted into authenticated seller-shift records.
3. Existing debt rows preserve the monetary amount when the debt was created. Preserve that amount exactly; do not recompute old debt from today's price.
4. Shop delivery rows preserve `unit_price_riyal` and `total_riyal`. Preserve historical delivery prices and totals; do not reprice old deliveries when current settings change.
5. `snap` is a derived historical summary, not a full source ledger. Preserve the original snapshot for traceability while independently validating any recomputed equivalent.
6. Worker names copied forward by the legacy interface do not prove attendance or presence.
7. The legacy state has separate business concepts for owner cash, house cash, owner bread, house bread, internal worker consumption, charity, waste, and shop transactions. Do not collapse these into a generic expense or sale without explicit mapping rules.

## 4. Price migration safeguards

The current `settings.price` value is used by more than one calculation, including revenue-related calculations, debt creation, waste valuation, and worker due calculations. Shop delivery rows use a separate unit-price snapshot, but the current shop delivery insertion path also reads the general price setting.

The intended current business prices are 40 riyals for direct sales and 34 riyals for shop deliveries, with owner-adjustable settings. This target split must not be implemented by mechanically renaming `settings.price`.

Before changing price logic:

- Define which operational flows use direct-sale price, shop price, or a separately negotiated price.
- Define how the direct-sale price applies to debt creation and repayment; repayment remains an amount, not a quantity repriced at today's value.
- Define whether waste, charity, owner consumption, house consumption, and internal worker consumption are valued for reporting, and which price basis applies.
- Define the wage calculation basis for dough and cook before changing it.
- Add effective-dated price history and store the applied price on each new transaction that needs a price snapshot.
- Keep all historical amounts and delivery price snapshots immutable.

The two current prices are configuration targets, not permission to rewrite old transactions.

## 5. Target migration architecture

### 5.1 Principles

- Additive schema changes first; no destructive renames or drops during migration.
- Preserve legacy IDs as text source identifiers.
- Give new records stable database-generated UUID primary keys.
- Store money as integer riyals (or another explicitly selected smallest unit), not floating-point values.
- Use database transactions for operations that must succeed or fail together.
- Use idempotency keys for import batches and user-submitted financial operations.
- Keep append-only financial and stock/custody movements; corrections become compensating entries with actor, time, and reason.
- Enforce role, active-seller, workday, and single-active-shift invariants in the database, not only in browser code.
- Use least-privilege RLS policies and test owner, active seller, inactive seller, and unauthenticated access independently.
- Keep the old JSONB payload read-only once a given dataset has moved to the new authoritative model.

### 5.2 Proposed normalized domains

Use the existing schema proposal as the baseline for profiles, workdays, seller shifts, handovers, cash movements, bread movements, price history, idempotency, and audit log.

Additional daily operational tables should be introduced only after the field mapping and business semantics are verified. Do not create a second generic ledger that duplicates every domain table without a clear query or audit requirement.

## 6. Migration sequence

### Stage 0 — Protect and baseline

1. Obtain a verified, complete export of the current singleton payload and all three shop tables.
2. Record export timestamps, row counts, date ranges, checksums, and source project identity.
3. Preserve the current Git commit and database migration list.
4. Confirm a non-production database can be used at no unapproved cost.
5. Complete an isolated restore drill before any schema/data migration.
6. Capture baseline totals and counts by dataset, including debts, repayments, deliveries, payments, and daily snapshots.

**Exit gate:** complete, verified recovery point and reproducible baseline.

### Stage 1 — Build isolated schema

1. Create additive migrations in a local or isolated non-production database.
2. Add normalized tables, constraints, indexes, RLS, grants, and transaction-safe RPCs.
3. Add migration-run metadata and idempotency constraints.
4. Add explicit legacy provenance fields such as source table, source key, source date, and import batch ID.
5. Add no production data writes during this stage.

**Exit gate:** migrations apply cleanly from an empty database and from a representative schema baseline; security and invariant tests pass.

### Stage 2 — Build deterministic extraction and mapping

1. Export the legacy JSONB payload and shop tables without modifying them.
2. Parse the payload using a versioned migration script, not browser UI logic.
3. Map every legacy field to a documented target field.
4. Keep unknown or ambiguous fields in a quarantine report; never silently discard them.
5. Preserve original raw source fragments or a protected source archive for audit.
6. Keep old string IDs in `source_id`; generate target UUIDs and maintain an explicit source-to-target mapping.
7. Convert monetary values to integer riyals only after validating their unit and precision.
8. Preserve timestamps, local dates, empty values, and historical snapshots without inventing missing values.

**Exit gate:** deterministic extraction produces identical results from the same source and mapping version.

### Stage 3 — Dry-run import

1. Import into isolated staging tables or a disposable non-production database.
2. Make each import batch idempotent.
3. Report accepted, rejected, duplicate, and quarantined rows by dataset.
4. Validate foreign keys, date ranges, counts, totals, and all source-to-target mappings.
5. Verify debt amounts and shop historical price snapshots byte-for-byte or value-for-value.
6. Compare every legacy day snapshot with the corresponding target-derived values and explain expected differences.

**Exit gate:** zero unexplained missing or duplicated records and zero unexplained monetary variance.

### Stage 4 — Shadow read and reconciliation

1. Keep the legacy JSONB model authoritative for live operations.
2. Populate the isolated normalized model from a controlled snapshot.
3. Run equivalent read queries against legacy and normalized representations.
4. Compare day summaries, debt balances, worker due, cash reconciliation, shop balances, and historical reports.
5. Log differences without exposing sensitive data.
6. Resolve every material mismatch before proceeding.

Do not enable browser dual-write to production as a shortcut. Two independent write paths create split-brain and partial-commit risks. If a temporary production projection is later justified, it must be driven by a transactional outbox or an equivalent durable mechanism, be observable and replayable, and have a defined removal date.

**Exit gate:** shadow comparisons remain within documented exact tolerances; financial values should match exactly unless a specifically approved rounding rule applies.

### Stage 5 — Controlled read cutover

1. Choose one bounded dataset or read surface at a time.
2. Enable the normalized read path behind a server-controlled feature flag.
3. Keep a fast rollback to the legacy read path.
4. Compare outputs for a monitored period.
5. Expand only after error, latency, and reconciliation checks pass.

Do not switch all domains simultaneously.

### Stage 6 — Controlled write cutover

1. Move one domain at a time to a database transaction/RPC that is the sole authoritative write path.
2. Require idempotency keys for retried operations.
3. Enforce actor authorization and business invariants server-side.
4. Preserve audit records and append-only corrections.
5. Stop writing that domain into the legacy JSONB payload after the new write path is verified.
6. Keep legacy data available read-only for comparison and recovery.

Do not maintain independent writes to both the JSONB payload and normalized tables. If an integration projection is needed, use an outbox and make the projection rebuildable.

### Stage 7 — Reconciliation and stabilization

- Verify all row counts and source-to-target mapping coverage.
- Verify cash custody, bread handover quantities, seller shift uniqueness, and variance handling.
- Verify all historical debt amounts and shop transaction snapshots.
- Verify audit trails, RLS, stale-session behavior, and inactive-user denial.
- Run concurrency, duplicate-submit, rollback, and failure-injection tests.
- Run performance tests using representative synthetic data.
- Complete a full backup and restore drill using the normalized model.

### Stage 8 — Retire legacy writes, not legacy evidence

Only after an agreed stabilization period:

- Disable legacy write paths.
- Keep a protected read-only legacy archive for the required retention period.
- Keep source-to-target mapping and import manifests.
- Remove obsolete runtime code only in a separate reviewed change.
- Do not drop the legacy table or delete browser backups until retention, restore, audit, and legal/operational requirements are satisfied.

## 7. Rollback strategy

Rollback is dataset-scoped and state-aware:

- Before cutover: discard isolated staging data and keep legacy production unchanged.
- During read cutover: turn off the feature flag and return to the legacy read path.
- During write cutover: stop new writes, reconcile the last committed operation boundary, and use the documented reverse projection or restore procedure. Never blindly overwrite newer normalized transactions with an older JSONB snapshot.
- After stabilization: use audited compensating transactions or a tested restore plan. Preserve the complete post-cutover event history.

A rollback plan is not valid until it has been executed successfully in an isolated test.

## 8. Required test matrix

| Area | Required evidence |
|---|---|
| Extraction | Deterministic repeatable output |
| Completeness | Counts and source-key coverage for every dataset |
| Financial integrity | Exact totals and historical amounts |
| Historical prices | No repricing of old shop deliveries or debts |
| Referential integrity | No orphaned shop, delivery, payment, day, or actor references |
| Idempotency | Repeated import/request creates no duplicate |
| Transactions | Injected failure leaves no partial business operation |
| Concurrency | Competing writes preserve all invariants |
| Authorization | Owner, active seller, inactive seller, and anonymous tests |
| Audit | Actor, action, timestamp, reason, and before/after references |
| Recovery | Isolated restore and rollback drill |
| Performance | Representative load, spike, soak, and query-plan tests |
| User interface | Mobile workflows, offline behavior, and sync conflict behavior |

## 9. Explicit blockers and unresolved business semantics

These are not safe to infer from source code:

1. Whether the legacy morning/evening loaf counts represent production, sales, or another revenue basis.
2. The precise price basis for debt, waste, charity, owner/house consumption, worker consumption, and wage calculations after separating direct and shop prices.
3. Whether any historical browser-local data exists that is newer than the cloud payload and not represented in the inspected database snapshot.
4. The actual completeness and recoverability of external backup copies.
5. The final brand/display name; the current checked-in interface still says “مخبزة البركة”, while the active project discussion also uses “مخبزة الكوثر”.

Do not change these semantics, identity labels, or historical records until the relevant source or owner decision is verified.

## 10. Current environment and non-actions

At the time of this plan:

- Supabase project `svbrddhkhoqwztwxlbhj` was reachable and reported `ACTIVE_HEALTHY`.
- The project reported PostgreSQL 17.12.
- The project had no development branches listed.
- No Supabase branch or paid resource was created.
- No production schema, row, Auth, Edge Function, or setting was changed.
- No migration was applied or tested against production.
- No runtime application code was changed.
- Runtime, end-to-end, load, stress, and recovery tests remain outstanding.

## 11. Approval gates

The plan may proceed to implementation only after:
- a no-cost isolated test environment is available or another explicitly approved safe test environment is provided;
- backup completeness and restore are proven;
- ambiguous operational semantics are resolved;
- migrations, RLS, transaction, and idempotency tests pass;
- rollback has been rehearsed.

Until then, this document is an implementation plan, not evidence that migration is complete.
