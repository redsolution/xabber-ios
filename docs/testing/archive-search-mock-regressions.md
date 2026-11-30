# Archive search mock regression coverage

2026-11-30. XEP-MAMEXT §11 search in the chat screen and the global search pipeline.

Mock coverage includes the search request and result manager, discovery, 30-day capability cache, RSM paging, date filters, stale callbacks, correction invalidation, local Realm pages, detached server hits and result navigation identity. Fixtures exercise multiple accounts, same archive UID in different accounts, missing inner message IDs, an unavailable source, malformed and spoofed stanzas, late responses, a pending local page during a remote terminal event, and duplicate or delayed page completion. Cursor equality is tested with different UTF-8 encodings of visually equivalent strings.

Verification for this change:

- iPhone 16 Pro simulator, iOS 26.0, Debug, isolated storage and account autoconnect disabled: 603 XCTest cases passed across 45 search, archive transport, discovery and correction test classes.
- iPad simulator, iOS 26.0, same test bundle and isolation: 400 XCTest cases passed across 31 search and UI-contract classes.

These are XCTest tests using mocks, fake streams and isolated storage. They do not establish search compatibility with a deployed server, nor do they replace an interactive end-to-end UI test. The previous plan's follow-ups for discovery invalidation on capabilities change and group departure, and distinct IQ/request query IDs, remain open.

Run with `tools/xcodebuild_cached.sh test` and a concrete simulator destination. Set both `TEST_RUNNER_XABBER_DISABLE_ACCOUNT_AUTOCONNECT=1` and `TEST_RUNNER_XABBER_ISOLATED_STORAGE=1` for isolated hosted tests. Select the relevant `xabberTests/*Search*Tests`, `ChatArchiveEngineUIContractTests`, `ArchiveTransportReceiptTests`, `ServerDiscoCapabilityMergeTests`, `MessageArchiveRequestClassificationTests` and `RewriteV3Tests` classes. The latter transport file also contains `ArchiveRegularWireProjectionTests`, `ArchiveLogicalDuplicateAccountingTests`, `OpaqueArchiveTransportReceiptTests` and `ArchivePlaintextMAMSourceTests`.
