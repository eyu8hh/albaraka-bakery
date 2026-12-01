# مخبزة الكوثر — Operational Readiness Audit

**Date:** 2026-12-01  
**Branch reviewed:** `main` after PR #37  
**Review type:** Read-only application, workflow, PWA, CI, and database-contract review  
**Production mutations:** None  
**Decision:** **Conditional / not yet certified for unrestricted daily production use**

## 1. Confirmed release status

- The three cancelled-bread reasons are now explicit native radio options in the daily screen:
  - `burnt` — محروق
  - `dropped` — سقط عند الطهي
  - `left` — بقي عند الإغلاق
- The selected reason is reset after recording a waste entry and when switching operating dates.
- The options have a responsive three-column layout, switching to a single column on narrow screens.
- PR #37 was merged to `main`.
- Source-contract tests and disposable PostgreSQL 17 contract tests passed.
- GitHub Pages deployment completed successfully.

## 2. Critical operational and authorization findings

### C1 — Owner and seller do not have distinct data permissions

The five navigation tabs are rendered for both roles. `setTab()` does not enforce a role allow-list. The seller can reach settings, history, debts, and shops, not only the daily operating screen.

The settings inputs are active for both roles and write directly into the shared state. This includes direct/shop prices, worker percentages, seller wage, and the default cash float.

The shop UI exposes add/edit/activate/deactivate operations for shops and insert/update/delete operations for delivery and payment records. These handlers do not enforce owner-only access.

The only clearly owner-gated frontend section is worker administration (`workerAdmin.hidden = role !== 'owner'`), and its Edge Function also checks the trusted owner claim. That does not protect the other data operations.

**Impact:** a seller can change configuration and modify or remove financial history through the normal UI. Hiding a control alone would not be sufficient; the database must enforce the final authorization contract.

### C2 — Production RLS grants both roles the same broad table operations

The latest verified production inventory has one permissive `FOR ALL` policy per bakery table for authenticated users whose trusted `app_metadata.bakery_role` is either `owner` or `seller`.

This means both roles currently have the same SELECT/INSERT/UPDATE/DELETE capability on:
- `bakery_app_state`
- `bakery_shops`
- `bakery_shop_deliveries`
- `bakery_shop_payments`

The disposable PostgreSQL contract fixture intentionally mirrors this current behavior. It proves the present policy contract; it does not prove least-privilege separation.

**Impact:** client-side restrictions cannot protect prices, historical transactions, shared JSON state, or handover fields from a seller who can call the Data API/RPC directly.

### C3 — History deletion is destructive and includes debt records

The history delete handler removes the selected date from `S.days` and also filters every ledger entry for that date out of `S.ledger`. It then saves the new shared state.

There is no archive, soft-delete, reversal record, or owner-role check in this handler.

**Impact:** deleting one day also deletes that day's debt/repayment movements from the active dataset. This is not an appropriate correction mechanism for a daily financial ledger.

### C4 — Handover acceptance is stored in client-controlled JSON state

The handover request and acceptance fields (`status`, `confirmed`, `confirmedBy`, timestamps, cash, and bread) are stored inside the shared JSONB payload. The browser sets these values and sends the full payload through `save_bakery_app_state`.

The current RPC permits both owner and seller roles and accepts the supplied payload. It does not independently verify that the authenticated user is the intended recipient or that an accepted handover is immutable.

**Impact:** the UI's recipient-login confirmation is a workflow convenience, not a database-enforced proof of acceptance. A seller with direct API access can alter the JSON payload. Do not treat the current field as tamper-proof audit evidence.

### C5 — Posted shop transactions can be edited or deleted

The shop history currently exposes edit/delete controls for deliveries and payments. The existing schema does not provide an append-only correction ledger.

**Impact:** historical shop balances can be rewritten without preserving the original transaction and reason for correction.

## 3. High-priority reliability findings

### H1 — Sign-out can race an in-flight cloud save

`flush()` returns immediately when `cloud.flushing` is already true. `signOutNow()` awaits `flush()` and then proceeds to sign out, without verifying that `cloud.syncedRevision === cloud.revision`.

**Impact:** if sign-out occurs while another cloud save is already running, the sign-out path can proceed without waiting for that save to finish. The local browser copy may remain, but the latest edits may not yet be shared with other devices.

### H2 — The current full export is not a full restore solution

The export now includes app state, shops, deliveries, and payments. It reads these datasets through separate requests, not a single database snapshot. The current import path only restores the legacy app-state shape; it does not restore all four datasets from the full export.

**Impact:** the downloaded export is useful as an external data copy, but complete recovery has not been demonstrated. It must not be described as a verified restorable backup.

### H3 — Whole-number validation is incomplete for operational quantities

The shared `num()` parser accepts decimal numbers. Several bread quantity fields (daily production, waste, bread debt, and worker bread) rely on this parser without a consistent positive/non-negative integer validation contract.

**Impact:** fractional bread quantities can enter the operating state and distort totals. This needs a field-by-field validation pass that preserves legitimate zero values and historical records.

### H4 — Non-price settings lack consistent range validation

The settings persistence handler validates the two bread prices as positive whole rials. Other numeric settings are parsed and saved without equivalent domain bounds.

**Impact:** invalid percentages, negative wages, or inappropriate cash-float values can be stored and affect calculations. Define and enforce each setting's valid range before changing existing values.

### H5 — Offline edits remain device-local until cloud synchronization succeeds

The app writes the working state to local storage and reports when cloud synchronization fails. The app shell is cached for offline navigation, but offline local storage is not a substitute for a verified cloud backup or cross-device sync.

**Impact:** after a device/browser data loss, edits that never reached the cloud may be unrecoverable. Users must check the sync indicator before closing the browser or switching devices.

## 4. What passed and what was not tested

| Area | Evidence | Result |
|---|---|---|
| Cancelled-bread reasons | PR #37 source contract | Pass |
| JavaScript syntax | Inline script parse contract | Pass |
| Pricing snapshots | Source-contract tests | Pass |
| Shop input validation | Source-contract tests | Pass for UI paths |
| Shared-state optimistic save | Disposable PostgreSQL fixture | Pass for current contract |
| Current RLS behavior | Disposable PostgreSQL fixture | Pass for current broad two-role policy |
| PWA manifest and shell cache | Static source contracts | Pass |
| GitHub Pages deployment | Workflow run after PR #37 | Success |
| Real mobile visual review | No device/browser session | Not tested |
| End-to-end login and role workflows | No isolated Supabase Auth/API environment | Not tested |
| Concurrent real-user operations | No production-like integration test | Not tested |
| Full export/restore drill | Full restore not implemented | Not tested / unavailable |
| Least-privilege RLS | Current production policies are broad | Not passed |
| Offline recovery after device loss | No restore drill | Not tested |

Static source tests and disposable PostgreSQL tests are valuable regression checks, but they are not browser E2E tests, Supabase Auth integration tests, or proof of production safety.

## 5. Recommended launch posture for tomorrow

**Do not treat the current build as fully hardened for unrestricted multi-user financial operation.** The main blockers are role separation, destructive history deletion, mutable handover evidence, editable/deletable posted shop transactions, and the incomplete restore path.

If the bakery must begin a controlled pilot before these blockers are fixed:
1. Keep the owner account under the owner's control; do not share its credentials.
2. Only allow a fully trusted seller account to operate, understanding that current database permissions are broad.
3. Do not use history deletion to correct mistakes. Preserve the original figures externally and contact the owner before any correction.
4. Reconcile the physical cash and bread counts with the app at every shift change and day close.
5. Confirm the sync indicator says the shared state is saved before leaving the device.
6. Download and securely store the data export at the end of each day, but remember it cannot yet be fully restored by the app.
7. Do not change prices, worker rates, or settings during operating hours unless the owner has explicitly approved the change.
8. Keep a separate written record of any correction to a shop delivery/payment until an append-only correction workflow exists.

This is a risk-reduction procedure for a limited pilot, not a substitute for the missing technical controls.

## 6. Safe implementation sequence

1. Add role-aware UI behavior for owner and seller, but do not rely on it as the security boundary.
2. Build a least-privilege RLS/API contract in the disposable PostgreSQL fixture and add tests for every role × table × command.
3. Replace day deletion with owner-authorized archival/correction that preserves the ledger.
4. Move handover request/acceptance into transactional database operations that verify the authenticated recipient and make accepted records immutable.
5. Replace shop transaction edit/delete with linked reversal/correction entries and audit metadata.
6. Fix sign-out synchronization so it waits for the active save and refuses to sign out while unsynchronized edits remain.
7. Add strict integer/range validation to each quantity and setting, with regression tests.
8. Complete a versioned, consistent full backup/restore workflow and perform a restore drill in a verified free isolated environment.
9. Run browser-based mobile tests for owner and seller flows, network interruption, refresh, and two-device synchronization.
10. Only then reassess production readiness and deploy the security/data changes additively.

## 7. Production safety boundary

No production Supabase schema, RLS policy, Auth setting, account, or business row was changed during this audit. No paid resource or Supabase development branch was created. Do not apply database hardening directly to production until a free isolated test environment and a verified complete recovery path are available.
