# Cabinet Home header stays white — 2026-11-28

Owner: native UI / cabinet presentation. Complete.

Andrew reported a gray header on every fresh cabinet opening, despite the web route correctly requesting `surface`. Confirmed in the existing registered simulator app. The navigation item held a dynamic secondarySystemGroupedBackground color and had no blur effect. Replacing it with an explicitly resolved white appearance through public UINavigationItem APIs made the rendered header white. Frontend routing and return navigation were not the cause.

The host now resolves the semantic background against cabinet content traits when applying UINavigationBarAppearance. Existing lifecycle/trait callbacks reapply the chosen style on appearance changes and after returning from Premium. Home stays white in light mode; grouped Subscriptions remains gray. Dark appearance remains supported. No shared navigation-bar colors, private UIKit view manipulation, purchase logic or frontend code changes were added.

Verification:
- TDD: the new test failed on all three RGB channels when the deferred backing color was rendered in a different trait context; it passes after the fix.
- Four focused ServicesCabinetIntegrationTests passed: concrete white backing color, all navigation appearance variants across light/dark/light, invalid input preservation and native offer lifecycle/theme restoration.
- Rebuilt and installed the existing `xabber.ios` app on iPhone 17 Pro / iOS 26 using the original catalog profile, XABBER_SIMULATOR_SERVICES=0 and existing caches; no compiler/linker errors.
- Fresh app launch → Settings → Free Xabber Account loaded the existing free test202611281@dxs.xabber.com cabinet with a white header and 300.00 MiB summary. Home → native Premium offers → Back returned directly to the white Home header. No purchase or restore was initiated.
- Removed the disposable codex-hosted-tests simulator app and this task's prepared test products/result bundles/logs; preserved shared Xcode caches and the original app/account. Left Home open for Andrew.

[Live Home screenshot](../testing/artifacts/2026-11-28/cabinet-home-white-header.jpg).

No cabinet redeployment is required: its route appearance contract is unchanged and already deployed on testrun:8084. Igor-specific vault paths are unavailable on this Mac; this task plus the local knowledge-base inbox note preserve the handoff.
