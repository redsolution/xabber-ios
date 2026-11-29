# Services connection lost after suspension — investigation

Status: fixed, tested and rebuilt in the original simulator installation. Andrew authorized implementation after the initial read-only investigation below.

Follow-up authorized by Andrew: implement recovery, add focused XCTest regressions before production code, rebuild the original simulator application, and verify the current account. Business/session handling owns the change; Settings presentation and account/XMPP lifecycle hooks are affected. The unavailable Igor vault is represented by this local task record and the knowledge inbox. Tests cover expired-link persistence, retry after network failure, foreground recovery, coalescing, account separation, and cancellation of late responses after explicit unlink.

The existing xabber.ios process was still running after about 28 hours. Settings showed the XMPP account test202611281@dxs.xabber.com but its Services button was disconnected. Native code remains at 9f488bc1. No account was removed during this investigation.

Relevant evidence:

- XabberAccountManager.token(for:now:) reads the stored expiry, clears both token and expiry when expired, posts authorizationDidChange, and returns nil. Existing AccountProductsAuthenticationTests explicitly expect that removal.
- SettingsViewController.refreshXabberAccountButtonStatus equates a usable token with connected status and immediately displays disconnected when none exists. viewWillAppear requests a token if needed; there is no app-foreground recovery/retry observer in this controller. A failed renewal leaves this displayed state until another explicit request.
- Simulator unified log at 2026-11-30 04:01:42.834 +05:00 contains ACCOUNT_API_AUTH event=code_request_completed outcome=network_error, Alamofire.AFError code 10. No successful exchange or additional auth request was present in the queried recent auth log. The diagnostic omits the underlying URLSession error, so it does not distinguish timeout, DNS, TLS or temporary network unavailability.
- Backend checkout has JWT_ACCESS_TOKEN_LIFETIME = one day in xabber_services/generic_settings.py. Native config targets api.dxs.xabber.com for both account and subscriptions APIs. An unauthenticated API catalog read from the Mac currently succeeds with HTTP 200; that does not prove simulator connectivity at the earlier failure.
- Local simulator StoreKit authorization returns its own local placeholder and does not renew the real Services access token. A working local purchase cabinet therefore does not prove that native Services authorization remains valid.

The evidence supports an expired/missing-token renewal failure and misleading disconnected presentation. The original stored expiry and token-clearing call are not logged, so the exact expiry time and whether expiry or a prior rejected token caused the clearing cannot be reconstructed from these logs. There is no evidence of a user logout, subscription expiry causing sign-out, or account deletion.

Required behavior: retain the user's linked-account intent separately from the short-lived access token; renew in the background using existing XMPP authorization on resume/reconnection; retry transient failure without requesting consent again; show reconnecting/offline rather than Connect Xabber account while renewal is pending. Do not continue sending expired access tokens. Explicit unlink/logout and terminal authorization rejection remain separate states. Add coverage for suspension past token expiry, first-renewal network failure, foreground/network recovery and account switching.

Verification: read-only source/config/log inspection and simulator screenshot. No app code, native build, credentials or test-purchase state changed. Debugger attachment timed out and the tool reports no active debug session; the original app process remains running. The Igor-path vault is absent on this Mac; this repo task note and a new xabber-knowledge inbox draft provide durable handoff instead.

## Implemented recovery

- A per-account keychain marker records linkage separately from the access token and its expiry. Existing tokens migrate that intent before expiry cleanup; previously verified Premium records can migrate already-cleared legacy state. An explicit unlink marker takes precedence over cached entitlement data.
- Expired/rejected credentials are still removed. Settings now shows Reconnecting for a linked account awaiting authorization; it does not call that state Connect Xabber account or silently replace Premium with Free.
- A shared coordinator coalesces concurrent authorization requests per account. Failed linked-account renewals retry at 2/5/15/30/60 seconds, capped at 60, only while active. Foreground, restored network paths, XMPP authentication and account-registry changes recover linked accounts immediately. A token-expiry timer also handles a foreground simulator whose process was suspended without a UIKit foreground transition.
- Both authorization HTTP steps have 15-second request timeouts. Network diagnostics report the underlying error domain/code without credentials. Existing IQ confirmation correlation and account matching remain in place.
- Explicit unlink/deletion cancels pending renewal and expiry timers. Late responses cannot restore a cancelled attempt, and automatic authentication respects the explicit-unlink marker. Successful explicit authorization can link again.

## Verification of the fix

Wrote regressions before production changes. The initial build failed because the new recovery APIs were absent. The first green run passed 38 tests. An additional explicit-unlink test then failed against automatic authentication; corrected that behavior and reran the focused suite: **87 passed, 0 failed, 4 skipped**. Coverage includes token expiry/migration, transient failure and retry, foreground/network recovery, coalescing, account isolation, explicit unlink/late responses, HTTP authorization races, Settings state, web-Premium recognition and cabinet integration. The four skips are local StoreKit-mutating integration cases that require the Simulator Purchases environment; the isolated auth tests deliberately did not enable those fixtures or make purchases.

The original Simulator Purchases application built successfully, with the existing xabber.ios bundle and legacy comma keychain group verified before installation. Backed up the previous binary/preferences privately; installation retained user data. The current test202611281 account returned to Premium Xabber Account without entering credentials. Verified a true home-screen/background/foreground round trip with the same PID and Premium status, then opened the current remote cabinet: Premium and 6 GiB remain present. No consent, purchase, reset, cancellation or account deletion was performed. One-day suspension/network failure is exercised by deterministic regression tests, rather than claiming another real day elapsed.

Proof: [Settings linked](../testing/artifacts/session-recovery-20261130/settings-linked.jpg), [cabinet retained](../testing/artifacts/session-recovery-20261130/cabinet-linked.jpg). The temporary hosted test app and disposable test/build result bundles are removed; Xcode caches are retained. No services-ui or server deployment is required for this native-only fix.
