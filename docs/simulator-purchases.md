# Apple sandbox purchases with real Services data

Use the **Apple Sandbox** scheme on a physical iPhone for end-to-end purchase and API fulfillment testing. The scheme has no local StoreKit configuration and the app has no local account/catalog/entitlement/quota service. Account and quota reads always use the configured real APIs. Keep the registered app identity when testing App Store products. `tools/run_simulator_purchases.sh [simulator-udid]` remains useful for simulator UI and catalog diagnostics, not proof of a Sandbox purchase.

Apple sandbox purchases do not charge money. They use registered App Store products, a Sandbox Apple Account, and real Apple server notifications. DXS currently fulfills Apple purchases through its signed notification webhook. The app refreshes account-products afterward and confirms only a real matching API entitlement. A verified Apple transaction alone does not grant local Premium, expiry or storage.

An API read failure retains existing cached API state for offline use; a successful empty entitlement response withdraws the grant. Gallery quota and usage continue coming from Gallery, with whole-number summary units. Native and embedded cabinet views do not substitute quota inferred from StoreKit transactions.

## Migration from the removed local fixture mode

The former Simulator Purchases scheme, SimulatorServices backend, simulatorAPI WebKit bridge, synthetic sim.storage.* SKUs, local account controls and allowance overrides have been removed. Their earlier apparent purchase/activation results were local UI simulation, not API fulfillment. Old UserDefaults fixture records are inert; they must not be migrated into real entitlement records.

Apple's simulator may retain a per-bundle `Documents/Persistence/Octane/xabber.ios` StoreKitTest configuration independently of app environment flags. Preserve that directory in a private backup, detach it from the simulator's storekitd container and restart storekitd when returning to Sandbox. Verify StoreKit actually uses Sandbox; changing the app launch flags alone is insufficient. Preserve real app data and credentials.

Apple documents the distinction in [Xcode local testing](https://developer.apple.com/documentation/xcode/setting-up-storekit-testing-in-xcode) and [sandbox testing](https://developer.apple.com/documentation/storekit/testing-in-app-purchases-with-sandbox).

## Physical device prerequisite for Sandbox purchases

[Apple DTS explains](https://developer.apple.com/forums/thread/768966) that Simulator can fetch Sandbox product information but purchases must be tested on a physical device. On 2026-11-30 our iOS 26.0 Simulator loaded real Premium prices, but a newly created, verified App Store Connect tester could not complete Sandbox sign-in. Logs included HTTP 503/HTML responses during SRP authentication and a later HTTP 401 at the Sandbox authentication endpoint. These errors do not prove an incorrect password or a general Apple outage. Repeated Simulator sign-ins are not the integration test path.

Connect and unlock a physical test iPhone, trust the Mac, and use the registered development-signed app. Follow Apple's development-build Sandbox sign-in instructions; do not sign out of the device's main Apple Account. Verify the purchase environment is Sandbox, then require real DXS account-products and Gallery responses before declaring fulfillment successful. Local Xcode transactions remain unsuitable for the existing signed-notification backend path.

The new organization Sandbox tester successfully signed in on a physical iPhone 12 mini with iOS 26.5 on 2026-11-30. Its management screen loaded Sandbox Testing/no charges with purchases enabled. This verifies Apple authentication only; no purchase or API fulfillment was tested yet. The default renewal rate was Every 5 minutes, so record server expiry changes against actual Sandbox transaction periods when testing renewals.

## TestFlight uses a different purchase identity rule

[Apple's Sandbox instructions](https://developer.apple.com/documentation/storekit/testing-in-app-purchases-with-sandbox) distinguish development-signed apps from TestFlight. TestFlight purchases are always Sandbox, but if the regular Media & Purchases account remains signed in, Apple attributes those test purchases to that account rather than the dedicated Sandbox tester. To use the dedicated tester and its renewal controls, download the beta first, then sign out of **Media & Purchases** and sign into the tester under **Settings > Developer > Sandbox Apple Account**. Preserve the primary iCloud account. Signing out of Media & Purchases can affect access to purchased content; obtain the phone owner's agreement before doing it. Signing the regular store account back in changes TestFlight's purchase attribution again.

On 2026-11-30, Andrew's physical phone updated Xabber through TestFlight to version 1.0, build 236, and signed into the real free DXS test account. This beta opens the older cabinet, so it is not proof that the local cabinet integration branch was installed. Real StoreKit offers loaded, but no purchase was made during this check. Do not interpret a beta's optimistic native Premium presentation as proof of DXS fulfillment; verify the real account-products and Gallery responses independently.

Read-only App Store Connect verification for app **6743482796**, bundle **xabber.ios**, found:

- Sandbox notification URL: `https://api.dxs.xabber.com/api/v1/payments/apple/webhook/`.
- Production notification URL: `https://api.services.xabber.com/api/v1/payments/apple/webhook/`.
- Registered Premium subscriptions: `com_xabber_premium_account.monthly` (one month) and `com_xabber_premium_account.yearly` (one year), group **22037531**. Both currently say Prepare for Submission.

These are configuration observations, not a successful delivery or entitlement test. No App Store Connect settings were changed.

### Completed real purchase check

Later on 2026-11-30, the same physical TestFlight build completed a monthly Premium purchase for `test202611281@dxs.xabber.com`. Apple's sheet identified the dedicated tester, $5/month and no-charge Sandbox testing, then confirmed success. The separate API-only simulator app, without a local purchase or entitlement override, subsequently showed Premium in Settings and the current cabinet; native Gallery refreshed its server quota to 3 GiB. [The task record and screenshots](tasks/api-authoritative-purchases-20261130.md#real-monthly-sandbox-purchase-verified) distinguish this actual fulfillment proof from earlier authentication-only checks. Lifecycle and Apple storage purchases remain unverified.

## Signed device build

The registered development build succeeded with the existing Redsolution certificate and app/extension provisioning profiles:

```sh
XABBER_SCHEME='Apple Sandbox' \
XABBER_CONFIGURATION=Debug \
XABBER_DESTINATION='generic/platform=iOS' \
tools/xcodebuild_cached.sh build \
  DEVELOPMENT_TEAM=C423LXVKU5 \
  CODE_SIGNING_ALLOWED=YES \
  'CODE_SIGN_IDENTITY=Apple Development' \
  XABBER_APP_BUNDLE_IDENTIFIER=xabber.ios \
  XABBER_PUSH_EXTENSION_BUNDLE_IDENTIFIER=xabber.ios.xabber-push-extension
```

Set `XABBER_XCODE_CACHE_ROOT` to the existing Codex cache when necessary; do not clean or replace the shared package cache. Supplying the team globally is needed for signing dependency/resource targets as well as the app. The successful app passed deep/strict signature verification and retained `C423LXVKU5.xabber,ios` as its keychain group. Preserve that legacy comma spelling. A successful build and iPhone Mirroring session do not prove an active Xcode installation/debugging connection.

The current API-only branch was subsequently delivered to Andrew's registered iPhone as development build 237 using a temporary HTTPS OTA manifest and the existing development profile. iOS required the TestFlight copy to be removed first; Andrew explicitly approved that local-data deletion. Installation and launch were verified on 2026-11-30. The app was left at its fresh EULA for Andrew's acceptance and testing; no new purchase or restore was performed during delivery. Keep signed IPAs and device profiles out of Git, and remove temporary hosted distribution files after installation.

## Known storage integration gap

The real DXS storage catalog currently returns Stripe products/prices, and the native live StoreKit catalog exposes Premium only. Registered Apple storage SKUs and API mappings remain to be verified/configured. Do not create synthetic products or local grants to cover this gap. Show unavailable/pending states honestly.
