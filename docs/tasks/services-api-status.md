# Services API status migration — 2026-10-28

Owner: business logic; affected area: subscription tests and cabinet integration.

Redmine issue 89117 standardized AccountProduct/ServerProduct status to lowercase `new`, `active`, `suspended`, `disabled`. Live read-only cabinet diagnostics showed `status=2` returns HTTP 200 with an empty array while `status=active` returns owned services. Frontend fix af0fa5d is pushed to GitHub branch codex/ios-storekit-cabinet for deployment.

Native accountProductsRequestParameters now sends `status=active`, preserving product__group=ios. The existing parser already handles lowercase status while retaining numeric/uppercase compatibility; no purchase, receipt, auth, or simulator entitlement behavior changes.

Regression: updated the request contract test first and observed its expected failure (nil string versus active). Updated the account-scoped entitlement response test to use canonical lowercase active. Both focused XCTest cases passed and built the affected app. The response test must run with XABBER_SIMULATOR_SERVICES=0 to exercise real Realm entitlements rather than the debug simulator store; an initial run with the simulator override enabled failed at the entitlement-store check, not parsing. No compiler errors in the passing run.

Canonical Igor knowledge/vault paths are unavailable on this Mac; reviewed the local xabber-knowledge Services API reference and recorded the task in repository docs instead. No credentials or API account changes are included.
