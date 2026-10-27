# Services cabinet and native purchases — 2026-10-27

## Scope and decisions

Owner: business logic; affected areas: UIKit, web cabinet, tests. This note is the local task/handoff record because the Igor-specific knowledge/vault directories in AGENTS.md are unavailable on this Mac. Reference intake used the local `~/Projects/xabber-knowledge` Services API and August 26 personal-account client integration notes, plus the earlier **Xabber Services UI** conversation.

The agreed product behavior has two entry points: the cabinet and native app screens. Both use `ServicesPurchaseService` and capture the JID before authorization or purchase begins. They reuse `SubscribtionsManager.appAccountToken(for:)`; Services account UUIDs are not substituted for the existing StoreKit account marker.

Upstream `origin/codex/omemo-xabbercryptoswift` at `750b5a38` was merged into the existing design work on `codex/services-cabinet-integration`. The native iPad close button and history updates remain. Merge adaptations retain the wide, compressible title pills and use the updated wallpaper reload API. The existing local Realm migration guard remains separate and uncommitted; its backup stash is retained.

## Deployment settings

The user supplied the test frontend `https://testrun.xabber.com:8084/` and confirmed its API is `https://api.dxs.xabber.com/`. Local ignored configuration was updated:

- `common_config.plist`: cabinet URL, Services auth issuer/API root, account support enabled.
- `subscribtions_secret.plist`: resource API `https://api.dxs.xabber.com/api/v1/`.

No configuration secrets are committed. Other installations must configure the matching issuer and subscription resource API explicitly. Do not accidentally send DXS authorization tokens to the production Services resource API.

## Existing cabinet handoff (current implementation)

The user clarified that the running cabinet must be embedded unchanged. No SSH access, server deployment, or frontend update is required. The earlier companion frontend adapter on `codex/ios-cabinet-integration` is experimental and is not required for opening the cabinet.

Reference implementation: `~/Projects/xabber-web/src/accounts.js`, `initServiceAuth`, `openXabberAccountSettings`, `handleServiceMessage`, and `frameBackToMenu`.

1. Obtain the Services JWT through the existing HTTP code-request / XMPP HTTP-auth IQ / HTTP confirmation flow. Reuse a valid cached token for the captured account.
2. Load the configured cabinet HTTPS URL in the main WKWebView, with `platform=ios` before the hash.
3. A document-start, main-frame-only adapter supplies a self opener so the unchanged cabinet can select its host window, just as it selects `window.opener` or `window.parent` in the web client.
4. Handle `REQUEST_TOKEN` and answer `TOKEN_RESPONSE` with the Services token, account color and platform. Validate the exact configured HTTPS origin (including port), main frame, and message source. Tokens are not injected into localStorage or put in the URL; the cabinet's own auth module stores the response.
5. Forward `BREADCRUMBS` to the native title/back control and send `BREADCRUMBS_BACK` when navigating within the cabinet.
6. On `ACCOUNT_UNAUTHORIZED`, clear and renew the captured account's token once and reload. On `ACCOUNT_DELETED`, clear the token and return to settings. Failed renewal cannot loop indefinitely.

The versioned-handshake compatibility gate from the first implementation was removed. The cabinet remains a top-level document to avoid third-party iframe storage restrictions in WebKit. Native message handlers use a weak proxy.

## Payment semantics and limits

- Native Premium uses the account-bound StoreKit service. The currently deployed cabinet retains its existing payment UI; opening/authenticating it does not require a new payment adapter.
- The catalog is the existing iOS backend catalog intersected with available auto-renewing StoreKit products. Prices come from StoreKit, not Stripe arithmetic.
- Cancellation, pending approval, failure, an in-progress operation, and backend confirmation are distinct outcomes.
- Apple success alone is not backend confirmation. Only a fresh successful account-products response, an owned active iOS entitlement, and the exact StoreKit product ID confirm the purchase. Local cached entitlements and shared plans cannot do so.
- Unresolved attempts are recorded per JID across controller/service recreation and app restarts. Reopening cannot issue another charge while that attempt is awaiting confirmation. Restore and transaction updates keep the original deterministic account binding.
- Backend App Store notification/entitlement processing remains the existing server contract; this change does not invent a receipt endpoint or mark an unconfirmed purchase active in the cabinet.
- The existing iOS catalog adapter supports Premium. Arbitrary storage quantities and Stripe plugin purchases do not have an equivalent native catalog contract here. The native cabinet explicitly reports storage add-ons unavailable rather than charging through Stripe or fabricating product identifiers.

## Verification

- iPhone 17 Pro / iOS 26: 59 focused tests passed (account-products authentication, cabinet integration, navigation state, title glass).
- iPad Pro 11-inch M4 / iOS 26: 39 focused tests passed (cabinet integration, authentication, native close navigation, title glass, glass style).
- Companion Services UI: Node tests and production Vite build passed; see its `NATIVE_IOS_INTEGRATION.md` for the final web test count and deployment instructions.
- These test actions compiled and signed the affected iOS targets. Test storage and account auto-connect were isolated.
- Current embed follow-up: 12 focused cabinet/auth policy tests passed and the normal app build succeeded. Live simulator validation is recorded below. No server changes or real payments were performed.
- Native payment acceptance remains separate: use Apple sandbox to validate purchase/cancel/pending/restore with the matching backend notifications. The existing cabinet is not claimed to have StoreKit purchase buttons merely because it is embedded.

## Existing-cabinet live validation

The normal `xabber.ios` app was built, installed and launched on iPhone 17 Pro / iOS 26 with the saved Igor account. Settings → Xabber Account loaded the unchanged `https://testrun.xabber.com:8084/` frontend. Its native navigation title changed to Account through the breadcrumb exchange; the token response reached the cabinet without a separate web login. After transient account-loading errors, the cabinet routed to **Confirm Account Creation**. HTTP-status-only diagnostics recorded 404 responses; no tokens or response bodies were logged. The public iOS catalog returned 200 and the API preflight allowed the cabinet origin.

The simulator is left on Confirm Account Creation. Create account was not pressed, and no agreement or payment was accepted. The host changes passed 12 focused tests; the final normal simulator app build succeeded. The account color key is forwarded from AccountColorManager, as in the web client's token response. No SSH access or server changes were needed.

## Account confirmation follow-up

The user authorized confirming/creating a test Services account. On reopening the cabinet, its API requests initially failed intermittently, then the existing account overview loaded successfully for `igor.boldin@xmppdev01.xabber.com`: Basic plan, 30 MB cloud storage, Safe Link Relay and Basic Support. The live screen shows Cloud storage, Billing, Message history and Recovery email. No Create account action was needed or submitted, no new XMPP identity was created, and no payment was initiated. The iPhone simulator is left on this functioning overview for user testing. This supersedes the earlier observation that the cabinet was left at account confirmation.

## Redeployed iOS header check

Verified the deployed header-only frontend change in the running iPhone simulator. Opened Xabber Account again from Settings and reached Igor's Basic / 30 MB overview. The cabinet's header, hamburger and back arrow are hidden; the native header remains. Opened Billing: native title changed to Billing, no duplicate web header, and native Back returned to Account. No purchases were initiated.

Remaining app navigation defect reproduced: after Account → Billing → native Back → Account, pressing Back at Account follows WKWebView history to Billing instead of returning to Settings. The current root handler falls through to `webView.goBack()` whenever browser history exists. Header hiding does not fix this. Reopening loaded successfully in this run but took tens of seconds; the pre-existing failed-load screen was present at the start, so reopening reliability is not considered resolved. Left the simulator on Account overview. No application code was changed during this verification.

## Intermittent account-read diagnosis and frontend recovery

Focused on loading only at the user's request; the root Back/history loop is unchanged. Simulator WebKit logs showed TLS termination (`NSURLErrorDomain -1200`, SSL `-9816`) alongside XHR status 0; public API catalogs returned HTTP 200 from the host. The frontend previously treated any failed required read as immediate total refresh failure. It also incorrectly mapped a 404 from any catalog/subscription read to account creation.

Frontend branch `codex/cabinet-account-loading` in `~/Projects/xabber-services-ui`, commit `8f0af51`, adds bounded safe-read recovery: three GET attempts, 10-second timeout per attempt, 400/1200 ms backoff, retries limited to transport/timeouts/502/503/504, and stage-specific missing-account detection. No financial mutation is repeated, TLS checks are unchanged, and stale data is not promoted to fresh confirmation. 46 Node tests and the production build passed, including a real Axios fixture that closes two initial connections. The new frontend must be deployed on 8084 before live iOS acceptance can be run. No Swift/navigation code changed in this task. See the frontend's ACCOUNT_LOADING.md for exact limits and rollout instructions.

### Live verification after 8084 redeployment — 2026-10-27

Confirmed the served account-loading module includes bounded retries (400/1200 ms delays, 10-second per-read timeout). Tested the installed iPhone 17 Pro simulator app using its saved Igor account: fresh app launch followed by two cabinet close/reopen cycles. All three reached the populated Account overview (Basic, 30 MB); no account-loading error appeared. The third opening was still loading at the first observation and completed by the next observation about 20 seconds later. This verifies these three attempts, not elimination of intermittent transport failures. The web header remains hidden. Left the app on the loaded Account overview. Nested-navigation root Back loop remains a separate known issue; no payment flow was exercised.

### Shared Apple purchase entry points — 2026-10-27

Frontend branch `codex/ios-storekit-cabinet` commit `7212b8d` connects the cabinet to the existing WK reply actions: catalog, purchase, refresh, restore, manageSubscriptions. The native Premium screen and cabinet both call ServicesPurchaseService.shared; no second StoreKit implementation was added. The frontend chooses its Apple checkout for platform=ios, displays native localized StoreKit prices, checks the reply account, distinguishes cancellation/approval/backend-pending states, and never automatically retries a purchase. Existing paid direct-billed or shared plans do not offer a duplicate Apple subscription. Stripe checkout remains unchanged for other platforms; iOS requests to Stripe payment endpoints are blocked. Unsupported Stripe storage add-ons are unavailable for purchase in iOS. Main.js is unchanged so the server embed hooks can be preserved during deployment.

Native title handling now starts with Xabber Account and accepts only breadcrumbs, eliminating the temporary build/document title. Added title fallback and shared native/cabinet busy-gate tests. All 14 ServicesCabinetIntegrationTests passed; the native target built successfully. Frontend: 51 Node tests and production build passed. No real purchase made.

The local ignored common_config.plist had support_subscribtions=false, hiding the Cloud Storage upgrade link. Enabled it locally and rebuilt/reinstalled. Verified Cloud Storage → Increase storage opens native Premium, showing the existing monthly/yearly offerings with a usable Subscribe button. The cabinet's Apple checkout requires deploying frontend commit 7212b8d to port 8084 before live verification. Full sandbox transaction, backend activation, renewal and restore remain unverified. See frontend IOS_PURCHASES.md for protocol and deployment details.

Manual native handoff check: tapped Subscribe from the native Premium screen. StoreKit presented the system “Sign in to Apple Account” prompt; cancelled without entering credentials. The app returned to the ready Subscribe state. No completed purchase, backend activation, or paid transaction is claimed. GitHub ls-remote verified frontend branch at 7212b8d298743c560f1e30fc9010ac3a4eb03acf.

### Post-deployment Apple cabinet check — 2026-10-27

The served PurchaseFlow.vue was retrieved successfully and contains ApplePurchaseFlow/isIOSCabinet, confirming the new checkout selector is deployed. Live simulator test could not reach checkout: two cabinet openings and a fresh process launch remained blank below the native Xabber Account header. WebKit networking reported two NSURLError -1200 failures in the sampled interval. Subsequent independent requests from the Mac to /, /src/main.js, /src/components/ApplePurchaseFlow.vue and /src/services/apple-purchases.mjs all timed out during TLS handshake (15-second limit); curl also timed out during SSL negotiation. This demonstrates a current connection-path failure before checkout, not a proven frontend or server defect. The title stayed stable. No purchase button was reached from the deployed cabinet and no payment was made. Native Cloud Storage StoreKit handoff was verified in the preceding run; deployed web handoff remains unverified until HTTPS requests work again.

### Successful deployed Apple handoff recheck — 2026-10-27

Connections recovered on the user's next recheck. An initial root request returned 404, then root/index/main.js returned 200; the DXS iOS product API also returned 200. Reopened the cabinet in the existing iPhone simulator: Account loaded, Upgrade to Premium opened the deployed ApplePurchaseFlow, which displayed native Premium Plan monthly ($5.00) and yearly ($50.00) options. Tapped Subscribe with Apple for the monthly option: the system Sign in to Apple Account prompt appeared. Cancelled without credentials or purchase. The cabinet displayed “Purchase cancelled. No new subscription was activated.” and re-enabled Subscribe. Thus both native Cloud Storage and deployed cabinet entry points have reached Apple's flow, and cabinet cancellation recovery is verified. Full sandbox purchase, backend activation, restore and renewal remain unverified. The earlier TLS failure was intermittent; this successful run does not establish its root cause or permanent resolution.

### Cabinet Back loop fix — 2026-10-27

Removed the WKWebView.goBack fallback from the native Back button. Nested breadcrumbs still send BREADCRUMBS_BACK; root/loading/error pages pop the cabinet to Settings regardless of browser history. Disabled WKWebView history-swipe navigation. The native pop gesture is gated by breadcrumb depth while this controller is visible and restored when leaving it, so stale browser history no longer disables the root exit gesture.

Added a controller regression test with an actual navigation stack and a history-capable WKWebView spy. It failed against the prior implementation (history Back called, controller not popped) and passed after the change. All 15 focused ServicesCabinetIntegrationTests passed; test action built and installed the app. Relaunched the updated simulator app. Live nested/root navigation verification was interrupted by concurrent simulator interaction that opened Apple's sign-in prompt; left that prompt untouched. No frontend deployment is needed for this native fix. Unrelated Realm migration and cached build files remain unchanged/uncommitted.

### Interrupted Apple sign-in recovery and retired Manage Plan — 2026-10-27

User confirmed root Back works, but Subscribe's breadcrumb chain still exposed the retired ManagePlan screen. Frontend Subscribe now has Account → Subscribe breadcrumbs; legacy ManagePlan redirects to modern Billing, and legacy CancelPlan redirects to Billing's confirmation route. Frontend commit 62ed163 on codex/ios-storekit-cabinet was pushed and verified on GitHub. Main.js remains unchanged.

Found a persisted yearly purchase marker for the saved Igor account. The previous service recorded an attempt before opening Apple but only removed it after an explicit cancellation/failure or backend activation. A terminated/interrupted attempt could therefore block every subsequent attempt. The service now records phase (started/approval/confirmation), checks backend activation, and re-delivers matching verified unfinished/latest Apple transactions through the existing manager. Queued Apple payments, unverified or other-account transactions and known approval/completed phases retain the guard. A start-only or legacy marker with no matching Apple transaction/queue entry can return readyToRetry and clear the stale marker. It does not automatically start another purchase. Native and web callers share the same gate; status checks cannot clear a still-running purchase, and the frontend explains finishing/cancelling Apple's dialog or restarting after a lost reply. The existing pending marker has not been manually erased.

Added native regressions for a restart with no Apple transaction, retained real/unknown transaction states, approval/confirmation phases, durable markers after recovering a transaction, and refresh while a purchase is active. All 19 focused native tests passed; the test action built/installed the native app. Relaunched the updated app. Frontend: 54 tests and production build passed, including route-table and new result-state coverage. Full live recovery and revised breadcrumbs await deployment of 62ed163 to port 8084. No purchase performed or payment success claimed.

### Live recovery acceptance after 62ed163 deployment — 2026-10-27

Opened the deployed cabinet in the updated iPhone app and confirmed the pre-existing yearly purchase marker remained before the check (no manual clearing). Opened Upgrade to Premium. With that marker present, the first Subscribe action ran native reconciliation instead of starting a payment. The cabinet returned “No completed purchase was found. You can try subscribing again.” and enabled Subscribe; no Apple payment/sign-in sheet opened. Read-only inspection then found zero pending-purchase/pending-phase markers. Did not tap Subscribe again after recovery.

Verified native Back from Subscribe returns directly to the populated Xabber Account overview, without the retired Manage Plan page. A second Back returned to Settings (Xabber Account button visible), without cycling through WebView history. This completes live acceptance for the reported stale-attempt and old-plan navigation regressions. No purchase was made; actual paid/sandbox transaction activation remains a separate test.

### Local StoreKit and debug service — 2026-10-27

Implemented the explicit Simulator Purchases mode, bundled monthly/yearly local StoreKit configuration, isolated per-account simulator entitlement store and local cabinet API adapter. Native and web flows share ServicesPurchaseService's simulator dependencies. Native entitlement/catalog refreshes use local data in this mode; Xcode transactions are accepted only into the debug store and never sent as server receipts. Real entitlement Realm rows and real subscriptions are untouched. Release/device builds cannot enable the local service; the test resource is excluded from Release. See simulator-purchases.md for launch/reset/isolation instructions.

First standalone attempt revealed SKTestSession aborts if Apple's XCTest framework cannot be loaded. Fixed the launch environment to include the developer framework path, added a fail-closed runtime guard, and provided tools/run_simulator_purchases.sh plus a dedicated shared Xcode scheme. Default Debug/Release launch behavior remains unchanged.

Frontend adapter commit 174dfe1 was pushed to GitHub and verified live in the cabinet (test banner/reset control present). Frontend 55 tests/build passed. Normal Debug focused suite: 21 cases, 20 passed and the simulator-only purchase case intentionally skipped. Dedicated Simulator Purchases actual StoreKit round trip passed, then passed again after final runtime guard changes. Launcher shell syntax checked.

Manual acceptance: cabinet monthly purchase showed Xcode's explicit no-charge sheet, completed successfully, and displayed Premium/unlimited history/3 GB. Cabinet Reset purchases cleared the local plan. Native Cloud Storage → Increase storage → Premium then completed the local yearly purchase and displayed Subscription confirmed / You're Premium. No Apple sign-in or real payment occurred. Local StoreKit reset after the automated final test; relaunched the final build in interactive simulator mode for the user. Actual sandbox server validation and real gallery provisioning remain out of scope for local testing.

## Simulator storage tiers — 2026-10-28

Added +3/+50/+100 GB and custom 101–10,000 GB to local StoreKit testing. Native Cloud Storage and the cabinet share the same separate Premium/storage entitlements and purchase gate. Custom native quote replies are allowed only in the explicit DEBUG simulator mode and trusted main frame. Normal iOS storage checkout remains unavailable until production products/backend support exist. See docs/simulator-purchases.md and docs/tasks/simulator-storage-upgrades.md for behavior, pricing, verification and deployment handoff. Frontend GitHub commit fa5f17b awaits deployment to 8084; the native target builds and local transaction/restore tests pass. The latest test tier replaces the preceding storage grant without replacing Premium.

## Independent paid storage after Premium expiry — 2026-10-28

The user rejected bundles and confirmed Basic allowance + active paid add-on after Premium expiry. Implemented in local simulator state, catalog snapshots, restore/verification and native management; paid storage no longer implies Premium or disappears with it. Cabinet frontend 9922d08 retains storage-only ownership and adds a serialized debug Expire Premium action. 26 focused native tests plus the extended cancellation/renewal case passed; 59 frontend tests/build passed. Production backend notification/provisioning enforcement remains a separate handoff because the backend source is not available locally. See docs/independent-apple-storage.md for the contract.
