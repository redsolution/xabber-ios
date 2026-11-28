# Native Premium entry and StoreKit environment — 2026-11-28

Complete for environment cleanup, native entry, rebuild/deployment and extra-app removal. Andrew's purchase attempt displayed Apple's **You're currently subscribed** alert with **Environment: Xcode** and an October 28 renewal date. He also requested Igor's existing native Premium offer screen as the cabinet upgrade entry, and removal of all extra simulator apps.

Owner: native UI / subscription integration, with the shared cabinet. Igor-specific vault paths are unavailable here; this task and a knowledge-base inbox correction preserve the work.

## Corrected environment diagnosis

The earlier registered-app build displayed SDK prices with `XABBER_SIMULATOR_SERVICES=0`, but that did not prove Apple's sandbox was active. Simulator storekitd logs explicitly showed `XcodeTest(...)` reading persisted per-bundle `Documents/Persistence/Octane/xabber.ios/Configuration.storekit` in its system app-group container. The application flag disables our adapter, not Apple's persisted test configuration or older transactions. A fresh DXS JID therefore did not imply a fresh Apple/Xcode purchase history. Live transaction acceptance already rejects `.xcode` outside explicit local simulator mode.

Dismissed the alert with OK. Stopped Xabber, moved only the persisted `Octane/xabber.ios` directory into the existing owner-only backup (no deletion), restarted this simulator's storekitd, and relaunched with local services disabled. Subsequent logs explicitly show **Sandbox** for bundle `xabber.ios`, a request to `amp-api.sandbox.apple.com/v1/catalog/us/in-app-purchasables`, and HTTP 200. No purchase, restore, cancellation or transaction reset was used to provision DXS.

This corrects the earlier environment classification in `registered-app-cabinet-build-20261128.md` and `storekit-catalog-probe-20261128.md`: the original-app price control alone was insufficient evidence of a sandbox catalog. Apple documents distinct [Xcode and sandbox environments](https://developer.apple.com/documentation/xcode/setting-up-storekit-testing-in-xcode).

## Native entry

The trusted WK bridge advertises `capabilities.premiumOffers`. `openPremiumOffers` authorizes the captured cabinet JID, rejects externally managed Premium and pushes Igor's existing `PremiumSubscribtionViewController` on the cabinet navigation stack. It does not select a SKU or initiate payment. Controller construction is shared with SubscribtionsPresenter, and purchases retain ServicesPurchaseService's account binding and busy gate.

Back emits `xabber-premium-offers-closed` with only the JID. The cabinet reloads authoritative account data and returns to the preceding route; closing the screen never confirms a purchase. Ordinary iOS upgrade routes open native offers automatically. Compact feature offers keep an explicit Upgrade button. Hosts without the capability retain inline Apple checkout; web/Stripe behavior is unchanged. The new action is protected by payment-source policy.

## Verification

- TDD: frontend tests first failed for missing helpers and the source guard, then all 84 tests and production build passed. Native tests first failed for the missing controller factory/close-event helper, then the focused integration selection passed: 30 passed, four explicit local StoreKit fixture tests skipped. After the live return check exposed contrast leakage, two focused header lifecycle/theme checks passed.
- Frontend `0330ab1` pushed to GitHub and deployed on testrun:8084. Server-local main.js/embed/vite hooks were hash-checked unchanged. Public entry `index-7c26a0a3.js` contains the new bridge contract.
- Current native branch built and installed as `xabber.ios`, with the saved fresh `test202611281@dxs.xabber.com` login intact. Manual cabinet Upgrade opened Igor's native Premium screen with monthly/yearly offers. Native Back returned to the refreshed Basic overview. Header restoration now runs after the pop transition and scopes navigation-bar contrast to the cabinet content theme, releasing the override on exit; the returned header was visibly white again.
- Removed the three temporary apps at Andrew's request: cabinetcheck, cabinetfree and codex-hosted-tests, including removing the host again after focused tests. Final installed-app inventory contains only `xabber.ios`.
- Final native simulator build succeeded without compiler/linker errors. Reopened native offers from the cabinet and checked the settled UI: monthly $5.00, yearly $50.00 and an enabled Subscribe button. Final storekitd logs still explicitly identify **Sandbox**. Left Igor's native offers open for Andrew. [Screenshot](../testing/artifacts/2026-11-28/native-premium-from-cabinet.jpg).

No final sandbox payment or DXS provisioning is claimed; Andrew will test the purchase himself.
