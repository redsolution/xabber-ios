# First-party Basic quota in the local fixture — 2026-11-28

Owner: native/cabinet simulator integration. Complete.

Andrew reported native Cloud storage at 300 MiB but local cabinet Basic at 30 MiB for test202611281@dxs.xabber.com. The local fixture explicitly returns managed_host=true; the account was not being classified as third-party. Both the basic gallery service and the native simulator allowance helper hardcoded the old 30 MiB. Live native gallery data was correctly 300 MiB.

Added one 300 MiB Basic fixture constant shared by the local catalog and native simulator helper, including reset and post-Premium-expiry arithmetic. Preserved the separate 30-day history setting, Premium's 3072 MiB and add-on calculations. The fixture models hosted/first-party accounts and is not coverage of third-party policy. No real DXS account, quota, subscription data or native gallery requests changed.

Verification:
- Added a regression first; it failed on both quota paths (30 versus 300) while confirming first-party metadata.
- Three focused ServicesCabinetIntegrationTests passed: first-party metadata/catalog/native quota consistency, storage replacement/Premium expiry/reset arithmetic, and account-scoped entitlement reset. Updated other local StoreKit test baseline expectations from 30 to 300; their unchanged purchase logic was not re-exercised in this task.
- Rebuilt and installed the existing single xabber.ios app successfully, preserving its login and local test state. Removed the disposable hosted-test app and this task's test products/results/logs; shared Xcode caches preserved.
- Fresh normal-mode cabinet showed 300.00 MiB from DXS. Explicitly relaunched with XABBER_SIMULATOR_SERVICES=1, XABBER_SIMULATOR_DIALOGS=0 and Xcode's simulator framework path, without reset. The Simulator test banner and Basic account both displayed 300.00 MiB. Left this local Basic cabinet open for Andrew. No purchase or reset was initiated.

[Live local Basic screenshot](../testing/artifacts/2026-11-28/simulator-first-party-basic-300mib.jpg).

Operational detail: the build-run helper launched without the expected local environment despite the active local profile; use launch_app_sim with explicit local flags after installing, and verify the visible banner. No cabinet redeployment is needed because the corrected data is supplied by the native debug adapter. Igor-specific vault paths are unavailable here; this task and the local knowledge-base inbox note preserve the handoff.
