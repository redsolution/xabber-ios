# Recognize web Premium in native iOS — 2026-11-28

Owner: business logic; affected UI and subscription tests. Completed.

## Problem and contract

The authenticated native account-products request filtered `product__group=ios`. A valid first-party `premium` or third-party `tp_premium` grant bought via web was invisible to native feature gates. The cabinet displayed Premium while native Settings displayed Free and storage offered another purchase.

Read active account products across providers. Treat supported, unexpired, positive-quantity Premium products as account capabilities; ignore Free and unrelated storage/plugin products. Select the highest-weight external Premium tier. Keep external capability IDs in a `services.` namespace in the existing account-scoped cache, separate from Apple product IDs. No Realm migration.

Apple purchase confirmation remains based on fresh, owned, active `ios` products with the exact expected StoreKit ID. A web/shared grant must not confirm an Apple charge. Apple terminal events may remove matching Apple mirrors, never the external grant. A valid response withdrawing external Premium removes external mirrors; malformed/failed reads preserve the cache. Existing empty-response grace for asynchronously mirrored Apple purchases remains.

An active subscription managed outside App Store blocks a second native Apple purchase. Native Premium UI shows neutral management instructions with no external payment link, hides Apple plan selection and purchase CTA, and does not open Apple's subscription management for that plan. Basic users retain Apple purchase options. Apple guideline 3.1.3(b) supports access to multiplatform purchases when features are also offered as IAP: https://developer.apple.com/app-store/review/guidelines/#other-purchase-methods . This is an implementation choice, not an App Review approval guarantee.

UI band: 1 point, same width for all states. Premium keeps the rainbow and uses the filled Material star shape from web in account accent, 18 points. Free keeps its account-accent band without the Premium star.

## Verification

Regression tests were written first and failed against the old implementation: native web Premium remained false, native policies required Premium, external gallery was absent, duplicate Apple purchases were allowed, and the old band was too thick/SF-shaped.

Final regression selection: 176 tests executed, 4 expected skips, zero failures. Includes native external grants, highest-weight selection, first-/third-party and multiple-account products, invalid/expired/zero-quantity products, original Apple product variants, account isolation, purchase preflight, strict Apple confirmation, auth races, gallery reconciliation, empty/malformed responses, terminal Apple removal and feature policies. The four simulator-fixture cases are skipped with real services enabled. Narrow UI/layout follow-up: 16 tests, zero failures. Catalog validation passed, including all six translations of the management message; diff whitespace check passed.

Live simulator, real DXS API (`XABBER_SIMULATOR_SERVICES=0`), existing signed-in `test20261128@dxs.xabber.com`:
- Settings reports Premium with a thin rainbow band and the account-accent Material star. [Screenshot](artifacts/web-premium-20261128/premium-settings.jpg).
- Passcode Lock opens native “Create a passcode to protect your data” setup, without a Premium purchase prompt. No PIN was entered or changed. [Screenshot](artifacts/web-premium-20261128/unlocked-passcode-setup.jpg).
- Native Premium page reports “You’re Premium” and neutral outside-App-Store management instructions, with no Apple plan choices, purchase CTA, or Apple subscription-management action. Empty marketing-section headers were found during visual verification and removed.
- The ignored local DXS config previously hid Passcode Lock (`required_touch_id_or_password=false`). Enabled that feature flag only for this isolated simulator test build, allowing access verification; no tracked configuration or actual passcode was changed.
- Native API-derived expiry observed as 2026-11-28 testing progressed: 2030-11-28. This is a read-only observation, not proof about invoice coverage or the cause of sandbox time progression. Original clean-purchase baseline remains 2027-11-28 in the earlier investigation note. No purchases or clock advances were performed for this fix.

Final Debug simulator build succeeded and the clean external-management layout was verified from the sidebar entry too. [Screenshot](artifacts/web-premium-20261128/external-premium-management.jpg). Simulator left on Settings with the recognized Premium band. This native-only fix needs no cabinet/server deployment.

## Workspace notes

Latest develop was already merged into this isolated cabinet worktree. Existing task notes provide the adapted project memory because the AGENTS.md Igor-specific vault paths do not exist on Andrew’s machine. Shared simulator/build caches and the separate live-account test bundle are preserved. No test passwords/tokens are stored here.
