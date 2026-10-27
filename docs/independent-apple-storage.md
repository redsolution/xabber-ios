# Independent Premium and storage subscriptions

Product decision confirmed by the user on 2026-10-28: retain separate Apple subscriptions. If Premium expires, effective allowance is **Basic allowance + all active paid storage grants**, without Premium's included 3 GB or other Premium benefits. No bundled plans.

## Entitlement contract

| Event | Effective Premium | Effective storage |
| --- | --- | --- |
| Disable Premium auto-renewal | Retain through paid-through date | Retain Premium allowance + active add-on |
| Premium actually expires/revokes | Remove Premium benefits | Basic allowance + active paid add-on |
| Storage renews while Premium is absent | Remains Basic | Extend the paid add-on independently |
| Restore with only active storage | Remains Basic | Restore Basic + paid add-on |
| Premium returns, possibly on a different cycle | Restore Premium benefits | Premium allowance + existing active add-on |
| Add-on expires/revokes | Unchanged | Remove only that add-on's allowance |

Buying or upgrading an add-on requires current Premium. Renewal, restoration, status checks and management of a subscription that was already purchased must not require Premium. Premium's renewal/cancellation/period must not silently cancel, hide or change a paid storage subscription. Users retain access to their existing stored data; changing allowance is not an instruction to delete files. Over-quota upload policy remains a server responsibility.

## Local implementation

SimulatorSubscriptionStore stores two independent grants; storagePlan no longer checks Premium and storageMegabytes adds to either 30 MiB Basic or 3072 MiB Premium. API snapshots retain active storage without an active Premium product, allowing the cabinet's existing base-plus-add-on quota calculation to use the Basic catalog product. Shared purchase verification, recovery and restoration accept active storage by its own product identifier. Only purchase/quote preparation checks Premium.

The native storage entry remains available on a Basic account with paid storage. Its management screen shows Basic + paid storage and Restore/Manage Apple controls; tier selection is hidden without Premium. The native gallery itself still reads real server quota, separately from the local test allowance. The cabinet preserves paid storage in overview/billing/storage and makes the upgrade prerequisite explicit. Its owned-storage test does not depend on Premium's current period.

The simulator-only Expire Premium action disables that transaction's auto-renewal and expires it in SKTestSession. It is serialized through ServicesPurchaseService and requires the explicit DEBUG simulator mode, captured JID and trusted main-frame origin. Local SKTestSession expiration is authoritative if StoreKit 2 returns a temporarily cached signed expiration; this reconciliation exists only in the local simulator service. No production tokens, receipts or entitlements are altered.

## Production backend handoff — still required

The Services/backend source is not present in the local Projects checkouts, so no production server implementation is included here. Apply the same independence in Apple notification processing, active account-products queries and gallery provisioning:

1. Evaluate each subscription's own active/paid-through/grace/revocation state, never treating auto-renewal cancellation itself as immediate expiry.
2. Remove Premium benefits when Premium entitlement ends. Keep active storage records visible and process their future renewals even without Premium.
3. Calculate the effective gallery quota from the current Basic/Premium base plus storage allowance multiplied by each grant's quantity. Avoid counting expired Premium's 3 GB.
4. Provision the new quota when either subscription changes, including server-side Apple notifications when the app is closed.
5. Do not require Premium when delivering an already-paid renewal or restore; use the prerequisite only for initiating new/upgrade purchases.
6. Make processing idempotent and account-scoped. Refund/revocation of one product must not remove the other.

Reference: local xabber-knowledge architecture/services/xabber-services-api.md and inbox/services/2026-10-22-dxs-gallery-quantity-and-declined-payments.md. The latter records a real custom-quantity provisioning discrepancy; this local implementation does not fix that server issue.

## Verification and deployment

26 focused native tests passed, including Premium expiry retaining storage, returning only storage in API snapshots, purchase rejection without Premium and restoration without reactivating Premium. Extra assertions cover cancellation before expiry, storage renewal while Basic and restoring Premium on a different cycle. Frontend: 59 tests and Vite production build passed. Deploy frontend GitHub codex/ios-storekit-cabinet at 9922d08 or newer, preserving main.js hooks; live expiry UI acceptance awaits that deployment. See docs/tasks/simulator-storage-upgrades.md for the chronological task record.

## Live deployment acceptance — 2026-10-28

User confirmed 9922d08 deployed; served App.vue contains simulatorExpirePremium. Manual no-charge sequence: cabinet monthly Premium ($5) → +50 GB monthly ($2) → 53 GB shown → Expire Premium → Basic account with 50.03 GB (30 MiB + 50 GiB), Basic history/support and only the $2 storage charge. Cloud Storage shows the Basic/add-on breakdown, retains Manage billing and explains the Premium prerequisite; purchase tiers are absent. Billing lists only the active 50 GB add-on. Restore from Billing confirms storage without reactivating Premium. Native Cloud Storage retains its local 50.03 GB management entry; its screen shows Basic + paid add-on and Restore/Manage actions without purchase tiers. Native Manage opens the Subscriptions [Xcode] sheet with Storage Active and Premium Expired. Closed the management sheet without changing either subscription. Simulator left in Basic + 50 GB local storage state; real server gallery limits were not changed.

Separate UI follow-up observed: billing summary/overview display the UTC calendar paid-through day (27 Nov), while the individual subscription row and Xcode sheet use local date (28 Nov). This pre-existing timezone-display inconsistency is outside the independent-entitlement change; entitlement timestamps and the tested quota transition are unaffected.
