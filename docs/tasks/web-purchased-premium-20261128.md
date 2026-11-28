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
- Upstream merge applied without conflicts; verification pending.
- Existing dirty registration/Realm changes in xabber-ios-latest are preserved.
- Ignored local plists were copied to the isolated checkout; DXS auth/resource
  API and testrun:8084 cabinet hosts were checked without exposing secrets.
- Simulator: iPhone 17 Pro, iOS 26.0,
  C2B06B24-A1F5-4D37-A105-D2C62C869849.

## Investigation

In progress. Record runtime observations, relevant regressions and verification
here before completing the task.
