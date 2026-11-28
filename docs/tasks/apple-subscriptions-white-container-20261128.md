# Apple subscriptions blank container — runtime verification, 2026-11-28

Status: investigated; no product-code change. Owner: cabinet/native presentation.

Andrew asked whether we hide the cabinet before calling Apple, and wants the current page kept underneath. The earlier conclusion was based on source and video; this follow-up attaches LLDB to the running original xabber.ios on iPhone 17 Pro/iOS 26 with local Xcode StoreKit purchases.

Static checks: manageSubscriptions at XabberAccountWebViewController.swift calls AppStore.showManageSubscriptions(in:) directly. Its only webView.isHidden assignments are error handlers (embeddedError and didFailProvisionalNavigation), not management presentation. XabberAccountWebViewController and both base-controller disappearance methods do not hide/remove cabinet content. The frontend guard holds the current Account route until the native promise resolves; Account.vue keeps existing content during refresh when account exists.

Runtime checks: before the management call and while the system sheet was open, the same WKWebView remained attached to its original UIWindow, isHidden=NO, alpha=1. Original XabberAccountWebViewController remained in its navigation hierarchy in appeared state. No custom Billing controller or blank wrapper was pushed.

A symbolic breakpoint on UIViewController.presentViewController:animated:completion: caught StoreKit's SKRemoteEngagementPresentationWindow and SKEngagementRemoteViewTask presenting StoreKit.SKRemoteEngagementContainerViewController, then SKRemoteEngagementPresenterViewController. The container lives in its own SKRemoteEngagementPresentationWindow, uses a system form-sheet presentation, and hosts the remote subscription interface over full screen. Thus the visible blank stage is the StoreKit-owned presentation covering the retained cabinet, not our webview being hidden. These private class names were inspected read-only in LLDB, never referenced or modified by product code.

Observed current test runtime only: this does not prove identical timing or appearance on real devices/App Store sandbox. No public StoreKit loading/presentation hook is available in the local SDK. No private system-view manipulation, visual masking or global animation changes were introduced. Cancel dismissed the system layers and returned to the same Premium Home, with white header and 3.00 GiB. Debug breakpoints deleted and debugger detached; app left on Home.

Verification: nine existing frontend native-subscriptions navigation regressions passed. No native rebuild or cabinet redeployment required because runtime code is unchanged. Igor vault paths unavailable; this task note and a new knowledge-base inbox draft retain the findings.
