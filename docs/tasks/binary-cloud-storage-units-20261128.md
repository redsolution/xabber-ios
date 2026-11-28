# Binary cloud storage units — 2026-11-28

Owner: UIKit / business presentation; affected model formatter and quota tests. Completed. This repo task note is the fallback for the Igor-specific vault paths absent on Andrew’s Mac, following the preceding cabinet task notes.

## Finding and requested behavior

DXS/Gallery stores quota and usage in bytes. The real Premium quota is 3,221,225,472 bytes = 3 GiB. `AccountQuotaStorageItem.beautify` previously used decimal `ByteCountFormatter`, restricted output to KB/MB, then replaced their labels with KiB/MiB. This displayed roughly 3221.2 MiB for a 3 GiB quota. Settings independently used a decimal formatter and showed 3.22 GB.

Both native screens must use one byte-to-binary-unit formatter, displaying 3.00 GiB. Preserve raw server byte counts, usage ratios, and negative-quota Unlimited handling. Use standard IEC unit symbols and two decimal places, with `0 B` for zero. Fixed decimal-point formatting matches the web client’s `toFixed(2)` representation and removes the old locale-dependent unit-name substitutions. Support larger binary units for large quotas/files as well.

Read-only web reference: testrun xabber-web `packages/xabber-ui/src/components/main/SettingsPanel.vue`, `formatBytes`: repeatedly divide by 1024, then `toFixed(2)`, units B/KiB/MiB/GiB. No web/server code needs deployment for this native-only change.

## Verification

Tests updated first: real 300 MiB and 3 GiB quota fixtures, decimal-byte fixtures (3,000,000,000 bytes is 2.79 GiB), unit thresholds, Settings/Cloud Storage parity, and existing zero/unlimited/state behavior.

The pre-change regression run failed as expected (11 tests, 17 failed assertions), reproducing the decimal conversion, missing GiB scaling and inconsistent Settings/Cloud Storage output. After the fix: 76 tests passed, no skips/failures, covering formatter boundaries, real and decimal-byte fixtures, quota-cell presentation, Settings states, quota refresh and storage-upsell policy. `git diff --check` passed. Final Debug simulator build succeeded.

Verified on iPhone 17 Pro / iOS 26, real DXS account `test20261128@dxs.xabber.com`, with simulator service fixtures disabled:
- Settings Cloud storage row: **3.00 GiB**. [Screenshot](artifacts/binary-quota-20261128/settings.jpg).
- Cloud Storage Media Gallery: **7.54 KiB of 3.00 GiB**. [Screenshot](artifacts/binary-quota-20261128/cloud-storage.jpg).
- Simulator left on Cloud Storage. No purchase, quota mutation or server deployment was performed.

The shared byte formatter also corrects storage-category/file-size readouts and existing attachment-picker consumers. Raw cached/API byte counts are unchanged; no schema migration is needed.
