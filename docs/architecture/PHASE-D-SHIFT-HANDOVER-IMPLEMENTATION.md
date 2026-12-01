# Phase D — Seller Shifts and Custody Handover Implementation Specification

**Status:** Engineering specification only; not an executable migration.
**Target:** Al Kawther Bakery application.
**Production impact:** None. No schema, data, Auth, Edge Function, or runtime changes are authorized by this document.
**Prerequisites:** Verified complete backup and isolated restore; executable non-production PostgreSQL environment; approved seller identity crosswalk.

## 1. Purpose and non-negotiable business rules

Implement two distinct seller work periods within one bakery workday. The active seller has custody of the cashbox and remaining bread stock. A handover transfers custody; it is not a sale, expense, revenue event, production event, or stock creation event.

Required rules:

1. Exactly one active seller globally at a time.
2. A seller may work a full day or part of a day. Shift duration is recorded as actual start/end timestamps; no assumption that every shift is morning/evening.
3. The outgoing seller submits a handover containing:
   - cash physically handed over, in whole Moroccan rials;
   - remaining morning bread count;
   - remaining evening bread count.
4. The incoming seller independently records what was actually received.
5. The handover is not complete until the incoming seller explicitly accepts it.
6. The next seller cannot become active before acceptance commits successfully.
7. Delivered and received values are immutable after acceptance. A difference is retained, never auto-corrected or hidden.
8. Any difference requires a reason/note before acceptance.
9. The handover record changes custody only. It must not create cash ledger movements or bread movement rows.
10. Corrections after acceptance are separate compensating records with actor, timestamp, reason, and links to the original record.
11. All financial amounts use integer whole rials. The currency conversion is 20 rials = 1 dirham.
12. Direct-sale and shop prices are independent, editable owner-controlled values. Initial approved values are 40 and 34 rials respectively. Every sale/delivery retains its applied unit price.
13. The owner and authorized sellers retain shared visibility of operational records; role differences govern allowed actions, not silent hiding of records.
14. Preserve legacy account compatibility during identity migration. Never match free-text worker names to Auth users automatically.

## 2. State machine

### Seller shift

- `planned` → `active` → `completed`
- A shift may be started only by an active seller profile.
- At most one `active` shift may exist for the bakery.
- A shift can become `completed` only through an accepted handover or an explicitly audited day-end close procedure.
- No client-side toggle may directly set the active seller.

### Handover

- `draft` → `submitted` → `accepted`
- `draft` may be edited by its outgoing seller while the shift remains active.
- `submitted` freezes the delivered values. The incoming seller may enter received values and a discrepancy note.
- `accepted` is immutable to normal application roles.
- No timeout or automatic acceptance is permitted.
- A rejected/cancelled handover must be represented by a documented transition and audit event; do not delete it.

## 3. Transactional operation contracts

All transitions must execute in PostgreSQL transactions through narrowly scoped RPC functions. The browser must not emulate a transaction using multiple independent Supabase writes.

### 3.1 Start shift

Input: workday ID, idempotency key.

Within one transaction:

1. Lock the workday row.
2. Verify the authenticated user maps to an active seller profile.
3. Verify the workday is open.
4. Verify no active shift exists for the bakery.
5. Insert the active shift with actor and server timestamp.
6. Write an audit event.
7. Return the created shift.

Concurrent start attempts must serialize; exactly one succeeds.

### 3.2 Submit handover

Input: active shift ID, delivered cash, morning count, evening count, idempotency key.

Within one transaction:

1. Lock the active outgoing shift and workday.
2. Verify caller owns the active shift.
3. Validate all three values are present and non-negative integers.
4. Validate the intended receiving seller is active and differs from the outgoing seller.
5. Insert a submitted handover and its three count rows.
6. Record actor and server timestamp.
7. Keep outgoing shift active; do not activate the incoming seller.
8. Write an audit event.

### 3.3 Accept handover

Input: handover ID, received cash, received morning count, received evening count, discrepancy note when required, idempotency key.

Within one transaction:

1. Lock the handover, outgoing shift, incoming seller profile, and workday in a consistent lock order.
2. Verify handover is submitted and caller is the intended active receiving seller.
3. Validate all received values as non-negative integers.
4. Calculate each variance as received minus delivered.
5. Require a non-empty discrepancy note if any variance is non-zero.
6. Store received values and acceptance metadata.
7. Mark outgoing shift completed.
8. Create the incoming active shift.
9. Mark handover accepted.
10. Write audit events.
11. Commit all state changes atomically.

If any step fails, no part of the transition may persist.

### 3.4 Idempotency

- Scope keys by actor and operation.
- Store a deterministic request hash.
- Same key + same request returns the original result.
- Same key + different request is rejected.
- Concurrent retries must not create duplicate shifts or handovers.

## 4. Ledger semantics

Keep the custody record separate from financial and inventory movements.

- Opening cash for a workday is an opening-balance snapshot.
- Sales, expenses, owner withdrawals/deposits, household withdrawals, debt repayments, and shop payments are distinct cash movements.
- Bread production/receipt, sale, debt issue, charity, waste, owner/house use, worker internal use, and approved adjustment are distinct bread movements.
- A handover does not add or subtract from either ledger.
- The incoming shift opening custody values come from the accepted received counts, not from a synthetic movement.
- Discrepancies remain visible in the handover reconciliation report. Do not create an automatic expense, income, waste, or adjustment to force balances to zero.

## 5. Pricing and historic records

- Store price history with effective timestamps and non-overlapping periods per price type.
- Owner controls future direct and shop prices separately.
- Initial values: direct = 40 rials; shop = 34 rials.
- Each new transaction snapshots unit price and total at write time.
- Never recalculate old debt, shop delivery, wage, waste, charity, or daily totals using today's price.
- Existing shop delivery rows already carry `unit_price_riyal`; preserve them unchanged.
- Legacy `settings.price` cannot prove historical price for every day. Keep legacy totals and source evidence; mark uncertain history as unverified.

## 6. Identity and compatibility

Before activation:

1. Inspect Auth users and current login flow without changing credentials.
2. Create an explicit owner-approved mapping from existing accounts to owner/seller profiles.
3. Preserve the legacy `AYB&YSF` account as a compatibility identity until the replacement login has been verified end-to-end.
4. Add sellers as profiles with active/deactivated status; never delete a seller who has historical shifts.
5. Prevent deactivated sellers from starting shifts or accepting handovers, including requests made with stale JWT claims.
6. Keep the owner and seller data visibility aligned with the agreed shared-visibility policy.

## 7. Frontend workflow

### Active seller view
- Show current workday, active seller, shift start time, opening cash custody, morning stock, evening stock.
- Provide a clear “تسليم العهدة” action.
- Require delivered values and show a review summary before submission.
- After submission, display “بانتظار تأكيد البائع المستلم”; do not permit a new seller to start.

### Receiving seller view
- Show outgoing seller's submitted values separately from empty received-value inputs.
- Require independent physical counts for cash and both bread periods.
- Display each variance before acceptance.
- Require an explanatory note for any difference.
- Require a final confirmation action.
- After success, show the receiving seller as active and preserve the accepted handover receipt.

### Owner view
- View all shifts, handovers, variances, actors, timestamps, and correction records.
- Owner visibility does not permit editing an accepted handover in place.
- Corrections are additive and linked to the original record.

All controls must be mobile-first, Arabic RTL, keyboard accessible, and resilient to offline/retry behavior. A pending network request must never be shown as accepted.

## 8. Required database constraints and security

- RLS enabled on every new public table.
- Explicit grants reviewed separately from RLS.
- No broad permissive `FOR ALL` policies.
- Partial unique index enforcing one active shift.
- Unique handover per outgoing shift.
- Check constraints for non-negative integer counts and whole-rial amounts.
- Submitted/accepted handover rows protected from direct update/delete by application roles.
- Ledger rows append-only for application roles.
- Fixed `search_path` on any SECURITY DEFINER function; least-privilege execution grants only.
- Validate caller identity inside each RPC; never trust client-supplied actor IDs or role labels.
- Audit sensitive transitions and corrections.

## 9. Test matrix — release blocking

### Functional
- Start full-day shift; start partial-day shift; complete shift by handover.
- Outgoing seller submits exact cash and two bread counts.
- Incoming seller records matching values and accepts.
- Test separate morning/evening stock values.
- Test each individual discrepancy and simultaneous discrepancies.
- Require note on any non-zero variance.
- Verify handover creates no cash/bread ledger movement.
- Verify no second shift can start before acceptance.
- Verify next seller becomes active only after successful acceptance.

### Security and authorization
- Unauthenticated caller cannot read or write protected data.
- Owner can view all and perform only authorized management actions.
- Active seller can operate only their active shift.
- Another seller cannot submit or accept someone else's handover.
- Deactivated seller cannot start or accept.
- Missing/invalid role is denied.
- Direct table writes cannot bypass RPC invariants.
- Accepted handover and ledger immutability is enforced by the database.

### Concurrency and reliability
- Simultaneous start requests: exactly one succeeds.
- Simultaneous accept requests: exactly one transition commits.
- Duplicate retry: one business operation only.
- Same idempotency key with changed payload: rejected.
- Inject failure between each logical step: transaction rolls back completely.
- Network loss after commit followed by retry returns the same result.
- Verify stale client state cannot overwrite newer custody state.

### Reconciliation
- Cash delivered, received, and variance reconcile exactly.
- Morning and evening bread counts reconcile independently.
- Existing workday totals remain unchanged.
- Direct/shop price snapshots remain distinct.
- Legacy JSONB source remains byte-for-byte unchanged during shadow rollout.
- No unexplained cash, stock, debt, or shop-balance differences.

Acceptance threshold: zero lost records, zero unauthorized transitions, zero duplicate business events, zero partial handovers, and zero unexplained reconciliation differences.

## 10. Safe delivery sequence

1. Verify complete backup/export and perform an isolated restore drill.
2. Establish a no-cost local PostgreSQL/Supabase test environment. If unavailable, obtain a Supabase branch quote and require explicit approval for any non-zero charge.
3. Finalize and review the exact migration SQL and RLS policies.
4. Add executable SQL invariant tests and API integration tests.
5. Apply migrations to the disposable environment; replay from empty state.
6. Run role, concurrency, idempotency, failure-injection, and reconciliation tests.
7. Implement the RPC layer and frontend against the test database.
8. Run shadow-read comparisons while legacy writes remain authoritative.
9. Verify backup, rollback, and cutover procedure.
10. Open a production release PR; do not deploy automatically until all gates pass.

## 11. Explicitly out of scope for this phase

- No production migration or SQL execution.
- No production data backfill or deletion.
- No Auth/password changes.
- No automatic identity matching.
- No pricing changes to existing records.
- No paid resources without a quoted cost and explicit approval.
- No change to the public bakery name until the owner confirms whether the live product should display “البركة” or “الكوثر”.
