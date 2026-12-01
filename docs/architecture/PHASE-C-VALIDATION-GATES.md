# مخبزة الكوثر — Phase C Validation and Test Gates

**Status:** Test plan prepared; database tests not executed  
**Scope:** Database design and future additive migration validation  
**Production:** read-only throughout this phase

## 1. Current test-environment facts

Verified:
- Supabase production is PostgreSQL 17.12 and ACTIVE_HEALTHY.
- The Supabase extension catalogue offers `pgtap` version 1.3.3, but it is not currently installed in the production database.
- No Supabase development branches currently exist for this project.
- The available execution environment has Node.js 22, but no Supabase CLI, PostgreSQL client (`psql`), or Docker executable.

Consequences:
- Do not install pgTAP or create a branch in production as a shortcut.
- Do not claim the schema proposal has been executed or database-tested.
- A Supabase branch must not be created until its cost is known and accepted. A local PostgreSQL/Supabase CLI environment is preferred if it can be provisioned without charge.

## 2. Required test layers

### A. Static schema review
- All foreign keys target the correct stable entity.
- All legacy source identifiers are stored as text where needed; legacy IDs are not UUIDs.
- All money columns for new transactions are whole-rial integer types.
- All bread quantities are integer counts.
- All exposed public tables have RLS enabled.
- No broad `FOR ALL` policies are introduced.
- No SECURITY DEFINER function is added to the exposed public schema.
- Explicit grants are reviewed separately from RLS.
- All transaction functions have fixed search_path and least-privilege execution grants.

### B. Database invariant tests
- At most one row has `bakery_shifts.status='active'`.
- Only an active seller can start a shift.
- A seller cannot start another shift while any active shift exists.
- A handover must connect two different sellers on the same workday.
- A handover cannot be submitted without cash, morning bread, and evening bread counts.
- Submission freezes outgoing values but does not activate the incoming shift.
- Only the intended incoming seller can accept the submitted handover.
- Acceptance stores actual received counts, records variances, closes the outgoing shift, and activates the incoming shift atomically.
- A discrepancy requires a non-empty note.
- A failed acceptance rolls back all state changes.
- An accepted handover cannot be edited or deleted through application roles.
- Corrections create compensating records with actor, reason, and timestamp.
- Handover never creates revenue, expense, production, or a cash movement.
- Repeated idempotency key plus identical request returns the original result.
- Reusing an idempotency key with a different request hash is rejected.
- Direct/shop price periods do not overlap.
- New direct and shop transactions snapshot their applied prices.
- Seller cannot change profiles, role, activation state, or price history.
- Deactivated sellers cannot perform sensitive writes, even if their JWT role claim is stale.

### C. RLS and API tests
Test separately as:
1. unauthenticated caller;
2. owner;
3. active seller;
4. deactivated seller;
5. authenticated account with missing/invalid bakery role.

For each table, test SELECT/INSERT/UPDATE/DELETE independently. Verify table grants and Data API exposure independently of RLS. Verify that an UPDATE has both a SELECT policy and a correct WITH CHECK condition.

### D. Concurrency tests
- Launch multiple simultaneous shift-start attempts; exactly one succeeds.
- Launch duplicate handover accept requests; exactly one state transition is committed.
- Launch simultaneous idempotent retries; exactly one business operation is recorded.
- Concurrent unrelated writes must not lose or overwrite each other.

### E. Reconciliation tests
- Compare every legacy date and category to the new read model.
- Compare cash opening float, expected cash, physical count, and variance.
- Compare customer debt balances by original entry ID and original customer text.
- Compare bread counts by morning/evening and movement purpose.
- Compare shop delivery quantities, applied prices, totals, and payments.
- Do not mark historical payroll as verified if the effective rates for that date are unknown.
- Preserve any fractional-rial legacy values without rounding.

## 3. Acceptance thresholds

- Zero lost legacy source records.
- Zero unexplained differences in cash, debt, shop balances, or bread counts.
- Zero unauthorized operations in role tests.
- Zero duplicate business transactions under retry/concurrency tests.
- Zero partial handover state after injected transaction failures.
- All historic records without reliable applied price/rates remain explicitly marked unverified.
- Rollback restores the exact pre-migration state and leaves the legacy JSONB row unchanged.

## 4. Test execution approach

Preferred no-cost route:
1. Use a local Supabase CLI stack only after a CLI and Docker runtime are available without charge.
2. Create a local disposable database from the repository migrations.
3. Install/enable pgTAP only in that disposable test database if required.
4. Apply the proposed migration to the disposable database.
5. Run pgTAP tests, SQL integration tests, and client API tests.
6. Recreate the database from scratch and replay all migrations to prove clean reproducibility.
7. Capture test logs and exact tool versions in the PR.

Fallback:
- If a local environment cannot be provisioned at no cost, first check whether a Supabase branch can be created for $0. Do not create it unless the quote is $0 or the user explicitly accepts the quoted charge.
- Do not use production as a test database.

## 5. Current gate decision

**Not ready for production migration.**

Reasons:
- No executable non-production PostgreSQL environment is currently available in the active tool environment.
- pgTAP is listed in the extension catalogue but is not installed.
- Backup freshness and restore have not been verified.
- Historical browser-local data and exported backup text have not been inspected.
- Seller identity crosswalk and historical rate provenance remain unresolved.

The correct next action is to establish a free non-production test environment or stop before database DDL. The existing application and production database remain untouched.
