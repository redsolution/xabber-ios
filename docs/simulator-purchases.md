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

## Known storage integration gap

The real DXS storage catalog currently returns Stripe products/prices, and the native live StoreKit catalog exposes Premium only. Registered Apple storage SKUs and API mappings remain to be verified/configured. Do not create synthetic products or local grants to cover this gap. Show unavailable/pending states honestly.
