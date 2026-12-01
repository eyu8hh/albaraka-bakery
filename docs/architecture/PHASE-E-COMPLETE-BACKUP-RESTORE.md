# Phase E — Complete Backup, Validation & Safe Restore

## Status and scope

This document is an implementation specification only. It does not change the production database, application runtime, authentication configuration, or user data.

The current application export serializes the in-memory application state (settings, days, and ledger). It does not include the separately stored shop, shop-delivery, or shop-payment tables. The current import path restores only that serialized state. Therefore the existing text export is a partial backup and must not be presented as a complete recovery copy.

## Recovery objectives

1. A backup must represent one internally consistent point-in-time snapshot.
2. It must include every user-owned business record required to reconstruct the application.
3. Restore must validate the entire payload before changing anything.
4. A failed restore must leave all production records unchanged.
5. Restore must never silently overwrite newer data or merge incompatible histories.
6. A backup must be portable, versioned, inspectable, and independent of the browser session.
7. Never export access tokens, passwords, API keys, publishable/secret credentials, or service-role keys.

## Data inventory

The backup contract must explicitly account for:

- bakery_app_state: the singleton payload, including settings, days, and ledger; preserve its application-level structure.
- bakery_shops: shop IDs, names, active status, and original timestamps.
- bakery_shop_deliveries: IDs, shop references, quantity, historical unit price, delivery timestamp/date, notes, creator and creation timestamp. Export the generated total for integrity checking, but do not insert it during restore because PostgreSQL computes this generated column from quantity and unit price.
- bakery_shop_payments: IDs, shop references, amount, payment timestamp/date, notes, creator and creation timestamp.
- A schema/format version and export metadata.

The backup must preserve historical unit prices and amounts exactly. It must not infer past prices from current settings or reconstruct money from quantities. Referential integrity between shops and their deliveries/payments must be validated. During restore, omit generated columns from INSERT statements and compare the database-recomputed totals against the backed-up totals before declaring success.

Do not include Supabase Auth credentials, sessions, JWTs, or secrets. User identity UUIDs may be retained as audit references only when the restore target has the corresponding users; otherwise preserve the original UUID as an opaque historical actor reference in a dedicated import/audit representation rather than assigning it to a different user.

## Proposed backup envelope

Use a versioned JSON envelope with fields conceptually equivalent to:

- format: stable product identifier.
- format_version: integer, initially 1.
- created_at: UTC ISO-8601 timestamp.
- source: non-secret project/app identifier.
- snapshot_id: UUID generated for the export.
- data.app_state: the normalized singleton state.
- data.shops: complete array.
- data.deliveries: complete array.
- data.payments: complete array.
- integrity: counts and SHA-256 digest over a deterministic canonical representation of data.

Canonicalization must be deterministic (stable object-key ordering, consistent number/string handling, UTF-8). If the browser cannot reliably compute a digest, the client must not claim the file is cryptographically verified; use server-generated digest or label the check as structural validation only.

## Consistent snapshot export

Do not independently fetch four tables and call the result a consistent snapshot: writes may occur between requests.

Preferred design:
- Add an authenticated, read-only PostgreSQL RPC that reads the singleton and all three related tables inside one database transaction/snapshot and returns a versioned JSON object.
- Keep it SECURITY INVOKER where feasible, with a fixed/empty search_path and fully qualified object references.
- Restrict EXECUTE to authenticated; explicitly revoke default PUBLIC/anon execution.
- Apply the same authorization rule as the application (owner/seller app_metadata claim) inside the function as defense in depth.
- Return only the intended business tables/columns; never expose auth.users, credentials, or internal secrets.
- Paginate only if the payload size requires it, and if pagination is introduced, use a snapshot token so pages cannot mix different database states.

A client-only fallback may exist for offline/local recovery, but it must be labelled LOCAL-DEVICE BACKUP and must never be confused with a complete cloud snapshot.

## Restore workflow

Restore must be a deliberate, high-friction operation:

1. Select a local backup file; parse without mutating current state.
2. Validate format/version, required fields, types, safe numeric ranges, array limits, duplicate IDs, date/timestamp formats, and all foreign-key references.
3. Verify record counts and digest when available.
4. Display a human-readable preview: export time, included record counts, source, and whether the target contains newer or conflicting records.
5. Require an explicit second confirmation that names the target bakery and explains the overwrite/replace behavior.
6. Submit the validated envelope to one atomic server-side restore RPC.
7. The RPC revalidates the payload and authorization, writes all affected tables in one transaction, and records an immutable restore audit event.
8. Verify the post-restore counts and a fresh snapshot digest before reporting success.

Never implement restore as a sequence of independent browser inserts/deletes. A partial failure could otherwise leave a mixed or corrupted dataset.

## Restore modes

Initial release should support RESTORE INTO EMPTY/TEST ENVIRONMENT and REPLACE CURRENT DATASET ONLY AFTER EXPLICIT CONFIRMATION. Do not offer automatic merge until conflict semantics are formally defined and tested.

For replacement:
- Use one transaction.
- Preserve primary IDs and historical timestamps where safe.
- Validate shop references before writing dependent rows.
- Do not delete or overwrite the dataset if validation fails.
- Record who restored, when, source snapshot ID, row counts, and result.
- Make retries safe using snapshot_id and an idempotency record; a repeated request must not duplicate data.

If user/creator UUIDs differ between environments, preserve attribution without falsely assigning historical actions to another account.

## Local-device recovery

The app should additionally support a clearly labelled local export/import path for the current browser's local state and pending unsynced changes. It must:
- distinguish local-only data from cloud-synced data;
- include a local export timestamp and pending-sync indicator;
- warn when cloud and local revisions differ;
- never automatically push a restored local file to the cloud without a preview and explicit confirmation;
- preserve the existing local data until the import has passed validation.

The UI must warn that clearing browser storage, changing browser profiles, or uninstalling a browser may remove local-only data. The user should be encouraged to retain a downloaded copy outside the device.

## Security and operational controls

- No service-role key in frontend code.
- No anonymous restore endpoint.
- RLS remains enabled on all exposed tables.
- Do not weaken RLS to make restore work; use a narrowly scoped authenticated RPC.
- Audit restore attempts without logging full backup payloads or personal financial details.
- Apply payload-size and row-count limits to prevent resource exhaustion.
- Use safe errors that do not reveal SQL internals.
- Keep backups encrypted at rest on the user's chosen storage; if encryption is added, use a reviewed browser-compatible standard and never store the passphrase with the backup.
- A backup is not proven until a restore test succeeds in an isolated environment.

## Required test matrix

### Format and validation
- Valid current-format backup.
- Unsupported future version and malformed JSON.
- Missing sections, wrong types, negative/overflow values, invalid dates.
- Duplicate primary IDs and orphan shop references.
- Tampered digest and incorrect record counts.
- Empty dataset and large-but-allowed dataset.

### Consistency and concurrency
- Concurrent delivery/payment write during export.
- Repeated export with no data changes produces equivalent canonical data.
- Restore attempted while another user is editing.
- Duplicate restore request with the same snapshot ID.
- Network interruption before commit and after commit response is lost.

### Atomicity and safety
- Force a failure in each restore stage and confirm complete rollback.
- Unauthorized user and expired session cannot restore.
- Invalid payload leaves every table unchanged.
- Replacement requires explicit confirmation.
- Restore audit record is created exactly once.
- No secrets or tokens appear in exported JSON or logs.

### Recovery proof
- Restore a backup into a disposable isolated database.
- Compare row counts, IDs, historical prices/amounts, dates, and canonical digest.
- Reopen the app and verify owner and seller views.
- Document the exact tested recovery steps and measured recovery time.

## Release gates

Do not implement or deploy this feature to production until all are true:

- A complete backup contract is implemented and reviewed.
- A disposable isolated test database/environment is available.
- A real backup from the current app has been inspected for local-only data and schema compatibility.
- Automated tests prove atomic rollback, idempotency, authorization, and referential integrity.
- A successful restore drill is recorded.
- A rollback plan exists for both runtime and database changes.
- Existing user data has a verified pre-deployment backup.

Until then, keep the existing export labelled PARTIAL BACKUP and do not promise full disaster recovery.
