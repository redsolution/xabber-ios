# Local simulator purchases

Use the **Simulator Purchases** scheme with an iOS simulator, or run:

```sh
tools/run_simulator_purchases.sh [simulator-udid]
```

With one booted simulator, the argument may be omitted. The launcher uses the existing cached build directories. It starts the Debug app with `XABBER_SIMULATOR_SERVICES=1`, interactive dialogs, and Xcode's simulator test-framework path. Use `XABBER_SIMULATOR_DIALOGS=0 tools/run_simulator_purchases.sh [simulator-udid]` for automatic approvals without payment dialogs.

The explicitly selected mode and dialog preference are remembered in this Debug simulator installation, so opening the app from its icon keeps the same local service. New installations default to live services. An explicit launch with `XABBER_SIMULATOR_SERVICES=0` switches the installation back to live mode. Reset purchases clears local entitlements/transactions and keeps the selected mode. Release/device builds always disable the local service.

The launcher configures Xcode's developer-framework search path in this simulator's launchd session so ordinary app-icon launches can initialize SKTestSession too. This lasts until the simulator is rebooted; run the launcher again afterward. It does not change the Mac's host environment. To remove that simulator setting, run `xcrun simctl spawn [simulator-udid] launchctl unsetenv DYLD_FRAMEWORK_PATH`. An executable rpath alone is insufficient because StoreKitTest soft-links an absolute XCTest path. The native guard checks that same path before constructing SKTestSession; unavailable runtimes fail closed instead of falling back to DXS or aborting inside Apple code.

When switching back to real Apple Sandbox testing, also detach the simulator's persisted per-bundle `Octane/xabber.ios` Xcode configuration and restart storekitd, then verify actual Sandbox logs. The application-mode flag alone does not select Apple's environment; see [the environment diagnosis](tasks/native-premium-entry-and-storekit-environment-20261128.md).

The app loads the bundled `XabberSimulator.storekit` through Apple's SKTestSession. It contains the same Premium monthly/yearly identifiers used by the existing native and cabinet purchase flows. A payment sheet marked **Xcode** explicitly states that no charge is made. No Apple Account sign-in is needed.

## What is simulated

Both entry points use ServicesPurchaseService with simulator dependencies:

- Native: Settings → Cloud storage → Increase storage → Premium.
- Cabinet: Settings → Xabber Account → Upgrade to Premium.

A verified Xcode transaction activates a per-XMPP-account Premium entitlement in the separate `xabber.simulator.services.v1` UserDefaults suite. The native Premium screen reads this state. The cabinet reads local account/catalog/entitlement snapshots over its existing trusted WebKit reply bridge and shows Premium, unlimited history and 3 GB. The cabinet displays **Simulator test · no charges · local account data**.

The fixture models a hosted/first-party account (`managed_host=true`): Basic includes 300 MiB and Premium includes 3072 MiB (3.00 GiB). The local catalog and native test allowance helper share the Basic quota, including reset and Premium expiry. This fixture is not coverage of third-party account policy. Native gallery usage and limits still come from the real server, as described below.

Use **Reset purchases** in the cabinet's test banner to clear local StoreKit transactions and simulated entitlements, then repeat either flow. Reset does not delete real subscriptions, accounts, messages or uploaded files. Optional launch flag `XABBER_SIMULATOR_RESET=1` resets this local test state on startup; the helper script normally preserves it.

## Isolation

The service and bridge handlers compile only for DEBUG + simulator and require an explicitly selected local mode, retained across ordinary relaunches until explicitly disabled. Native transaction delivery rejects Xcode-signed transactions outside that mode. Simulated state is never stored in the real entitlement Realm. The normal service token is not requested in local mode; cabinet API requests use the native adapter, without HTTP credentials or a network fallback. Only the account/catalog/entitlement reads needed for purchase testing are implemented; unsupported cabinet API operations are rejected.

XMPP messaging and native gallery browsing remain connected to the saved account. This mode does not provision an actual Premium gallery or increase server upload limits. Native gallery usage remains real cached/server data. The debug entitlement is for testing purchase and activation UI, not server-side service delivery.

Release/device builds cannot enable the simulated service. The StoreKit resource is excluded from the app's Release configuration. The frontend adapter is deployed from xabber-services-ui commit `174dfe1` on `codex/ios-storekit-cabinet`; it is inert unless the debug host injects its mode flag.

## Verification

- Frontend: 55 tests and production build passed, including no-network-fallback adapter coverage.
- Normal Debug focused tests: account scoping/reset verified; the local StoreKit round trip is skipped unless explicitly launched in simulator mode.
- Simulator Purchases focused test: actual local StoreKit transaction → debug Premium activation → reset passed.
- Manual cabinet: monthly Xcode test sheet → successful local confirmation → Premium and 3 GB shown.
- Reset from cabinet returned the shared local state to Basic.
- Manual native: Cloud Storage → Premium → yearly Xcode test sheet → “Subscription confirmed” and “You're Premium”.

Real App Store sandbox receipt validation, App Store Server Notifications and actual backend service provisioning still require a physical-device sandbox/TestFlight test later.

## Storage add-ons

The simulator service now mirrors the cabinet’s storage choices: +3 GB ($1/month or $10/year), +50 GB ($2/$20), +100 GB ($4/$40), and a custom whole-GB amount from 101 to 10,000. The custom limit is specific to local testing. Pricing follows the cabinet's graduated priceTotal formula: the first 100 GB costs $0.04/GB/month, the remaining GB $0.03; yearly is ten times the monthly amount. For example +200 GB costs $7/month or $70/year and results in 203 GB total with Premium.

- Native entry: Settings → Cloud storage → **Storage upgrades** in the Simulator test section. Without local Premium, this entry opens the existing Premium purchase screen first. The native storage screen offers fixed tiers, a custom-amount prompt, localized StoreKit prices and an explicit confirmation before the Xcode sheet.
- Cabinet entry: Cloud storage → Add/Change storage → choose a tier or custom amount → review native price → Subscribe with Apple. Requires frontend branch codex/ios-storekit-cabinet at fa5f17b or newer on port 8084, preserving server main.js hooks.
- Both entry points use ServicesPurchaseService.shared and the same account-scoped storage record. Premium and storage are stored separately; replacing storage does not remove Premium. The local service rejects storage purchases without Premium or on a different billing cycle. Premium may return on another billing cycle without hiding the existing paid add-on. New storage checkout matches the current Premium cycle; existing renewals and ownership remain independent.
- Premium and storage use separate local StoreKit subscription groups. Fixed tiers and custom SKUs are generated into a temporary .storekit configuration using the bundled Premium file as a template. A requested custom amount adds a test SKU and reloads SKTestSession without clearing transactions. Requested amounts persist across launches. No generated SKU is sent to the production API or used in Release builds.
- Downgrades follow StoreKit’s scheduled-change behavior; an unactivated requested tier remains unresolved until it becomes the active entitlement. Purchases are not automatically repeated.
- Reset clears both local grants and test transactions. Restore reconstructs Premium and the current storage grant from verified, account-matching Xcode transactions; old/upgraded transactions cannot replace a newer tier.

The ordinary native gallery quota remains real cached/server data. The simulator section and storage upgrade screen explicitly display the separate local allowance. This test does not change real server upload limits or provision a real gallery.

Verification: 24 focused native tests passed, including real local StoreKit Premium → +50 GB → custom +200 GB, matching-cycle enforcement, transaction preservation across custom configuration reload, restore after clearing the local grants, account scoping and reset. Frontend: 57 Node tests and production build passed. Manual UI checks are tracked in docs/tasks/simulator-storage-upgrades.md.

Manual deployed storage acceptance (2026-10-28): fixed a blank native upgrade row with a rendering regression test; all 25 focused tests passed. Native +50 GB purchase showed 53 GB in both surfaces; a cabinet +100 GB upgrade then showed 103 GB in both. All sheets were labelled Xcode/no charges. The separate-group Premium-expiry dependency is an open design issue; combined Premium+storage plans were recommended but are not implemented.

## Premium expiry with active storage

Confirmed policy: Basic allowance + paid add-on. The simulator now preserves storage after Premium ends, including restore/renewal/status checks, while new storage purchases/upgrades still require Premium. The native management entry stays available without Premium. Deploy cabinet commit 9922d08 (or later) to expose the Expire Premium test control and storage-only UI. It disables auto-renewal and expires only the local Premium transaction. Real server limits remain unchanged; see docs/independent-apple-storage.md for the backend handoff and full contract.
