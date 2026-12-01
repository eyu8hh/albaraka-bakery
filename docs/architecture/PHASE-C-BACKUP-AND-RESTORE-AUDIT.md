# Phase C — Backup and Restore Audit

**Repository:** `eyu8hh/albaraka-bakery`  
**Audited branch:** `main`  
**Audited file:** `index.html`  
**Audit type:** Read-only source inspection of the current implementation; no production data or database behavior changed.

## 1. Executive result

The current application has a **full-dataset JSON export for the four current business data groups**, but it is not yet a verified point-in-time backup and there is no full-dataset restore workflow.

The export collects the singleton app state (settings, daily records, and debt/repayment ledger), shop master records, shop deliveries, and shop payments. It does so through separate client requests rather than one database snapshot/transaction. The UI now warns that the datasets may represent slightly different moments if records change during export, and that complete restore is not yet supported.

The legacy import remains limited to the old app-state shape. A downloaded full export therefore cannot currently be imported back into the application as a complete restore.

## 2. Verified implementation facts

### 2.1 Local state

- The main browser key is `bakery_v1`.
- The merge-base key is `bakery_v1_cloud_base`.
- The initial state shape is `{ settings, days, ledger }`.
- `load()` reads and normalizes the main local-storage value.
- `save()` writes `S` to the main local-storage key and schedules cloud synchronization when the authenticated cloud session is active.
- The cloud state is stored in the singleton `bakery_app_state.payload` row through the `save_bakery_app_state` RPC.
- The cloud merge base is written to local storage separately.

### 2.2 Separate shop data

The browser keeps `cloud.shops`, `cloud.deliveries`, and `cloud.payments` as separate in-memory collections. They are read from:

- `bakery_shops`
- `bakery_shop_deliveries`
- `bakery_shop_payments`

The current export explicitly fetches all three relational datasets in addition to the `bakery_app_state.payload` singleton.

### 2.3 Export behavior

The “تنزيل تصدير البيانات” action:
1. Requires an authenticated cloud session.
2. Calls `flush()` and refuses to continue if the app-state revision is not synchronized.
3. Reads the singleton app-state row and pages through all rows from the three shop tables using separate Supabase client requests.
4. Creates a JSON envelope with `format: kawthar-bakery-backup`, `schemaVersion: 2`, `exportedAt`, a human-readable project label, `appState`, `appStateUpdatedAt`, `shops`, `deliveries`, and `payments`.
5. Downloads the JSON file and reports dataset counts.

Important limitations:
- The four data groups are read by separate requests (some in parallel), not from one shared PostgreSQL snapshot. Concurrent edits may therefore produce a cross-dataset point-in-time mismatch.
- Delivery export selects the source columns but does not include generated `total_riyal`; the database derives it from quantity × historical unit price.
- The envelope has a format label, schema version, timestamp, project label, and app-state update timestamp, but no manifest, per-dataset counts stored in the file, canonical checksum, or signature.
- The local cloud merge base is not exported.
- The current full export is not accepted by the legacy import handler; full-dataset restore is not implemented.
- No claim is made that a downloaded file has been restored successfully.

The export is broader than the old partial text backup, but it must not be described as a proven disaster-recovery backup.

### 2.4 Restore behavior

The “استيراد نسخة تشغيل قديمة” action requires a second click within the confirmation window, then:

1. Parses the text as JSON.
2. Performs only shallow shape checks: object-like value, a truthy `days` property, and an array `ledger` property.
3. Replaces the in-memory `S` object with settings merged over defaults plus the supplied `days` and `ledger`.
4. Marks settings, each day, and each ledger date dirty.
5. Calls the normal save path, which writes local storage and schedules cloud synchronization when connected.
6. Refreshes the visible UI.

This is a replacement of the main application state, not a merge/restore workflow with a preview. It does not restore the three shop tables, and it does not restore the prior merge-base value as a coordinated snapshot. The shallow validation does not establish that nested records, dates, numeric values, identifiers, or business invariants are valid.

The source does not demonstrate a transactional restore across the singleton payload and the three shop tables, nor a built-in rollback to a pre-restore snapshot.

## 3. Coverage matrix

| Data group | Current text export | Current text restore |
|---|---:|---:|
| General settings | Included in full JSON export | Legacy state import only |
| Daily records in `days` | Included in full JSON export | Legacy state import only |
| Debt and repayment `ledger` | Included in full JSON export | Legacy state import only |
| Shop master records | Included in full JSON export | Not restored |
| Shop deliveries | Included in full JSON export | Not restored |
| Shop payments | Included in full JSON export | Not restored |
| Browser cloud merge base | Excluded | Not restored as a coordinated snapshot |
| Generated delivery total | Excluded (database-generated from quantity × unit price) | Recomputed by database on future writes |
| Authentication users, credentials, tokens | Excluded | Not restored |
| Database schema, RLS, functions, migrations | Excluded | Not restored |

Authentication secrets and database credentials must remain outside application data backups. Schema and migration recovery require a separate controlled infrastructure process.

## 4. Risks and limits

1. **False sense of recovery readiness:** the JSON export includes all current business data groups, but the application cannot restore the full export yet.
2. **Cross-store inconsistency:** the app-state payload and relational shop records can represent different points in time because they are read through separate requests.
3. **Untrusted input:** pasted JSON is accepted after shallow validation. Deep validation and strict allow-listed normalization are missing.
4. **No integrity check:** the export has no canonical checksum; truncation or accidental edits may not be detected by a full restore validator because that validator does not yet exist.
5. **No restore preview:** users cannot inspect counts, date ranges, schema compatibility, or destructive differences before confirmation.
6. **No restore transaction:** there is no demonstrated all-or-nothing restore across all data groups.
7. **No proven recovery point:** the source code cannot establish that a recent export exists, is stored safely, or has ever been restored successfully.
8. **Browser-local limitations:** local storage is device/browser scoped and can be cleared or unavailable; it is not an independent disaster-recovery copy.
9. **No backup retention policy:** the current feature does not manage rotation, retention, or off-device verification.
10. **No full restore:** a complete export cannot currently be re-imported through the application.

This audit concerns the current checked-in source. It does not prove what backup copies an operator may have manually stored elsewhere.

## 5. Target backup format

Introduce a versioned, explicit export envelope. A future format should include:

- `format`: stable product identifier;
- `format_version`: backup envelope version;
- `schema_version`: application data schema version;
- `exported_at`: ISO-8601 timestamp with timezone;
- `scope`: bakery/project identity using a non-secret stable identifier;
- `manifest`: included datasets, record counts, date ranges, and per-dataset hashes;
- `datasets.app_state`: settings, daily records, and debt ledger;
- `datasets.shops`: shop records;
- `datasets.shop_deliveries`: delivery records including historical unit-price snapshots;
- `datasets.shop_payments`: payment records;
- optional metadata describing legacy source IDs and migration provenance.

Do not include passwords, access tokens, service-role keys, private API keys, or other authentication secrets.

Use canonical serialization before hashing. A checksum detects accidental corruption; it is not a substitute for authenticated encryption or a digital signature. If exports contain commercially sensitive information, encrypt them before external storage. Encryption keys must be managed outside the exported file and must never be hard-coded in the public client.

## 6. Safe restore design

A production restore workflow should be implemented only after a tested non-production environment exists.

1. **Import without mutation:** parse the file into a separate temporary object.
2. **Format gate:** require a recognized format and supported format/schema versions.
3. **Deep validation:** validate every dataset, field type, identifier, date, integer monetary amount, foreign-key relationship, and business invariant. Reject unknown or malformed structures rather than silently coercing them.
4. **Integrity validation:** recompute canonical hashes and compare them with the manifest.
5. **Preview:** show dataset counts, date range, target bakery, additions/updates/conflicts, and any records that would be replaced.
6. **Explicit confirmation:** state exactly which records will change and require a deliberate confirmation.
7. **Pre-restore checkpoint:** create and verify a fresh snapshot of the current target data.
8. **Transactional apply:** apply the full restore in a database transaction or a staged import-and-swap design with equivalent all-or-nothing guarantees. Never perform a sequence of independent client writes and call it atomic.
9. **Idempotency:** assign an import operation ID and prevent accidental duplicate application.
10. **Audit trail:** record actor, timestamp, source backup hash, target, counts, result, and failure reason without logging secrets or full sensitive payloads.
11. **Post-restore reconciliation:** verify row counts, totals, referential integrity, historical prices, and application-level invariants.
12. **Rollback:** if any validation or apply step fails, preserve the original live state and provide a tested rollback path.
13. **Recovery evidence:** periodically restore a copy into an isolated environment and record the result and recovery duration.

## 7. Backup operating policy

Recommended baseline:

- Keep the database provider's supported automated backup/PITR capability where available and within the chosen plan; verify actual retention and restore entitlement in the dashboard before relying on it.
- Maintain encrypted logical exports outside the production project.
- Keep at least one independent copy separate from the operator's primary phone and browser.
- Use a documented retention schedule and immutable dated filenames.
- Verify each export immediately after creation and periodically perform isolated restore drills.
- Record the last successful backup verification and last successful restore drill.
- Never treat a successful export action as proof of a successful restore.

No claim is made here that automated backups or point-in-time recovery are currently enabled for this project. That must be checked in the provider dashboard and validated with an actual recovery test.

## 8. Release gates

Do not replace the current backup feature or run a production restore until all of the following are true:

- A non-production database environment is available without an unapproved cost.
- The export includes all required application and shop datasets.
- Format/version validation and integrity verification pass.
- Restore preview accurately reports the planned changes.
- A restore transaction is proven to roll back after an injected failure.
- RLS and authorization are tested for each permitted operator role.
- Idempotent repeated import does not duplicate records.
- Historical shop delivery prices and payment history remain unchanged.
- A full isolated restore drill succeeds and is reconciled against the source.
- A documented rollback and operator procedure are approved.

## 9. Scope and non-actions

This was a source-code and project-status audit only.

- No production SQL, schema, rows, authentication settings, or Edge Functions were changed.
- No browser runtime code was changed.
- No production backup was created, downloaded, or restored.
- No backup retention or PITR setting was changed.
- No paid resource or Supabase development branch was created.
- No claim of a successful recovery test is made.

## 10. Next phase

Proceed with a staged migration plan from browser local storage and the singleton JSONB payload toward normalized relational records. Preserve legacy identifiers and historical values, run read-only/shadow comparisons before cutover, and keep rollback possible until reconciliation and role-based tests pass.
