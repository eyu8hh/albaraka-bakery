# مخبزة الكوثر — Phase C Legacy Data Mapping

**Status:** Verified field mapping from current `main/index.html` and read-only production JSONB inspection  
**Production rows:** one `bakery_app_state` singleton, two day keys  
**Production write status:** no writes performed  
**Purpose:** establish a safe, loss-aware mapping before any relational backfill.

## 1. Current observed data state

At audit time, the singleton contains:
- Two date-keyed day records: `2026-11-23` and `2026-11-26`.
- Both day records have the same legacy shift shape: morning `M` and evening `E`, each with three roles (`dough`, `cook`, `seller`), for six role-period records per day.
- None of the daily scalar fields inspected (morning loaves, evening loaves, charity count, cash counted) contains a populated value.
- All 12 legacy role-period records have empty `who`, `paid`, and `bread` fields.
- There are zero global debt/collection ledger entries.
- There are zero charge, waste, and extra movement entries across both days.
- Neither day has `closed=true`, `closedAt`, or a `snap` summary.

This indicates the currently stored legacy day structures are empty/test scaffolding at the time of inspection. It does **not** prove there is no other data in browser-local storage or in offline exports/backups. Do not overwrite local devices or user-held backups based on this database-only inspection.

## 2. Top-level payload

| Legacy path | Type | Meaning | Target handling |
|---|---|---|---|
| `settings` | object | global calculator configuration | migrate to settings/pricing/rate configuration only after effective-date and owner authorization rules are defined |
| `days` | object keyed by ISO date | day-level operational records | preserve original date and raw source; map fields individually |
| `ledger` | array | customer debt and repayment history | map each debt/repayment as a distinct receivable movement, retaining original entry ID and date |

## 3. Settings mapping

| Legacy field | Meaning in current code | Target |
|---|---|---|
| `settings.price` | general bread price used by daily sales, waste/charity valuation, debt issue, employee bread valuation and internal consumption | direct price history, but only as a current setting; never use it to re-price old transactions |
| `settings.dough` | dough worker share percentage | effective-dated payroll/rate configuration |
| `settings.cook` | cook share percentage | effective-dated payroll/rate configuration |
| `settings.seller` | seller full-day wage amount | effective-dated payroll/rate configuration |
| `settings.float` | default cash float for a newly initialized day | bakery cash opening-balance configuration |

The current code does not retain a settings version or applied percentage/wage snapshot per legacy day. Therefore historic wage calculations cannot safely be reconstructed from today's settings unless an independent dated record proves which rates applied on that day.

## 4. Day record mapping

| Legacy field | Type/meaning | Target handling |
|---|---|---|
| `loavesM` | morning bread count used directly as the morning revenue basis by the calculator; the code does not distinguish produced from sold quantity | preserve as a legacy morning revenue-basis count; do not call it production or inventory sold until business semantics are independently confirmed |
| `loavesE` | evening bread count used directly as the evening revenue basis by the calculator; the code does not distinguish produced from sold quantity | preserve as a legacy evening revenue-basis count; do not call it production or inventory sold until business semantics are independently confirmed |
| `loaves` | older compatibility field used only if `loavesM` is absent | legacy fallback; preserve source field and do not double count with `loavesM` |
| `charity` | number of loaves given as charity | bread outflow with purpose = charity |
| `float` | cash float carried into the day | opening cash balance snapshot |
| `counted` | physically counted cash at day close | cash reconciliation count, not a cash movement |
| `closed` | legacy day-closed boolean | historical day status only; do not equate to a new seller-shift closure |
| `closedAt` | JavaScript millisecond timestamp | convert to timestamptz only if present and valid |
| `snap` | derived calculator snapshot written by `commit()` | preserve raw snapshot as legacy evidence; do not recompute/overwrite |
| `charges[]` | expense objects | append-only cash outflow records |
| `waste[]` | discarded bread objects | bread outflow with reason |
| `shifts` | morning/evening worker-role assignments | legacy payroll/work-period records, not new seller shift entities |
| `extras[]` | additional owner/house/worker cash and bread events | separate typed cash or bread movements |

### 4.1 Charge objects

Current code creates:
- `id`: client-generated entry ID (the current `uid()` helper generates a non-UUID string from `Math.random()` and the current timestamp)
- `label`: expense description
- `amt`: expense amount in rials

Target:
- preserve `id` as a text legacy source ID; do not cast it to UUID because the current client ID generator produces non-UUID strings;
- create cash outflow with reason/description;
- retain exact source amount and precision;
- do not assume a missing actor can be recovered from the object.

### 4.2 Waste objects

Current code creates:
- `id`
- `n`: number of loaves
- `reason`: one of `burnt`, `dropped`, `left`

Target:
- bread outflow, period assigned only if source data or a trustworthy event timestamp supports it;
- preserve the original reason code;
- do not infer a period from current UI selection or the day date.

### 4.3 Legacy shifts object

Shape:
- `shifts.M.dough`, `shifts.M.cook`, `shifts.M.seller`
- `shifts.E.dough`, `shifts.E.cook`, `shifts.E.seller`

Each role record contains:
- `who`: free-text person label
- `paid`: cash amount paid/recorded for that role-period
- `bread`: number of loaves taken by that worker

Important semantic rules from the existing calculator:
- A worker labelled `أنا` is treated as the owner, and the calculator excludes that role record from normal employee due/cash/bread calculations.
- The dough and cook due amounts are calculated as a percentage of the corresponding morning/evening revenue-basis bread count multiplied by the configured general bread price; the underlying count is not explicitly distinguished as production versus sold units.
- Seller due is half the configured daily seller wage for each period when the day is considered started.
- The worker bread field is valued at the general configured bread price.
- The code carries worker names forward from the previous day as a convenience; this does not prove that the person actually worked the next day.

**Critical distinction:** legacy `M` and `E` are payroll/role periods for three staff roles. They are not the same entity as the new operational seller shift. Do not automatically convert `shifts.M.seller` and `shifts.E.seller` into two authenticated seller handover shifts. The new model requires a separate active seller identity and an explicit custody handover.

Free-text `who` labels must not be matched to Auth users by guesswork. Map only with a verified owner-approved identity crosswalk. Unmatched labels remain legacy text.

### 4.4 Extras objects

The current code creates the following discriminated types:

| `kind` | Fields | Financial/stock meaning | Target |
|---|---|---|---|
| `owner_cash` | `amount`, `direction` (`add`/`take`) | owner adds to or withdraws from cashbox | cash in/out movement with owner context |
| `owner_bread` | `loaves` | bread taken by owner | bread outflow |
| `house_cash` | `amount` | cash taken by household | cash outflow |
| `house_bread` | `loaves` | bread taken by household | bread outflow |
| `worker_internal` | `loaves`, optional `name` | worker bread consumed inside bakery | bread outflow with internal-consumption purpose |

All extras also include:
- `id`
- `at`: ISO timestamp generated by the browser at entry time

Preserve `at` when valid. A missing `at` must not be synthesized from an unrelated day-close timestamp.

### 4.5 Global debt and repayment ledger

Current code creates:
- debt: `{id,date,name,type:'debt',loaves,amt}`
- repayment: `{id,date,name,type:'pay',amt}`

Target:
- debt creates a customer receivable and a bread issue event;
- repayment reduces the receivable and creates a cash receipt;
- retain the original customer name exactly as legacy text;
- retain `loaves` and `amt` independently;
- do not infer historic applied unit price by dividing amount by quantity;
- preserve original ID and business date;
- do not merge multiple customer name spellings automatically.

The debt amount is stored when the debt is created, while its loaves count is stored separately. This amount is stronger historical evidence than recalculating the debt from the current general bread price.

## 5. Derived snapshot mapping

The current `commit()` function calculates and stores:
- `n`, `rev`, `net`, `diff`, `ch`, `debt`, `repay`
- `p`: per-person due/paid summary
- `closed`

Snapshots are calculator-derived summaries, not the original transaction ledger. Preserve them as evidence if encountered. A day without a snapshot must not be treated as if a snapshot existed. Current database day rows have no snapshot.

## 6. Precision and historical price rules

- Legacy values are stored in JSONB and the browser calculator uses JavaScript `Number`/floating-point parsing.
- Inputs include decimal-capable fields. Do not silently round historic amounts into bigint rials.
- Before migration, inspect actual numeric values for fractional-rial amounts using aggregate counts only; isolate any such rows for explicit review.
- New financial operations should use whole-rial integers as agreed, but historic non-integer values (if any) must be preserved in a legacy decimal field or exception table until resolved.
- Direct price and shop price must be separate. The current shop-delivery code uses the shared `settings.price`; it does not yet apply the separately approved shop price of 34 rials.
- Daily direct revenue and waste/charity/employee-bread valuation are recalculated from the current `settings.price`. This is not a reliable historic price snapshot.
- Debt entries store their amount at creation, but no separate applied unit-price field.
- Existing shop delivery rows have `unit_price_riyal` and generated total, but current shop tables were empty at audit time.

## 7. Proposed mapping sequence

1. Take a fresh verified backup/export and record its checksum and recovery point.
2. Keep the original `bakery_app_state` row unchanged.
3. Create a read-only extraction view or controlled export that includes source paths and source IDs.
4. Run a validation report: counts, duplicate IDs, malformed dates, invalid enum values, missing fields, fractional rials, negative values, and orphaned records.
5. Create relational rows with `source_system='legacy_jsonb'`, `source_path`, and `source_id`.
6. Preserve source values in a JSONB legacy-evidence column for each imported row until reconciliation and retention policy approve removal.
7. Compare day totals and customer balances using the legacy calculator semantics, not a rewritten approximation.
8. Mark records as `verified`, `legacy_unverified`, or `needs_review`; do not silently promote ambiguous values.
9. Enable new UI writes only after all reconciliation checks pass and rollback is tested.

## 8. Data currently eligible for automatic structural backfill

At audit time, the two day records have no populated daily scalar fields, no populated worker role records, no charge/waste/extra rows, no global debt entries, no snapshots, and neither day is closed.

Therefore there is currently no populated legacy financial transaction in these inspected categories to backfill. The date-keyed day shells and their empty role structures may be retained as legacy day metadata, but must not create fabricated cash, sales, stock, wage, or shift records.

This is a point-in-time database observation only. It does not inspect browser-local `localStorage`, manually exported backup text, or any unconnected device.

## 9. Mapping blockers before a real migration

- Verify whether any operational data exists in browser-local storage or external backup exports.
- Decide how historical staff names are linked to the new seller account registry, using an owner-confirmed crosswalk.
- Decide whether the historical global debt ledger will remain a legacy receivable module or be normalized into customer/receivable tables.
- Confirm exact whole-rial policy and exception handling for legacy fractional values.
- Confirm the historic source for direct/shop prices and payroll rates; current settings cannot reconstruct past effective values.
- Confirm backup/restore evidence and run migration tests against a non-production database.

## 10. Not done

- No legacy data was changed, normalized, deleted, or backfilled.
- No production SQL DDL or DML was executed.
- No localStorage or device backup was read.
- No user identity was guessed or linked.
- No new shift or handover record was fabricated.


## 11. Numeric precision scan — current snapshot only

A recursive, read-only scan of all JSONB leaves in the current singleton returned:
- 7 JSON numeric leaves;
- 0 fractional JSON numeric leaves;
- 0 non-empty numeric-string leaves;
- 0 fractional numeric-string leaves.

This is only a statement about the current database snapshot, whose daily operating fields and movement arrays are empty. It does not prove that browser-local data, exported backups, or future records have whole-rial precision. Keep the legacy decimal exception path in the migration design.
