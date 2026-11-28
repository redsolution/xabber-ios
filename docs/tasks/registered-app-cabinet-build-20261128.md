# Registered app build with cabinet improvements — 2026-11-28

Complete for build, sign-in, cabinet UI and live Apple catalog verification. Andrew requested a single working iOS app combining the personal-area improvements with real App Store product lookup, rather than the isolated test bundle whose catalog is empty. No purchase or restore was initiated; paid sandbox fulfillment is still for the subsequent purchase test.

Owner: native UI / subscription integration. Preserve the current source branch and DXS configuration, restore the original `xabber.ios` application identity and original credential service/app group, back up the installed original app and its data before replacement, build without local StoreKit fixtures, and verify current cabinet UI plus native Apple quotes. Do not purchase or restore during this check; Andrew will test purchases afterward. Existing test accounts and the web-Premium control must remain unchanged.

The previous control proved the original app can fetch localized $5.00/month and $50.00/year. No API product mapping changes are required by that result. The cabinet already supports native StoreKit catalog/purchase replies; keep the read-only fallback only for genuinely unavailable catalogs.

Igor-specific vault paths in AGENTS.md are unavailable on this Mac; this task note and a knowledge-base inbox handoff preserve the work.

## Result

- Built the current branch as `xabber.ios` / Xabber, Debug scheme, iPhone 17 Pro iOS 26, reusing the existing Xcode caches. Local simulator services are disabled. Kept the current DXS URLs and registration configuration and the personal-area/header/source-policy/unit improvements.
- Restored the original credential service `xabber.ios` and app group `group.xabber.ios`. The first successful compilation exposed a local configuration mismatch at launch: the original Info.plist uses the historical keychain group `C423LXVKU5.xabber,ios`, while the adjusted entitlement used a dot. Matching that legacy spelling restored normal startup. Do not normalize the comma without an explicit keychain migration. The simulator's actual entitlements are embedded in the executable's `__TEXT,__entitlements` section; `codesign -d --entitlements` alone reported an empty dictionary for both binaries and was insufficient for this comparison.
- The original binary, regular app data and ignored configs were backed up in an owner-only directory referenced by `/var/tmp/xabber-original-ready-backup-path`. Runtime Realm IPC pipes were excluded from the copy. To use the already-created fresh free account without deleting the older server account or keychain credentials, the old local `default.realm` files were moved into that private backup. Existing consent preferences were retained. Logged in normally through Connect existing account as `test202611281@dxs.xabber.com`.
- The fresh account displays Free Xabber Account and 300.00 MiB in Settings and the improved cabinet overview. Subscriptions has the agreed grouped layout, gray header, Upgrade button and gray Restore purchases button, with no active subscriptions.
- Both home Upgrade and Subscriptions → Upgrade load live StoreKit monthly $5.00 and yearly $50.00 options with an enabled Subscribe button. Selection updates the amount. The unavailable-price preview is not used for this registered build. [Screenshot](../testing/artifacts/2026-11-28/registered-app-cabinet-apple-offers.jpg).
- Stopped and cold-launched the final build, verified the fresh login persisted, reconnected to DXS, and reopened the cabinet and real-priced offers. Left Monthly selected on the Subscribe screen for Andrew. No purchases, restores, Stripe requests, cancellation or server-side entitlement changes were made.

## Verification

Final simulator build/run succeeded in 12.3 seconds with no compiler/linker errors; existing warnings remain. Explicitly checked the installed bundle ID and that Info.plist's keychain group is present in the embedded simulator entitlements. No production Swift/JavaScript changed in this task; the existing focused integration tests were not repeated after the previous successful run. Runtime verification above covers the changed ignored local configuration. The shared cabinet on testrun already served these personal-area improvements, so no new frontend runtime build was needed.
