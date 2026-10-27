# Simulator storage upgrades — 2026-10-28

Owner: business logic. Affected areas: UIKit, cabinet bridge, frontend, tests.

The user requested simulated storage tiers matching the web cabinet, testable from both app and cabinet. Reference intake: local xabber-knowledge architecture/services/xabber-services-api.md, inbox/services/2026-10-22-dxs-gallery-quantity-and-declined-payments.md; public DXS storage catalog; cabinet demo-catalog.json and priceTotal implementation. Igor-specific vault roots remain absent on this Mac, so this task/decision/handoff record is maintained in repository docs.

The public catalog contains +3/+50/+100 GB and custom from 101 GB. Its Yearly rows currently report period=monthly; the simulator intentionally uses the cabinet fixture's monthly/yearly periods and graduated UI pricing. The knowledge-base note records a real backend quantity/provisioning bug and a different Stripe volume-charge outcome; the simulator exercises the intended cabinet UI contract and does not claim either backend issue is fixed.

Implementation: simulator-only storage model/catalog, dynamically generated local StoreKit storage group/SKUs, latest-transaction ordering, Premium/billing-period guards, native Cloud Storage entry and UIKit picker, trusted-main-frame simulatorStorageQuote reply action, cabinet checkout and upgrade links gated by the debug host flag. Premium chooser filters out storage products. Native gallery limits remain untouched and local allowance is separately labelled.

Verification: TDD began with native missing-member failures and frontend missing-module failures. 24 focused XCTest cases passed under Simulator Purchases, including the final transaction-ordering and StoreKit reconstruction assertions, plus a further focused StoreKit restoration test. 57 frontend tests and Vite production build passed. Repeated build/test only followed added transaction-restoration/ordering coverage. Generated test results/logs are disposable; stable .codex-xcode caches preserved. Unrelated RealmMigrations.swift changes excluded from staging.

Handoff: frontend fa5f17b pushed to GitHub codex/ios-storekit-cabinet (verified by ls-remote). User confirmed deployment to 8084 and Mac unlock. Served AppleStoragePurchaseFlow.vue contains the simulatorStorageQuote checkout. Native app built and launched. First live cabinet opening stalled on a blank WebView. Native UI check found the simulator_storage data-source key had no rendering case, producing a blank row; a cell-rendering regression test and fix are in progress. No real purchases or real entitlement writes performed.

Status: deployed and manually verified for the current separate-subscription simulator model.

## Live acceptance and row correction

The rendering regression test reproduced the missing native row (missing text, identifier and disclosure indicator); adding the simulator_storage cell case fixed it. All 25 focused native tests passed, including the new rendering test. Manual no-charge purchase sequence: native yearly Premium → native +50 GB yearly → 53 GB shown natively and in the cabinet → cabinet +100 GB yearly upgrade → 103 GB shown in the cabinet and the native Cloud Storage entry. Native real gallery still showed its unchanged 100 MiB allowance, separately from local test allowance. First cabinet open stalled blank; reopening recovered. The simulator is left with local yearly Premium and +100 GB storage (103 GB total).

## Subscription dependency decision still open

The user identified that Apple allows Premium and storage to be cancelled/renewed independently across groups. Current simulator behavior does not resolve that production business-model issue. Proposed next design: combined Premium+storage products in one subscription group; no user approval or implementation of that proposal yet. Do not represent this separate-group simulator test as production-ready dependency enforcement. Paid storage must not continue billing while inaccessible after Premium expiry.

## Product direction — independent subscriptions (2026-10-28)

The user explicitly rejected bundled plans. Keep Premium and storage as separate subscriptions and support their independent cancellation, expiry, renewal and restoration. Proposed entitlement rule: Premium is required to purchase/upgrade a storage add-on, but an already-paid add-on remains available after Premium expires. Premium benefits must not be inferred from storage ownership. Do not auto-cancel, auto-repurchase, delete files or silently hide a paid storage subscription.

An entitlement detail is awaiting the user's answer: after Premium expiry, should total storage be Basic allowance + paid add-on (recommended), retain 3 GB + add-on, or should paid storage confer Premium? This is a product decision; no implementation of that unconfirmed policy yet. Irrespective of that answer, the current simulator's Premium guard in storagePlan/API snapshots needs separation so active storage is still visible, restorable and manageable without Premium. Cabinet totalStorage already sums active base + add-ons, but its access/manage UI needs to distinguish storage ownership from eligibility to buy more. Real backend provisioning/Apple notifications must enforce the chosen rule independently of whether the app is running; local simulator changes alone do not implement production entitlements.

## Confirmed policy and implementation — 2026-10-28

The user selected Basic allowance + paid add-on after Premium expiry. The simulator now retains and restores independent storage and removes only Premium benefits/base quota. New storage purchase/upgrade eligibility remains Premium-only. Native management remains reachable with storage-only ownership, and cabinet display uses Basic + paid storage. Added simulator-only Expire Premium action to exercise the transition. Core expiry/restore test passed with the 26-case native suite; frontend 59 tests/build passed. The extended cancellation/renewal test also passed after awaiting the new signed StoreKit renewal transaction: cancelled Premium remains active until actual expiry, storage renews while Basic, and Premium can return yearly while storage stays monthly. Frontend 9922d08 was pushed and verified on GitHub; deployment requested for the live expiry screen check. Native implementation and automated acceptance are complete.

Production Services/backend code is not checked out here. docs/independent-apple-storage.md records the required backend notification/provisioning contract; this work is a local simulator implementation plus frontend handling, not a production gallery change. Earlier proposal to bundle plans and earlier requirement to keep Premium's cycle fixed while storage exists are superseded. Existing storage is independent of Premium's renewed billing cycle.

## Live independent-storage acceptance completed — 2026-10-28

9922d08 deployment verified. Purchased monthly Premium and +50 GB using no-charge Xcode sheets, then used Expire Premium. Cabinet changed from 53 GB Premium to Basic + 50 GB + 30 MiB, with Basic benefits and only $2/month recurring storage. Billing/Cloud Storage preserve the paid add-on and management; new storage tier choices are hidden without Premium. Cabinet Restore did not resurrect expired Premium. Native local storage management remained available with restore/manage controls. Apple's Subscriptions [Xcode] screen explicitly listed Storage Active and Premium Expired. Closed the sheet and left the simulator in this Basic+paid-storage state for inspection. No real funds or server provisioning changed. Implementation, automated tests and deployed simulator acceptance are complete; production backend enforcement remains the documented external handoff.
