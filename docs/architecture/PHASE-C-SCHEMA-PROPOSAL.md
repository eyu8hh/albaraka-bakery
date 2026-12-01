# مخبزة الكوثر — Phase C Additive Schema Proposal

**Status:** Design proposal only — not a migration  
**Based on:** Phase B architecture and verified Phase C production audit  
**Target:** PostgreSQL 17 / Supabase  
**Production change:** None

This proposal defines the first relational foundation for shifts, custody handovers, cash and bread movements, effective prices, idempotency, and auditability. It deliberately does not replace the legacy JSONB state or define a destructive cutover.

## 1. Design invariants

1. Exactly one active seller shift globally at any moment.
2. A shift belongs to one workday and one seller.
3. A workday can contain sequential full-day or partial-day shifts.
4. The outgoing seller submits the complete counted cash and remaining morning/evening bread.
5. The incoming seller records what was actually received.
6. Submission does not activate the next seller. Acceptance does.
7. Differences are preserved as variances; they are never silently balanced away.
8. An accepted handover is immutable through normal application APIs.
9. Corrections are compensating records with a reason, actor, and timestamp.
10. Handover is custody transfer only; it must not create sales, expenses, production, or cash income.
11. All money values are whole Moroccan rials; all bread quantities are whole loaves.
12. Every business transaction snapshots the applied price, so future settings cannot rewrite history.
13. Every retryable write has an idempotency key.
14. Legacy JSONB remains available and unchanged until reconciliation passes.

## 2. Proposed entities

### 2.1 `bakery_user_profiles`

Purpose: stable bakery identity for each Supabase Auth account.

Fields:
- `user_id uuid primary key references auth.users(id)`
- `username text not null`
- `display_name text not null`
- `role text not null check (role in ('owner','seller'))`
- `is_active boolean not null default true`
- `created_at timestamptz not null default now()`
- `updated_at timestamptz not null default now()`

Constraints:
- Unique normalized username, e.g. unique index on `lower(trim(username))`.
- Only the owner may create, rename, activate, or deactivate seller profiles.
- Deactivation never deletes or rewrites historic shift/movement records.
- The active flag must be checked in server-side sensitive operations, not only in cached JWT claims.

### 2.2 `bakery_workdays`

Purpose: one operational business date in `Africa/Casablanca`.

Fields:
- `id uuid primary key default gen_random_uuid()`
- `business_date date not null unique`
- `status text not null check (status in ('open','closed'))`
- `opened_by uuid references bakery_user_profiles(user_id)`
- `closed_by uuid references bakery_user_profiles(user_id)`
- `opened_at timestamptz not null default now()`
- `closed_at timestamptz`
- `created_at timestamptz not null default now()`

Constraints:
- `closed_at` is null while open and non-null when closed.
- A workday may have many sequential shifts.
- Date identity is based on the bakery's Casablanca business date, not the device's local timezone.

### 2.3 `bakery_shifts`

Purpose: seller work intervals.

Fields:
- `id uuid primary key default gen_random_uuid()`
- `workday_id uuid not null references bakery_workdays(id)`
- `seller_id uuid not null references bakery_user_profiles(user_id)`
- `shift_kind text not null check (shift_kind in ('full_day','partial_day'))`
- `status text not null check (status in ('active','closed','cancelled'))`
- `started_at timestamptz not null default now()`
- `ended_at timestamptz`
- `started_by uuid not null references bakery_user_profiles(user_id)`
- `ended_by uuid references bakery_user_profiles(user_id)`
- `created_at timestamptz not null default now()`

Constraints:
- `ended_at` must be later than `started_at` when present.
- A partial unique index on a constant expression where `status='active'` guarantees no more than one active seller shift globally.
- A seller must be active and have role `seller` before a shift can start.
- A closed shift cannot be reactivated; a new shift record is created instead.

### 2.4 `bakery_shift_handovers`

Purpose: immutable custody transfer between two shifts.

Fields:
- `id uuid primary key default gen_random_uuid()`
- `from_shift_id uuid not null references bakery_shifts(id)`
- `to_shift_id uuid not null references bakery_shifts(id)`
- `status text not null check (status in ('draft','submitted','accepted','cancelled'))`
- `submitted_by uuid references bakery_user_profiles(user_id)`
- `submitted_at timestamptz`
- `accepted_by uuid references bakery_user_profiles(user_id)`
- `accepted_at timestamptz`
- `discrepancy_note text`
- `created_at timestamptz not null default now()`

Constraints:
- `from_shift_id <> to_shift_id`.
- Unique `from_shift_id` and unique `to_shift_id` prevent duplicate outgoing/incoming handovers.
- The two shifts must belong to the same workday and have different sellers.
- A submitted handover has frozen delivered values.
- Acceptance requires the incoming seller and captures actual received values.
- The next shift becomes active in the same database transaction that accepts the handover and closes the outgoing shift.

### 2.5 `bakery_shift_handover_counts`

Purpose: retain delivered and received custody counts separately.

Fields:
- `id uuid primary key default gen_random_uuid()`
- `handover_id uuid not null references bakery_shift_handovers(id)`
- `item_type text not null check (item_type in ('cash','bread_morning','bread_evening'))`
- `delivered_value bigint not null check (delivered_value >= 0)`
- `received_value bigint check (received_value is null or received_value >= 0)`
- `variance bigint generated or computed by a trusted transaction`
- `created_at timestamptz not null default now()`

Constraints:
- Unique `(handover_id,item_type)`.
- Cash values are rials; bread values are loaf counts.
- All three item types must exist before submission.
- Received values remain null until the incoming seller confirms.
- Discrepancy notes are mandatory when received differs from delivered.
- The exact variance sign convention must be documented and used consistently.

### 2.6 `bakery_cash_movements`

Purpose: append-only operational cash ledger.

Fields:
- `id uuid primary key default gen_random_uuid()`
- `workday_id uuid not null references bakery_workdays(id)`
- `shift_id uuid references bakery_shifts(id)`
- `movement_type text not null` (allow-listed business event types)
- `direction text not null check (direction in ('in','out'))`
- `amount_riyal bigint not null check (amount_riyal > 0)`
- `source_type text not null`
- `source_id uuid`
- `idempotency_key uuid not null`
- `created_by uuid not null references bakery_user_profiles(user_id)`
- `created_at timestamptz not null default now()`
- `reversal_of uuid references bakery_cash_movements(id)`
- `reason text`

Constraints:
- Unique actor/scope/idempotency combination.
- Updates/deletes denied to application roles.
- Corrections use reversal/compensating movements.
- Handover custody transfer is not recorded as cash income or expense. It is represented by the handover record and custody ownership transition.

### 2.7 `bakery_bread_movements`

Purpose: append-only stock ledger.

Fields:
- `id uuid primary key default gen_random_uuid()`
- `workday_id uuid not null references bakery_workdays(id)`
- `shift_id uuid references bakery_shifts(id)`
- `bread_period text not null check (bread_period in ('morning','evening'))`
- `movement_type text not null` (production, sale, debt_issue, charity, waste, internal_use, adjustment)
- `direction text not null check (direction in ('in','out'))`
- `quantity integer not null check (quantity > 0)`
- `source_type text not null`
- `source_id uuid`
- `idempotency_key uuid not null`
- `created_by uuid not null references bakery_user_profiles(user_id)`
- `created_at timestamptz not null default now()`
- `reversal_of uuid references bakery_bread_movements(id)`
- `reason text`

Constraints:
- Updates/deletes denied to application roles.
- A handover does not add stock; it changes the custody shift for the remaining stock.
- Morning and evening stock remain separately countable.

### 2.8 `bakery_price_history`

Purpose: effective-dated direct and shop prices.

Fields:
- `id uuid primary key default gen_random_uuid()`
- `price_type text not null check (price_type in ('direct','shop'))`
- `unit_price_riyal bigint not null check (unit_price_riyal > 0)`
- `valid_from timestamptz not null`
- `valid_to timestamptz`
- `created_by uuid not null references bakery_user_profiles(user_id)`
- `created_at timestamptz not null default now()`

Rules:
- Initial approved values: direct 40 rials, shop 34 rials.
- Owner controls future price changes.
- Effective periods for the same price type cannot overlap.
- Every sale/delivery stores its own `unit_price_riyal` and `total_riyal` snapshot.
- A price change never updates historic transactions.

### 2.9 `bakery_idempotency_keys`

Purpose: safe retry of writes after network loss.

Fields:
- `id uuid primary key default gen_random_uuid()`
- `actor_id uuid not null references bakery_user_profiles(user_id)`
- `operation_scope text not null`
- `idempotency_key uuid not null`
- `request_hash text not null`
- `result_reference uuid`
- `created_at timestamptz not null default now()`

Constraint:
- Unique `(actor_id,operation_scope,idempotency_key)`.
- Reusing a key with a different request hash must be rejected, not silently treated as the same operation.

### 2.10 `bakery_audit_log`

Purpose: append-only record of sensitive actions.

Fields:
- `id bigint generated always as identity primary key`
- `actor_id uuid references bakery_user_profiles(user_id)`
- `action text not null`
- `entity_type text not null`
- `entity_id uuid`
- `before_data jsonb`
- `after_data jsonb`
- `reason text`
- `created_at timestamptz not null default now()`

Application roles may read only according to owner/seller visibility rules; direct update/delete is denied.

## 3. Transaction boundaries

### Start first shift
1. Lock the open workday row.
2. Verify caller is an active seller.
3. Verify no active shift exists globally.
4. Create active shift.
5. Commit.

### Submit handover
1. Lock outgoing shift.
2. Verify caller owns the active outgoing shift.
3. Verify all three delivered counts are present and non-negative.
4. Create/freeze handover and count rows in submitted state.
5. Do not activate incoming shift.
6. Commit.

### Accept handover
1. Lock handover and both shifts.
2. Verify caller is the active incoming seller and is the intended receiver.
3. Verify received cash and both bread counts are present.
4. Require a discrepancy note for any difference.
5. Store received values and acceptance audit event.
6. Close outgoing shift.
7. Activate incoming shift.
8. Commit all changes atomically.

Any failure rolls back the entire transition. The same idempotency key returns the prior result without duplicating records.

## 4. RLS and Data API requirements

- Enable RLS on every new table in `public`.
- Do not create a shared permissive `FOR ALL` policy.
- Use explicit command-specific policies and server-side transactional functions for state transitions.
- Sellers cannot manage profiles or prices.
- Sellers may create permitted daily movements for their active shift.
- Accepted handovers and ledger rows are not updateable/deletable through normal app roles.
- Owners may review and authorize correction flows, but corrections remain new records.
- Verify table API exposure and explicit grants separately from RLS. New tables are not automatically exposed under the current Supabase Data API rollout rules; exposure must be intentionally configured and verified.

## 5. Index plan (initial, evidence-based)

Create only indexes needed by the initial access patterns:
- `bakery_shifts(workday_id, started_at)`
- partial unique active-shift index on `bakery_shifts`
- unique `bakery_shift_handovers(from_shift_id)`
- unique `bakery_shift_handovers(to_shift_id)`
- `bakery_cash_movements(workday_id, created_at)`
- `bakery_bread_movements(workday_id, bread_period, created_at)`
- `bakery_price_history(price_type, valid_from)`
- unique idempotency composite key
- audit log `(entity_type, entity_id, created_at)`

Do not add speculative indexes to every foreign key automatically. Confirm query plans after representative data exists.

## 6. Required automated database tests

- Concurrent shift-start attempts: exactly one succeeds.
- Second active shift attempt is rejected by database constraint.
- Seller cannot start a shift when deactivated or when role is not seller.
- Handover cannot submit with any missing count.
- Handover submission does not activate incoming shift.
- Incoming seller cannot accept another seller's handover.
- Acceptance closes outgoing and activates incoming in one transaction.
- Failure at any step rolls back all changes.
- Delivered and received counts are preserved independently.
- Discrepancy requires a note and yields a stable variance.
- Repeated idempotency key creates one result only.
- Same key with changed request body is rejected.
- Accepted handover and movement ledger rows cannot be mutated by app roles.
- Price history enforces non-overlapping periods.
- Direct price 40 and shop price 34 are independent and snapshotted.
- All financial amounts are whole rials; all stock counts are whole loaves.
- RLS tests cover owner, active seller, deactivated seller, and unauthenticated caller.

## 7. Open mapping work before any backfill

The legacy JSONB day shape includes:
- production: `loavesM`, `loavesE`
- cash float/count: `float`, `counted`
- expenses: `charges`
- charity: `charity`
- waste: `waste`
- shift summaries: `shifts`
- additional movements: `extras`
- debts/collections: global `ledger`

The exact nested object fields and semantic meaning of every legacy movement still need a field-by-field code/data mapping. No automated backfill should be written until that mapping is reviewed against the current calculator and historical screens.

## 8. Not authorized by this proposal

- This is not a timestamped Supabase migration.
- No table, policy, function, trigger, or index is created by this document.
- No production data is backfilled or transformed.
- No RLS policy is replaced.
- No application code is switched to the new model.
- No deployment or paid Supabase branch is initiated.

## 9. Next gate

Before turning this proposal into a migration:
1. Complete legacy field mapping, including nested `shifts`, `charges`, `waste`, `extras`, and global debt/collection entries.
2. Verify backup freshness and restore procedure for this project.
3. Produce executable tests against a non-production database.
4. Review exact RLS policies and Data API grants.
5. Only then create a migration through the Supabase CLI migration workflow and apply it to a disposable test database first.


## 10. Schema precision addendum from legacy-code review

- Legacy client-generated entry IDs are strings built from `Math.random()` plus a timestamp; they are not UUIDs. Any legacy `source_id` column must therefore be `text`, not `uuid`. New first-class entity IDs can remain UUIDs.
- The legacy `loavesM` and `loavesE` values feed the calculator's revenue calculation directly. The current code does not prove whether these are produced loaves, sold loaves, or the operational count used for revenue. Preserve them as period-specific legacy revenue-basis counts and do not backfill them as production or inventory sale events until the bakery confirms the meaning.
- The current app's morning/evening `shifts` are staff role/payroll slots (dough worker, cook, seller), not the new authenticated seller custody shifts. Keep these in a legacy payroll-period model.
- For handover count rows, the variance can be a stored generated expression: `received_value - delivered_value` (null until received). Add a check so all required item types exist before submission; enforce this in the submission transaction, not only in UI validation.
- Cash and bread movement idempotency should reference a single idempotency record, e.g. `idempotency_record_id uuid not null references bakery_idempotency_keys(id)`, rather than declaring an unrelated unique key on each movement. The idempotency table owns uniqueness of `(actor_id, operation_scope, idempotency_key)` and rejects a reused key with a different request hash.
- Use `source_id text` for optional source-system identifiers, and keep a separate UUID primary key for the new movement record.
- Whole-rial integers are the target for new entries only. Legacy decimal precision exceptions must be retained without rounding.

