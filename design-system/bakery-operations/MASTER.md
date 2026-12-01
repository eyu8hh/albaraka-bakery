# Bakery Operations UI/UX Baseline

**Status:** Initial source-grounded design baseline  
**UI UX Pro Max:** v2.15.0 (verified from the supplied archive metadata)  
**Implementation target:** Existing single-page HTML/CSS/JavaScript application; Arabic RTL; Supabase-backed; mobile-first  
**Scope of this pass:** Touch targets, interaction feedback, reduced-motion support, and design-system documentation. No business calculations, authentication, role rules, or database behavior changed.

## 1. Product and workflow

This is an operational bakery-management tool, not a customer-facing bakery storefront or marketing funnel. The highest-value tasks are:

- Seller: enter morning/evening bread quantities, expenses, worker wages, debt/repayments, waste/charity, cash count, and close the day.
- Owner: review and manage shops, record bread deliveries and payments, and inspect shop balances/history.
- Both approved roles retain shared visibility of the operational records; the initial tab differs by role.

The existing application remains the source of truth for business rules. This document does not redefine them.

## 2. UI UX Pro Max search and decisions

The supplied UI UX Pro Max v2.15.0 archive was inspected and its local search engine was run.

Relevant findings:
- Product search identified Bakery/Cafe and recommended warm brown + cream with full RTL support.
- Style search for operational dashboards returned Minimalism & Swiss Style as a suitable low-complexity direction.
- Typography search identified Noto Sans Arabic as a readable Arabic UI option. The current IBM Plex Sans Arabic is already an Arabic-capable UI family, so it is retained to avoid an unnecessary font change and network dependency.
- UX search emphasized adequate mobile touch spacing, 48dp Android targets, visible labels, appropriate numeric keyboards, clear disabled states, and reduced-motion support.

A generic Funnel (3-Step Conversion) layout was rejected: it is a marketing pattern, not an appropriate structure for a daily operations application.

Design dials used as guidance: variance 3/10, motion 2/10, density 8/10. These are recommendations, not permission to compress controls below accessible touch sizes.

## 3. Visual direction

- Keep the current restrained bakery palette: warm brown primary action, neutral surfaces, clear green/red financial states.
- Preserve IBM Plex Sans Arabic for reliable Arabic rendering.
- Use simple surfaces, consistent borders, restrained corner radii, and no decorative gradients or blur.
- Keep numbers visually isolated with tabular numerals and left-to-right number direction.
- Preserve the current role-specific landing behavior and shared navigation.
- Prefer one clear primary action per form; keep destructive actions visually distinct and confirmable.

## 4. Manual unslop review

The unslop package/repository is not installed in the available coding environment or among the installed skills, so no claim is made that its executable was run. Its review intent was applied manually:

- No gratuitous gradients, glass effects, glow, or animated decoration were added.
- Existing text labels and operational information were preserved.
- No emoji icons or replacement icon pack was introduced.
- Existing Arabic typography and financial hierarchy were preserved.
- Repeated controls received consistent minimum touch sizing and press/disabled feedback.
- Motion is limited and respects the operating system's reduced-motion preference.

## 5. Implemented in this pass

- Raised general form-control sizing to a 48px minimum for mobile use.
- Raised compact navigation, segmented controls, chips, stepper buttons, delete controls, and disclosure summaries to a 48px minimum.
- Added a lightweight pressed state and clear disabled state.
- Added `touch-action: manipulation` for faster tap handling.
- Added `prefers-reduced-motion: reduce` handling.
- Added source-contract tests for these accessibility refinements.

No new runtime dependency was added. No Supabase Auth, RLS, schema, RPC, or data changes were made.

## 6. Verified contrast snapshot

The existing palette's key text pairs were measured from the CSS values:

| Foreground | Background | Contrast |
|---|---|---:|
| Muted text #5B6975 | App background #EDF0EF | 4.92:1 |
| Accent #8F5600 | White | 6.00:1 |
| Main text #1B2733 | White | 15.17:1 |
| Dark-mode muted #9AA8B3 | Dark surface #192329 | 6.57:1 |
| Dark-mode accent #E3A640 | Dark accent text #1B1200 | 8.64:1 |
| Positive #17694A | White | 6.65:1 |
| Negative #B0322A | White | 6.30:1 |

This is a source-color calculation, not a full screenshot-based contrast audit of every rendered state.

## 7. Findings reserved for later, separately tested work

These findings require broader functional changes and are intentionally not changed in this pass:

1. The daily-entry screen contains many operational sections; test task frequency before deciding which sections should collapse or move.
2. Several fields rely on placeholders instead of persistent visible labels; improve this systematically without losing field meaning or compactness.
3. The shop history currently offers edit/delete actions for posted deliveries and payments. Replace them only after append-only correction records, RPCs, audit, and RLS are implemented and tested.
4. Whole-rial validation exists in parts of the UI but is not enforced by the production database.
5. The current text backup omits the separate shop, delivery, and payment tables; complete backup/restore remains a prerequisite to database hardening.
6. Runtime tests for both authenticated roles and the end-to-end daily/shop workflows remain required before a broad UX release.

## 8. Verification limits

This pass was reviewed against the repository source and static source-contract tests. A browser screenshot capture tool and authenticated test credentials were not available in this execution context, so no visual screenshot audit or real authenticated owner/seller smoke test is claimed. Do not treat this pass as final production-readiness certification.
