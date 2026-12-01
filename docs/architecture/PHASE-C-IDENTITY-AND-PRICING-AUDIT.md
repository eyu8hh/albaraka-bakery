# مخبزة الكوثر — Phase C Identity and Pricing Compatibility Audit

**Status:** Read-only code audit; implementation proposal only  
**Source:** `main/index.html` at blob SHA `83f85b90a7feb6914b70f11f5e5114091782d420`  
**Production changes:** None

## 1. Verified current authentication behavior

The current frontend hard-codes the login-name to Auth-email mapping:

| Login name accepted by UI | Auth email sent to Supabase | Current UI identity |
|---|---|---|
| `s.youssef` | `owner@albaraka-bakery.test` | Owner / S.Youssef |
| `ayb&ysf` | `seller@albaraka-bakery.test` | Seller / AYB&YSF |

Other usernames are rejected before the Auth request. The code reads `session.user.app_metadata.bakery_role` and accepts only `owner` or `seller`. It does not currently query a bakery seller profile table to resolve an individual seller identity.

The current UI labels every seller session as **AYB&YSF**. The application therefore does not yet support separate named seller identities AYB and YSF in the login flow or account display.

The owner reset-password button invokes the `bakery-admin-password` Edge Function with the fixed request body `{username:'seller', password}`. This is a single fixed seller target, not a general user-management operation.

## 2. Identity facts and unresolved crosswalk

Target operating identities already specified for the next version:

- Owner: `S.Youssef`
- Seller identities: `AYB` and `YSF`
- Existing legacy seller login: `AYB&YSF`

Do **not** automatically map the legacy Auth user ID to AYB or YSF. The legacy account may represent a shared login, one of the individuals, or a historical combined account. Its ownership cannot be inferred from the username.

Before identity migration, produce an owner-approved crosswalk containing:
- Existing Auth user UUID (read-only lookup).
- Existing login alias.
- Intended target profile ID and display identity.
- Whether the old account is retained, renamed, disabled, or replaced.
- Effective date and approving owner.
- Confirmation that the person can independently authenticate.

No passwords, access tokens, service-role keys, or recovery secrets belong in this crosswalk or repository.

## 3. Recommended compatibility-safe target

1. Keep the current owner and legacy seller login functioning until new identities have been created and tested.
2. Add one stable bakery profile per Auth user; use the Auth UUID as the identity key, not the username.
3. Store normalized username, display name, role, active status, and timestamps in the profile table. Enforce unique normalized usernames.
4. Treat `app_metadata` only as a trusted coarse role claim if retained; verify profile status and role server-side for every sensitive write. Never trust editable `user_metadata` for authorization.
5. Create AYB and YSF as distinct Auth users only after the owner-approved crosswalk and contact/login method are available.
6. Keep exactly one active seller shift globally, but allow multiple seller accounts to exist and be activated/deactivated independently.
7. Keep historical records tied to immutable Auth/profile IDs; changing a display name must not rewrite old records.
8. Replace the fixed seller-password reset function with an owner-authorized, target-user-specific operation. It must verify the caller's owner role server-side, validate the target user, avoid accepting arbitrary user IDs without authorization, and never return or log passwords.
9. Add audit events for profile creation, username/display-name changes, activation/deactivation, and credential administration (without recording credential values).
10. Do not remove the legacy alias until the new accounts have completed login, shared-data access, RLS, and shift-authorization tests.

## 4. Independent price defect confirmed in current frontend

The settings model currently has a single `settings.price` value, defaulting to 40. The shop-delivery insert handler also reads this same `settings.price` value and writes it as `unit_price_riyal`.

Consequently, the frontend currently has no independent shop price setting and cannot reliably enforce the approved split:
- Direct sale: 40 rials.
- Shop delivery: 34 rials.

Required correction:
- Introduce separate direct and shop price settings/history.
- Preserve each transaction's applied unit price and total at creation.
- Existing shop deliveries already store `unit_price_riyal`; never rewrite their historic price based on the new setting.
- Do not assume all historical shop rows used the correct price; audit existing rows before any data correction.
- Restrict price changes to the owner and record effective time, actor, old value, and new value.
- Test that changing one price cannot alter the other or any historical transaction.

## 5. Additional compatibility observations

- The current HTML document title and visible heading say **مخبزة البركة**, while this project workstream is named **مخبزة الكوثر**. This audit does not rename the product or alter public branding; confirm the intended final display name before a UI release.
- The current login form uses fixed synthetic `.test` email aliases. Do not expose or replace these mappings with guessed real email addresses.
- Account display labels are hard-coded in `establishSession`; they must be resolved from the trusted profile after the profile model exists.
- The current shared JSONB application state and local browser storage remain in use. Identity work must not trigger a data reset or local-storage key change.

## 6. Required tests before rollout

- Owner login and owner-only profile administration.
- AYB and YSF login independently, each resolving to the correct immutable profile.
- Existing legacy seller login remains usable during transition.
- Unknown, inactive, or role-mismatched accounts are rejected.
- A stale seller JWT cannot authorize writes after deactivation.
- A seller cannot create, modify, activate, or deactivate another profile.
- Owner credential reset can target only an authorized bakery user and is audited.
- Existing historical rows remain attached to their original actor IDs.
- Concurrent login sessions do not bypass the one-active-shift invariant.
- Direct and shop prices remain independent; new deliveries snapshot 34 rials unless an owner-approved effective price change applies.
- Existing delivery unit prices and totals remain unchanged.
- RLS and RPC authorization tests cover owner, active seller, inactive seller, and unauthenticated caller.

## 7. Not done

- No Auth user was created, renamed, disabled, or deleted.
- No password was changed or reset.
- No Edge Function or Auth metadata was changed.
- No price setting or historical transaction was changed.
- No production schema or data was modified.
- No runtime frontend code was modified or deployed.

## 8. Gate decision

Identity and price implementation is **not ready for production** until the owner-approved identity crosswalk, isolated database tests, and verified rollback plan are available. The existing legacy login must remain compatible throughout the transition.
