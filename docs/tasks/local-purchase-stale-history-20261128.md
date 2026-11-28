# Fresh local purchase after stale StoreKit history — 2026-11-28

Complete for Andrew's requested auto-approval purchase test. No source change or rebuild.

The user saw “Confirming subscription” after automatic local approval. Runtime inspection found an active local yearly entitlement with transaction ID 0, purchased on 2026-10-28, and a pending Monthly request in phase confirmation. The native screen showed Yearly active and Downgrade to Monthly. The simulator service verifies the exact requested SKU, so an accepted period change that leaves Yearly active does not confirm Monthly immediately; the generic backend-confirmation alert is misleading in this local scheduled-change case. That presentation limitation remains; it is not evidence of a DXS request or failure.

Backed up the local simulator preferences to an owner-only /var/tmp directory before resetting. Relaunched the existing xabber.ios app with the explicit local service, disabled dialogs, Xcode framework path and one-time XABBER_SIMULATOR_RESET=1. Confirmed zero local plan/pending records and Basic in the cabinet. No real subscription, Realm entitlement, XMPP account or gallery file was changed.

Manual acceptance: cabinet Home → native offers → Monthly → Subscribe for $5.00 completed without Apple sign-in or a payment sheet and showed Subscription confirmed. Dismissed the alert and verified Premium active through 28 December 2026. Native Back returned directly to cabinet Home with Premium and 3.00 GiB. Local pending marker was cleared. Product is com_xabber_premium_account.monthly and expiry 2026-12-28T15:42:38Z.

Relaunched once more using the local-auto-approvals profile without the one-time reset flag, preserving the new entitlement. Reopened the cabinet for Andrew. The ordinary real-service profile remains separate; returning to Sandbox still requires detaching persisted Octane/xabber.ios Xcode configuration as documented in native-premium-entry-and-storekit-environment-20261128.md.

No server deployment needed because no cabinet source changed. This is local UI/payment testing, not DXS receipt verification. Igor's vault paths are unavailable on this Mac; this note plus the knowledge-base inbox record preserve the finding and state.
