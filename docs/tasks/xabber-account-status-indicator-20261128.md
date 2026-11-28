# Xabber Account status indication in iOS — 2026-11-28

Follow-up: the web-Premium recognition gap is fixed by [native cross-provider entitlements](web-premium-native-entitlements-20261128.md). This note retains the earlier investigation and UI checkpoint.

Owner: UIKit; affected areas: account authorization, native entitlement refresh,
tests. The configured Igor vault paths are unavailable on this Mac; this local
task note follows the existing cabinet integration documentation convention.

## Request and reference

Andrew wants the account connection/tier state visibly distinguishable in the
iOS settings header, matching the running Xabber Web button. It currently uses
the same generic label and gradient regardless of recognized account state.
The immediate task is visual indication, exposing the existing web-purchase
recognition gap; the native StoreKit-only entitlement filter is separate.

Read-only reference: testrun's current xabber-web checkout,
packages/xabber-ui/src/components/main/SettingsPanel.vue and styles/main.css:

- not connected: grey border, Connect Xabber account;
- connected Free: account accent border, Free Xabber account;
- recognized Premium: rainbow border, filled star, Premium Xabber account;
- plan not checked: neutral border, Xabber account; do not claim Free on a failed
  read.

Current iOS branch already includes latest origin/develop c57b38ab (2026-11-26).
Fetch on 2026-11-28 found no newer upstream commits, so no further merge is
needed. Work continues on codex/ios-web-premium-check-20261128; old worktrees and
their unrelated edits remain untouched.

## Scope

Render the state recognized by the native client, with per-account refresh and
stale-response protection. Do not widen StoreKit confirmation or billing rules
as part of a status-control change. test20261128's web Premium can therefore
remain reported Free by native iOS until the recognition defect is addressed;
the cabinet correctly shows Premium. This difference must be explicit in the
final verification.

## Result and verification

Implemented on the reconciled iOS branch. The button uses the current native
recognized entitlement, a valid Services authorization, and the outcome of a
fresh native read. A failed/unverified read stays neutral rather than being
labelled Free. Token changes and native entitlement updates refresh only the
visible owner; queued callbacks are invalidated when leaving Settings. Repeated
header refreshes no longer accumulate sizing constraints or button targets.
Only Premium receives a rainbow band and filled star. Colors adapt to traits;
labels and the accessibility state distinguish the tiers without color alone.
Three new branded titles are translated into all six supported catalog locales.

- TDD: after adding the rendering API scaffold, five focused tests ran with 13
  expected assertion failures in the three visual/reuse cases.
- Final implementation: 22 focused tests passed (eight account-status tests,
  ten account-product authorization tests, four sidebar surface tests).
- After the final gradient-initialization cleanup, all eight status tests were
  rerun and passed. The successful test actions built the affected app.
- A live Debug build also succeeded and launched on iPhone 17 Pro / iOS 26.0,
  using the real DXS services and the existing isolated account installation.
- Live Settings for test20261128 showed **Free Xabber Cabinet Test account**,
  with a cyan account-accent outline. Tapping it opened the same account's
  cabinet, which correctly showed Premium, $50/year, 3 GB and unlimited history.
  The native recognition defect is now visible; it was not fixed or disguised.

Compatibility cleanup: the older branch added sidebar tests referring to
LeftMenuFloatingLayout/LeftMenuCompactBackdropView and a fillsColumn parameter
that no longer exist in current develop. Restored that test file to develop's
version; the four current tests pass. No sidebar production code was changed.

Localization: six-language catalog validation and branded printf placeholder
checks passed. Full manifest regeneration is still blocked by 58 unclassified
hard-coded strings in the older cabinet integration (first reported in
XabberAccountWebViewController.swift, not the status control). Generated inventory
files were left unchanged; this remains a separate branch-integration cleanup
before merging into develop/master.

Screenshots:

- [Native recognized Free state](../testing/account-status-20261128/native-free.jpg)
- [Cabinet reporting the actual Premium plan](../testing/account-status-20261128/cabinet-premium.jpg)

The latter cabinet observation showed paid through 2029-11-28, after the earlier
2027 baseline and 2028 observation. No purchase or clock advancement was issued
by this task; the new invoice/clock coverage remains to be verified separately.

## Web wording follow-up

The account button identifies the Xabber service independently of the client's build/white-label name. English labels are now exactly `Connect Xabber account`, `Free Xabber Account`, `Premium Xabber Account`; the unverified state says `Xabber Account`. Localized format strings and all status/entitlement behavior remain in place. The simulator test bundle can retain its distinct app name without leaking “Cabinet Test” into these service labels.

Verified the shortened Premium label in the rebuilt simulator; refreshed its screenshot. Existing status tests and the temporary wording check passed (10 checks), catalog validation and the final Debug build passed.
