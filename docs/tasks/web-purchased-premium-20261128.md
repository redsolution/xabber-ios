# Verify web-purchased Premium in iOS — 2026-11-28

Owner: business logic; affected areas: UIKit, cabinet integration, tests.

The Igor-specific knowledge/vault directories referenced by AGENTS.md do not
exist on this Mac. This task note is the local investigation/handoff record,
following the existing services-cabinet-integration.md convention. Reference
intake used the local xabber-knowledge Services/iOS notes and the cabinet's
docs/testing/dxs-test20261128-subscription.md control snapshot.

## Target

- Account: `test20261128@dxs.xabber.com`, first-party.
- A clean first annual Premium purchase was made through the web on 2026-11-28.
- Cabinet and Django baseline: paid through 2027-11-28; AccountProduct 65,
  product premium, price Yearly, status active, quantity 1.
- Verify recognition of that existing entitlement, not a second purchase.
- Check cabinet summary, storage, message retention and native Premium gates.
- Use real DXS services, without XABBER_SIMULATOR_SERVICES.
- Do not put the account password, service bearer or configuration keys in notes.

## Checkout and environment

- Existing cabinet branch: codex/services-cabinet-integration at e7a7e20d.
- Latest develop: c57b38ab (2026-11-26).
- Isolated worktree/branch: xabber-ios-cabinet-20261128 /
  codex/ios-web-premium-check-20261128.
- Upstream merge applied without conflicts and committed as `eb3f8827`.
- Existing dirty registration/Realm changes in xabber-ios-latest are preserved.
- Ignored local plists were copied to the isolated checkout; DXS auth/resource
  API and testrun:8084 cabinet hosts were checked without exposing secrets.
- Simulator: iPhone 17 Pro, iOS 26.0,
  C2B06B24-A1F5-4D37-A105-D2C62C869849.

## Investigation

In progress; live sign-in awaits EULA confirmation.

- Normal Debug build and launch succeeded after the merge (153.8 seconds).
- It loaded the previously saved test20261116a account, so a separate simulator
  identity was configured in ignored local plists and build arguments:
  `xabber.ios.cabinetcheck20261128`, with its own App Group/keychain service.
  The ignored Info.plist keychain-group setting must also match the build's
  bundle identifier; otherwise the fresh app shows Passcode Lock/Internal error.
- The final isolated build and launch succeeded (17.6 seconds), with real DXS
  URLs and `XABBER_SIMULATOR_SERVICES=0`.
- Tapping Connect existing account displayed the new End User License Agreement
  and User Conduct Policy. Andrew was asked for explicit confirmation before
  accepting. The test account has not yet been signed in on this app.
- Source review found that SubscribtionsManager.accountProductsRequestParameters
  filters `product__group=ios`, and activeIOSAccountProduct also requires the
  `ios` group. This can exclude a web-purchased product in the `basic` group
  from native Premium recognition. Verify the cabinet and native gates live;
  do not conflate this with StoreKit purchase-confirmation rules.
- No app behavior fix has been implemented; no XCTest run yet. Successful
  simulator builds verify compilation of the merged app.
