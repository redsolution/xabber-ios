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
