# StoreKit catalog probe — 2026-11-28

## Scope and status

Read-only investigation supporting cabinet payment-source tests. The repository's Igor-specific knowledge/vault paths are unavailable on this Mac; this task note and the cabinet's `docs/testing/payment-source-matrix-20261128.md` preserve the findings. No production code or API mapping changed. Real App Store purchase testing is still pending.

## Configured identifiers

- Original local app configuration: `com.xabber.ios`; project default: `xabber.ios`.
- Current DXS iOS catalog: `com_xabber_premium_account` with prices `monthly` and `yearly`. The native bridge combines them as `com_xabber_premium_account.monthly` / `.yearly`.
- Local legacy subscription configuration: `early_test_xabber_subs_1_month_prod_id`.
- The checked-in Xcode StoreKit fixture also defines the composite monthly/yearly IDs. A fixture does not prove that Apple registered those IDs.

## Verification

A temporary `StoreKitCatalogProbeTests` test queried six known variants under bundle `com.xabber.ios`, Debug scheme, iOS 26 Simulator, ad hoc simulator signing, auto-connect disabled and isolated local storage. No StoreKit fixture was enabled and no purchase was attempted.

Requested `com_xabber_premium_account.monthly`, `com_xabber_premium_account.yearly`, `com_xabber_premium_account_multiple.monthly`, the bare legacy ID, and its `.monthly` / `.yearly` variants. `Product.products(for:)` returned an empty array without throwing. StoreKit's product request reached Apple's sandbox catalog and received HTTP 200. Receipt synchronization separately logged `ASDErrorDomain 509: No active account`. This does not prove the product IDs are invalid or identify a definitive cause for the empty catalog.

The diagnostic test built and passed (one test; no compiler/linker errors). It was an observation probe rather than an assertion of purchase availability. Temporary test source, common config, credential config, entitlements and Info.plist were restored from private backups; native git status was clean afterward. Existing free and web-Premium installations and their accounts were preserved.

## Next step

Use the configured identifiers above. Confirm the registered app/product relationship and sandbox readiness in App Store Connect if necessary, then test on a fresh account with an actual sandbox transaction. Do not treat local Xcode StoreKit simulation as proof of DXS/App Store fulfillment, or guess new API mappings based on an empty simulator response.
