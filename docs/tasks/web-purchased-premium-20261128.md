# Verify web-purchased Premium in iOS — 2026-11-28

Follow-up: the web-Premium recognition gap is fixed by [native cross-provider entitlements](web-premium-native-entitlements-20261128.md). This note retains the earlier investigation and UI checkpoint.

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

Completed investigation; native recognition defect reproduced. No entitlement
behavior fix implemented in this task.

- Normal Debug build and launch succeeded after the merge (153.8 seconds).
- It loaded the previously saved test20261116a account, so a separate simulator
  identity was configured in ignored local plists and build arguments:
  `xabber.ios.cabinetcheck20261128`, with its own App Group/keychain service.
  The ignored Info.plist keychain-group setting must also match the build's
  bundle identifier; otherwise the fresh app shows Passcode Lock/Internal error.
- The final isolated build and launch succeeded (17.6 seconds), with real DXS
  URLs and `XABBER_SIMULATOR_SERVICES=0`.
- Andrew explicitly approved the new EULA/User Conduct Policy; it was accepted.
  Signing in as test20261128 succeeded. DXS advertised its XMPP endpoint through
  SRV as xabber.dxs.xabber.com:6222; no temporary transport override was needed.
- Source review found that SubscribtionsManager.accountProductsRequestParameters
  filters `product__group=ios`, and activeIOSAccountProduct also requires the
  `ios` group. This can exclude a web-purchased product in the `basic` group
  from native Premium recognition. The native storage screen's Increase storage
  action still presented the Premium paywall for this paid account. Its inline
  upsell appears only when subscriptionPresentationState.hasActiveEntitlement
  is false. Do not conflate recognition of account capabilities with the strict
  owned-iOS rules for confirming a new StoreKit transaction.
- Cabinet runtime checks passed: annual Premium, 3 GB, filled stars, Unlimited
  history selected/available, unset recovery email warning, nested/root Back.
  Native gallery quota is available and settings displayed 3.22 GB. No upload
  boundary test or purchase through StoreKit was performed.
- Cabinet inconsistency: overview shows Add storage, but the destination says
  additional storage is not currently offered through the iOS App Store.
- Screen Lock was not enabled or changed in this check. The ignored DXS flavor
  config has required_touch_id_or_password=false, which hides its settings
  entry through PasscodeLockPolicy. The Security page exposed Privacy proxy.
  This configuration limitation is separate from web-entitlement recognition.
- During the session paid-through moved from 2027-11-28 to 2028-11-28. Django
  AccountProduct 65 confirmed the latter at 2026-11-28 08:34:56 UTC; quantity 1,
  status active and premium/Yearly price unchanged. No subscription mutation or
  clock advancement was submitted. Stripe invoice/clock evidence is still needed
  to assess whether this is a paid simulated renewal or premature extension.
- Successful simulator builds verify compilation of the merged app. No XCTest
  run was needed for the read-only runtime investigation. Evidence and the
  original baseline are saved in the Services UI repository at
  docs/testing/dxs-test20261128-subscription.md, including both overview images
  and the native paywall image.
- Simulator is left signed in on this account's cabinet overview. The previous
  app's account/storage and the old worktree's dirty files remain intact.
