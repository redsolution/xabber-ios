# StoreKit catalog probe — 2026-11-28

**Later correction:** the original-app control below showed SDK prices but did not establish a sandbox environment. A subsequent user alert and storekitd logs proved an old persisted XcodeTest configuration was still active for `xabber.ios`. The per-bundle configuration was backed up and detached, after which logs explicitly identified Sandbox and a successful Apple sandbox catalog request. See [the environment correction and native-entry task](native-premium-entry-and-storekit-environment-20261128.md). Do not use the earlier price comparison alone to conclude that bundle identity was the sole cause.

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

## Corrected diagnosis after original-app control

Andrew recalled working prices in October. `docs/services-cabinet-integration.md` records the October 27 live cabinet displaying $5.00/month and $50.00/year and reaching Apple's sign-in prompt, before the local StoreKit fixture was added. The actual installed app identity was `xabber.ios`, not the `com.xabber.ios` value in common_config.plist. The probe above therefore did not test the original app identity.

On November 28, launched the existing `xabber.ios` installation explicitly, without rebuilding, replacing its data, enabling simulator services, or making a purchase. Its native Premium screen returned localized $5.00 monthly and $50.00 yearly prices, the calculated yearly saving, and an enabled **Subscribe for $50.00** button. This differs from the isolated `xabber.ios.cabinetfree20261128` installation, whose rows use API fallback amounts and whose button says **Product Unavailable**. Both installed binaries are ad hoc signed; this control does not support blaming signing alone.

The live catalog closure in ServicesPurchaseService is unchanged from October 27 commit `77fa60b2`. The isolated test bundle identity introduced for account/data separation is the actionable difference: it is not the app identity associated with the existing StoreKit products. Do not change API product mappings or treat the cabinet fallback as a fix for app identity. Use the original registered identity for real sandbox catalog/purchase verification while preserving existing app/account data. Apple's matching-bundle requirement is documented in [TN3186](https://developer.apple.com/documentation/technotes/tn3186-troubleshooting-in-app-purchases-availability-in-the-sandbox).

An earlier attempted original-app check had unintentionally retained the cabinet-free MCP profile and is not valid control evidence. The successful control explicitly created and activated `original-catalog`, verified its bundleId, and checked the launch response reporting `xabber.ios`. Left the original app on its working native Premium offers screen. No Subscribe, restore, Apple sign-in or payment action was taken.
