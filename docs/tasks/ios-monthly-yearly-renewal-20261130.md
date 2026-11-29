# Monthly to yearly renewal: investigation

Status: investigation complete; native presentation fix remains open. Owner: subscriptions business logic and Premium UI. No runtime code, purchases, renewal preferences or test clocks changed.

Andrew changed Premium from monthly to yearly and asks whether the future start date is expected. In the existing test installation for test202611281@dxs.xabber.com, the system **Edit Subscription [Xcode]** sheet shows the yearly plan checked, **Starting 29 Dec 2026**, and says the current subscription remains accessible until 29 Dec 2026. Its parent sheet shows the same next billing date. This is local Xcode StoreKit testing, not proof of App Store sandbox or production fulfillment.

The StoreKit configuration places monthly and yearly in the same group and level (`groupNumber: 1`), with P1M/P1Y durations. Apple defines an equivalent-level change with a different duration as a crossgrade that takes effect at the next renewal. Current monthly access therefore continues until 29 Dec 2026; the annual period is scheduled to start then. A successful annual renewal would cover the following year. Scheduling the switch alone does not mean that year has already been paid.

Sources: [Apple subscription changes](https://developer.apple.com/app-store/subscriptions/) and [StoreKit autoRenewPreference](https://developer.apple.com/documentation/storekit/product/subscriptioninfo/renewalinfo/autorenewpreference).

The native Premium page has a separate confirmed information gap. `SimulatorSubscriptionStore.presentation(jid:)` always returns nil scheduled product and date. The live `subscriptionPresentationState` accepts scheduled data from callers but defaults to nil. No Swift source currently reads StoreKit `renewalInfo` or `autoRenewPreference`. The controller has scheduled-row UI, but `selectedAction()` considers only the active product, so it can offer the already-scheduled yearly change again.

Follow-up: read verified account-scoped renewal information, retain the current monthly entitlement until it expires, expose the scheduled product and effective date, and suppress a duplicate purchase/change action for that scheduled selection. Refresh on return from Apple's management sheet. Cover scheduled changes, replacing/reversing the preference, cancellation, account isolation and effective renewal with focused XCTest before implementation.

Verification: read-only simulator inspection, StoreKit configuration/source review and official Apple documentation. No rebuild or test run was needed for this documentation-only investigation. Igor's vault paths are unavailable on this Mac; this record and the knowledge inbox draft preserve the handoff.
