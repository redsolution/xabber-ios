# Services connection lost after suspension — investigation

Scope: explain Andrew's Connect Xabber account state on 2026-11-30, without signing in, changing credentials, resetting simulator purchases or rebuilding the app. Investigation completed; recovery behavior is not fixed in this task.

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
