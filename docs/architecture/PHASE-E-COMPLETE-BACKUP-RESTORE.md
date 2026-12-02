# Phase E — Complete Backup, Validation & Safe Restore

## Status — implemented

The production backup and restore path was implemented on 2026-12-02.

- Production migrations: `20261202152221_safe_full_backup_restore` and the follow-up `20261202152902_tighten_backup_rpc_surface` (public wrappers are SECURITY INVOKER; private owner-checked implementations remain SECURITY DEFINER).
- Cloud export: `public.export_bakery_backup()`.
- Full restore: `public.restore_bakery_backup(jsonb)`.
- Owner-only retrieval of the pre-restore checkpoint: `public.get_bakery_restore_checkpoint(uuid)`.
- Frontend: owner-only file preview, same-project validation, explicit replacement confirmation, restore, and checkpoint download.
- PWA shell cache: v24.
- CI: source-contract tests and isolated PostgreSQL 17 backup/restore contracts pass.
- Production check: the migration is recorded, all restore write-gate triggers and RPC grants were inspected, and a live owner-authorized cloud export returned a valid SHA-256 envelope.

**No destructive restore was run against production data during deployment.** Restore behavior was exercised against the disposable PostgreSQL 17 fixture. The first real production restore should only be performed deliberately by the owner after downloading and retaining a current backup file.

## Data scope

A cloud backup contains one consistent snapshot of:

- `bakery_app_state`: the complete JSONB operating state, including settings, days, and ledger.
- `bakery_shops`: shop identifiers, names, active state, and timestamps.
- `bakery_shop_deliveries`: original and corrected deliveries, historical unit prices, payment methods, generated totals, creator IDs, timestamps, and revision links.
- `bakery_shop_payments`: payment amounts, shop references, dates, notes, creator IDs, and timestamps.

It does not include Auth credentials, passwords, sessions, JWTs, API keys, or service-role secrets. The backup is restricted to the exact source Supabase project reference `svbrddhkhoqwztwxlbhj`; it is not a cross-project migration format.

## Backup envelope and consistency

The server emits a JSON envelope with:

- `format: kawthar-bakery-backup`
- `version: 1`
- `scope: same-project`
- `source_project_ref`
- `created_at`
- `data.app_state`, `data.shops`, `data.deliveries`, and `data.payments`
- `integrity.algorithm: sha256`, the digest, and row counts

The export is a single PostgreSQL RPC using one transaction snapshot; it no longer performs separate browser reads that could capture different moments. The digest is calculated by PostgreSQL over the canonical JSONB data representation. The current limit is 20 MB, with row caps of 5,000 shops and 100,000 deliveries/payments.

The browser performs a preliminary format and count preview. The server independently validates project identity, version, structure, counts, digest, duplicate IDs, delivery totals, foreign keys, and table constraints before changing data.

## Safe restore and concurrency

Restore is restricted to an authenticated owner. It requires a selected same-project file and a second explicit confirmation explaining that the current dataset will be replaced.

The server then:

1. Acquires an exclusive lock on the private restore-gate row. Ordinary writes to app state, shops, deliveries, and payments acquire a shared lock through row/statement triggers; they wait until restore commits or rolls back.
2. Creates a complete server-side checkpoint of the live dataset before changing it.
3. Replaces the four datasets in one PostgreSQL transaction.
4. Rebuilds delivery revision chains parent-first, preserving historical creator UUIDs and generated totals.
5. Writes a private audit event containing actor, timestamp, digest, checkpoint ID, and counts.
6. Returns success only if the entire transaction commits. Any validation, foreign-key, trigger, or insertion failure rolls the transaction back.

The checkpoint is retained in the non-exposed `private` schema. After restore, the owner can download the checkpoint using the dedicated UI control. This file can be selected again to restore the previous dataset. Checkpoint retrieval is restricted to the owner who performed that restore.

Do not close the app on other devices while restoring. Before starting, the current device must be online, all shared-state revisions must be synchronized, and the local shop-operation queue must be empty.

## Offline deletion protection

Owner deletion markers are persisted locally before a financial record is removed. The merge and flush paths apply those markers even when the device has no prior cloud merge base, so stale server copies are not re-added during offline reconciliation. Markers remain until a fresh server read confirms that the deleted records are absent.

This protects queued offline deletions on the same browser/device until cloud confirmation. Keep the device storage intact and reconnect it so queued deletions can synchronize; clearing browser storage before synchronization discards local-only pending work.

## Operational use

- Download a fresh cloud backup at least every 72 hours and keep a copy outside the phone.
- Do not treat a successful file download as proof that a restore has been tested against production.
- Do not use a backup from another Supabase project.
- Do not restore while other devices are actively editing.
- Keep the pre-restore checkpoint file after every restore until the resulting data has been checked.

## Verification record

The disposable PostgreSQL 17 contract suite covers:

- Full export shape, source-project binding, digest, and row counts.
- Rejection of cross-project and checksum-tampered files.
- Rollback after an invalid foreign-key reference.
- Restore of delivery revision chains, including historical actors.
- Pre-restore checkpoint creation and owner retrieval.
- Owner-only authorization; seller and anonymous denial.
- Atomic replacement and restoration of the complete dataset.

The live production verification checked the migration history entry, backup RPC execution under an owner claim, SHA-256 metadata, all eight restore-gate triggers, fixed search paths, and function grants. A destructive production restore was intentionally not part of deployment verification.
