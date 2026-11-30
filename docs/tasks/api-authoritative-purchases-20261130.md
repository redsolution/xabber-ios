# Restore real Services data throughout iOS and the cabinet

Runtime data correction complete; end-to-end Sandbox purchase verification remains pending. Andrew explicitly rejects the local simulator account/catalog/entitlement/quota overrides. Only the payment processor may be simulated; all account state and quota must come from the real API. This supersedes the local allowance choices and task notes from earlier in this session, including cloud-storage-page-allowance-20261130.md.

Owner: subscriptions orchestration; affected: native account/Settings/Gallery UI, cabinet API transport and Apple checkout. Preserve current account, real credentials, API data and server upload enforcement. Do not turn local StoreKit transactions into client-side Premium or quota. No resets, cancellation, or automatic new purchase during this correction.

Audit found local replacements in ServicesPurchaseService dependencies, SubscribtionsManager catalog/account-products/transaction/presentation paths, the embedded simulatorAPI bridge, cabinet Axios adapter and local purchase controls, Settings quota overrides and the native simulator-only storage screen. Remove these runtime paths and their misleading test fixtures. Keep compact summary formatting and unrelated cabinet presentation improvements.

Backend inspection: the current DXS API exposes Apple's signed server-notification webhook, but no client receipt/transaction ingestion endpoint. Xcode StoreKit transactions are locally signed and do not produce Apple server notifications. Apple's sandbox is the existing end-to-end test path: no charges, real App Store server notifications and real API fulfillment. Do not introduce unsigned synthetic webhook delivery or weaken validation. Any remaining backend integration blocker must be reported explicitly.

TDD begins with an HTTP transport regression proving a legacy native simulator flag cannot replace account API responses, and an entitlement regression making a successful empty account-products response withdraw locally cached grants. Igor's vault paths are unavailable; this task and a corrected knowledge inbox draft preserve the cross-platform contract.

## Implementation and verification

Removed the native local Services backend and synthetic StoreKit catalog, local grant/quota shortcuts, simulatorAPI bridge and local storage screen. ServicesPurchaseService always uses its real API-backed dependencies. A verified StoreKit transaction initiates real API reconciliation; it no longer saves an optimistic local entitlement. Revoked/expired transactions reconcile the API as well. Successful empty/suspended account-products responses withdraw stale local grants, while malformed/network failures preserve last known API state. Confirmation requires the exact owned Apple product from the API.

The cabinet removes the Axios simulator adapter and local mutation banner. Legacy host flags cannot divert requests, and a native host cannot activate the standalone demo adapter. The HTTP regression first reproduced the fabricated response and then passed against a real test HTTP endpoint. Apple storage checkout requires joined API/native offers, account binding, source eligibility and API confirmation; synthetic SKUs and arbitrary amounts are rejected.

Frontend: 112 tests and production build pass. Runtime commit 5b751dd was pushed to GitHub and atomically deployed to testrun:8084. The public entry is index-6ad9adcb.js; no simulatorAPI action/local account banner remains. Server-local main/embed/vite files were hash-checked unchanged. Rollback build is preserved on the server.

Native: the API-withdrawal regression failed first, then the focused selection passed 200 tests with zero skips. The original registered xabber.ios app built successfully and was installed with account data preserved. Verified the legacy keychain group in Info.plist and the embedded simulator entitlement section. The old per-bundle StoreKitTest configuration was moved to a private backup, and storekitd restarted; logs now show the real amp-api.sandbox.apple.com catalog. No purchase, restore, cancellation or real API entitlement edit was performed.

After the credential prompt described in [the separate investigation](security-check-missing-credential-20261130.md), the real test account shows Free/Basic and 300 MiB in Settings, cabinet and native Gallery, with no decimals in compact readouts. [Cabinet proof](../testing/artifacts/api-authority-20261130/cabinet-basic-300mib.jpg), [Gallery proof](../testing/artifacts/api-authority-20261130/native-gallery-300mib.jpg). Native Premium offers load actual StoreKit $5/month and $50/year prices. Earlier apparent 103 GiB/Premium status was local simulation and is not API fulfillment evidence.

## Remaining integration verification

A real no-charge Apple Sandbox purchase and DXS provisioning remain unverified. Andrew says Igor previously integrated it and may have the organization’s Sandbox Apple Account; that account's one-time sign-in is needed. No Apple developer password is needed in Xabber. DXS storage product responses currently have Stripe price IDs; registered Apple storage SKU mappings remain to be provided/verified. No fabricated replacement is used for either prerequisite.

Final focused native verification: 200 tests passed, zero failures/skips, including API withdrawal, account scoping, payment pending/confirmation behavior and Gallery quota refresh. Unit tests use isolated fixtures; runtime account views use real HTTP APIs. No authentication implementation was changed for the Security check investigation.

Andrew deferred Sandbox access on 2026-11-30 because Apple's verification devices are in the office. No Sandbox login or purchase attempt will be made in this session. The API-backed build and deployment are ready; end-to-end purchase fulfillment and Apple storage SKU mapping remain explicit follow-ups.

Test isolation correction: the earlier test calls supplied session app-launch env rather than test_sim.testRunnerEnv. Functional assertions passed, but those calls did not establish Keychain isolation and could clear the real app's credentials. The final isolation check uses explicit testRunnerEnv flags and includes HostedCredentialIsolationTests; see the Security check task for the reproduced prompt and corrected invocation.

Correctly isolated final verification: 210 selected tests passed, zero failures/skips, including the actual-process credential isolation regression. Cold launch afterward retained the real device secret and did not request the password. The installed API-only build is 830987f0; the follow-up change is test-workflow guidance and investigation documentation only.

## Office follow-up: real Sandbox sign-in

Andrew subsequently regained App Store Connect access and created a new tester, confirmed in the organization's Sandbox list. Its sign-in on the iOS 26.0 Simulator failed repeatedly: HTTP 503 with an HTML response during SRP authentication, and on a progressed attempt HTTP 401 at the Sandbox authentication endpoint. No purchase or DXS entitlement mutation resulted. These observations supersede the earlier deferred-access paragraph; credentials are not stored in this task record.

[Apple DTS's guidance](https://developer.apple.com/forums/thread/768966) distinguishes fetching Sandbox catalog information in Simulator from completing purchases on a physical device. The next end-to-end test must use a physical iPhone with the registered development-signed build and the new Sandbox tester, followed by real API/Gallery reconciliation. Do not restore local grants or unsigned webhooks as a workaround. The Mac currently remembers an unavailable iPhone 12 mini; physical device connection is pending. A valid local Apple Development signing identity is present, but device provisioning and install remain unverified.

Andrew then reported that Igor also cannot sign into Sandbox on a physical device. Therefore the Simulator limitation is not an established cause of the authentication failures, and changing hardware is not a confirmed login fix. Apple's live Developer System Status feed lists no current App Store Sandbox incident at the time checked; that does not rule out an unreported or regional problem. A comparison of physical-device sign-in over office Wi-Fi versus cellular, with the same account and app, remains the next diagnostic. Do not change API fulfillment or password handling based on the current 503 evidence alone.

Wireless preparation: CoreDevice reports the remembered iPhone 12 mini as already paired, Developer Mode enabled, but its tunnel unavailable and last successful connection in August. Once powered on and reachable on the Mac's local network, try the existing wireless pairing before requesting another USB connection. Cached device details are not proof of a live connection.
