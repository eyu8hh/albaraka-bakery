# مخبزة الكوثر — Phase C Test Environment & Security Status

**Checked:** 2026-12-01  
**Scope:** Read-only production verification and isolated-test readiness  
**Production changes:** None

## 1. Current execution environment

Verified in the active execution container:

| Tool | Result |
|---|---|
| Node.js | v22.16.0 |
| npm | 10.9.2 |
| Git | 2.47.3 |
| PostgreSQL client (`psql`) | Not installed |
| PostgreSQL server / `pg_ctl` | Not installed |
| Docker / Podman | Not installed |
| Supabase CLI | Not installed |

The repository's GitHub Actions workflow does run disposable PostgreSQL 17 contract tests. Those tests use a reconstructed fixture and do not connect to production. They are useful regression tests, but they do not replace a full Supabase Auth/API integration environment or prove a production migration is safe.

## 2. Live Supabase project status

Read-only connector access is now working for the linked **Al Baraka Bakery** project.

- Project ref: `svbrddhkhoqwztwxlbhj`
- Project status: `ACTIVE_HEALTHY`
- PostgreSQL: 17.12
- Region: `eu-central-1`
- Public bakery tables: four; RLS is enabled on all four.
- Development branches: none currently exist.
- Migration history: three migrations are recorded:
  - `20261123101426_bakery_shared_data_and_shops`
  - `20261123101434_secure_bakery_trigger_search_path`
  - `20261123102809_bakery_optimistic_shared_save`

The Supabase development-branch creation action can incur charges. No branch was created and no cost quote was requested. Because this project is to remain free-only, do not create a branch unless a verified quote is exactly $0 or the user explicitly approves the exact charge.

## 3. Current RLS and function findings

A fresh read-only query of `pg_policies` confirms:

- RLS is enabled on `bakery_app_state`, `bakery_shops`, `bakery_shop_deliveries`, and `bakery_shop_payments`.
- Each table currently has one permissive `FOR ALL` policy for `authenticated`.
- The policy allows both trusted `app_metadata.bakery_role = owner` and `seller`.
- Both roles therefore currently have the same table-level SELECT/INSERT/UPDATE/DELETE access.

Positive finding: authorization uses the trusted `app_metadata` JWT claim, not user-editable `user_metadata`.

Important limitation: the broad shared-state policy does not enforce the intended owner-only controls for account management or sensitive configuration. It also does not provide append-only financial history for shop delivery/payment rows. Tightening these policies before the application has matching RPCs and UI behavior could break normal operations, so no policy was changed.

Verified public functions:
- `bakery_touch_updated_at()`: SECURITY INVOKER, empty search_path.
- `save_bakery_app_state(jsonb, timestamptz)`: SECURITY INVOKER, empty search_path; checks owner/seller app_metadata and uses optimistic timestamp matching.

No SECURITY DEFINER public function was found in the read-only function inventory.

## 4. Current Supabase advisors

### Security

One warning is currently reported:

- `auth_leaked_password_protection`: Leaked Password Protection Disabled.

Enable this through the Supabase Auth password/security settings after reviewing its effect on the existing users and password policy. This audit did not change Auth settings or user credentials.

### Performance

Two indexes were reported unused at the observation time:
- `bakery_deliveries_shop_date_idx`
- `bakery_shop_payments_shop_date_idx`

Do not drop them based on a low-traffic snapshot. Reassess after representative usage and query-plan measurements.

## 5. Backup and restore readiness

The current in-app text backup remains partial: it exports the legacy app-state JSON (settings, daily records, and ledger) but not the separate shop, delivery, or payment tables. The restore path does not reconstruct those relational records.

No production backup was created, downloaded, or restored during this check. Automated backup/PITR entitlement and retention were not verified. A backup is not proven until it has been restored and reconciled in an isolated environment.

## 6. Safe next actions

1. Keep all production RLS, Auth, schema, and data unchanged until a verified free isolated environment is available.
2. Continue maintaining the disposable PostgreSQL 17 CI fixture and expand it with role/command-specific RLS contract tests.
3. Design a least-privilege authorization matrix before implementation:
   - owner-only: user/account administration and sensitive configuration;
   - owner and seller: operational read/write actions that are genuinely shared;
   - financial corrections: dedicated transactional, auditable operations rather than arbitrary UPDATE/DELETE;
   - no anonymous access.
4. Preserve the singleton JSONB state until a field-by-field migration and reconciliation plan is tested.
5. Complete a versioned backup covering app state, shops, deliveries, and payments before any schema or RLS rollout.
6. Check branch cost only if the user provides/approves the relevant organization context; create no paid resource.
7. Enable leaked-password protection as a separately reviewed Auth setting, not as part of an untested database migration.

## 7. Explicit non-actions

- No production SQL or schema change.
- No production row mutation or data export.
- No Auth user, password, policy, or key change.
- No RLS policy or grant change.
- No Supabase branch or project creation.
- No paid resource creation.
- No claim of a successful full backup/restore, Auth integration, concurrency, or production RLS test.

## 8. Gate decision

**Production database hardening remains blocked pending a free isolated Supabase/PostgreSQL environment and a verified complete backup/restore path.** Continue with read-only audits, CI fixture improvements, and implementation specifications only. Never use the live production project as a test database.
