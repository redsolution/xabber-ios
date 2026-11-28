# iOS account benefits match API plans — 2026-11-29

Status: complete. UI/business metadata boundary; no billing or entitlement change.

Checkpoint before work: services-ui 8bb2177, native 57c5460b, both clean/committed. Andrew noticed Enhanced app security and Privacy proxy missing from the first-party Premium iOS overview.

Source inspection: the local simulator fixture omits both. Live DXS iOS com_xabber_premium_account includes Enhanced App Security but omits Privacy proxy; API basic premium includes both, as does third_party tp_premium. Cabinet currently renders the payment product's includes directly. The same account tier should present the same API-authored benefits across payment providers without inferring entitlements from marketing text.

Plan: resolve the known Apple Premium payment product to its first-party premium or third-party tp_premium API metadata for account checklist/description only. Preserve the actual subscription, StoreKit product, price, quota, expiry and billing policy. Fall back to the supplied API product if canonical metadata is missing or host classification unknown. Correct local simulator fixture parity, including Privacy proxy on Basic. Do not change Django data or add hardcoded benefits to production frontend.

TDD: added native simulator checklist regression and frontend API-metadata/host-scope regressions before implementation. Igor vault paths unavailable; this task note and a new knowledge-base inbox draft preserve findings. Frontend regression first failed for the absent resolver; native regression first failed for missing fixture benefits. After implementation, 113 frontend tests/build and two native fixture/quota tests passed. Original Simulator Purchases build also passed for installation under the original bundle ID.

Native fixture Premium catalog/API now use one includes array with Enhanced App Security and Privacy proxy; Basic includes Privacy proxy. Frontend a57af2d deployed to testrun:8084, public entry index-84d27490.js, local embed hooks preserved. Installed original xabber.ios, entered the authorized test password at the existing security check, reopened cabinet: both features visible, 103.00 GiB and paid-through date unchanged. Proof: services-ui docs/testing/artifacts/payment-source-20261128/ios-account-benefits-parity.jpg. No purchase/restore/reset/production account data mutation. Hosted-test app removed; caches retained; app left on Home for Andrew.

Igor vault paths remain unavailable. Task note and knowledge-base inbox/2026-11-29-ios-account-benefits-parity.md contain findings and verification. Live native App Store storage mapping remains a separate task, unaffected by these display metadata changes.
