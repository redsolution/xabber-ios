# Archive search mock regression coverage

2026-11-30. XEP-MAMEXT §11 search in the chat screen and the global search pipeline.

Mock coverage includes the search request and result manager, discovery, 30-day capability cache, RSM paging, date filters, stale callbacks, correction invalidation, local Realm pages, detached server hits and result navigation identity. Fixtures exercise multiple accounts, same archive UID in different accounts, missing inner message IDs, an unavailable source, malformed and spoofed stanzas, late responses, a pending local page during a remote terminal event, and duplicate or delayed page completion. Cursor equality is tested with different UTF-8 encodings of visually equivalent strings.

Verification for this change:

- iPhone 16 Pro simulator, iOS 26.0, Debug, isolated storage and account autoconnect disabled: 603 XCTest cases passed across 45 search, archive transport, discovery and correction test classes.
- iPad simulator, iOS 26.0, same test bundle and isolation: 400 XCTest cases passed across 31 search and UI-contract classes.

These are XCTest tests using mocks, fake streams and isolated storage. They do not establish search compatibility with a deployed server, nor do they replace an interactive end-to-end UI test. The previous plan's follow-ups for discovery invalidation on capabilities change and group departure, and distinct IQ/request query IDs, remain open.

Run with `tools/xcodebuild_cached.sh test` and a concrete simulator destination. Set both `TEST_RUNNER_XABBER_DISABLE_ACCOUNT_AUTOCONNECT=1` and `TEST_RUNNER_XABBER_ISOLATED_STORAGE=1` for isolated hosted tests. Select the relevant `xabberTests/*Search*Tests`, `ChatArchiveEngineUIContractTests`, `ArchiveTransportReceiptTests`, `ServerDiscoCapabilityMergeTests`, `MessageArchiveRequestClassificationTests` and `RewriteV3Tests` classes. The latter transport file also contains `ArchiveRegularWireProjectionTests`, `ArchiveLogicalDuplicateAccountingTests`, `OpaqueArchiveTransportReceiptTests` and `ArchivePlaintextMAMSourceTests`.

## Physical iPhone interactive run

2026-11-30, iPhone 12 Pro, iOS 26.6.1. Two XCUITest scenarios passed with an isolated development bundle and an in-memory Realm. The test bundle had no application-group entitlement and used separate preference and keychain namespaces.

The in-chat scenario enters a search term against two locally seeded messages, confirms the count, opens the results list and verifies both rows. The global scenario enters a term into a fixture hosting the production `ChatSearchResultsController`, displays a mocked archive result in the production cell, selects it, verifies the exact UID in the navigation request, and clears the results. The global fixture supplies the server page directly to the pipeline and displays a fixture destination, so it does not exercise an XMPP server or actual chat opening from that result.

On the first device runs the message scrolled to the target but the search transaction reported `targetDeleted` before the animation reached the final offset. The offset at verification was 1235.67 pt against a target of 1231 pt. The position completion is now tied to the UIView animation completion, after which the same identity and offset verification applies. Both physical UI scenarios then passed. The related simulator regression selection passed 92 XCTest cases, including an animated loaded-search anchor test and fixture-namespace isolation.

### Global search to chat timeline on iPhone

A focused XCUITest on the same physical iPhone selected the `garden` mock search result and verified that the chat timeline displayed a hittable message cell corresponding to archive cursor `archive-1`. It also returned to search and cleared the results. The fixture feeds the production search controller and route helper, seeds the matching message in an in-memory Realm, and uses a `ChatViewController` subclass with a fixture-controlled lifecycle; it does not validate the normal chat-opening lifecycle or an XMPP server. The dedicated build used the isolated development bundle with no app-group entitlement.

A second XCUITest exercises the normal `LastChatsViewController` route and an unmodified `ChatViewController` on the physical iPhone. It selects the remote mock hit with MAM cursor `archive-1`, and asserts that the exact corresponding message cell is visible and hittable among 100 seeded messages. The normal archive engine uses an in-memory Realm, a complete verified coverage ledger, a mock ready generation, and an isolated transport that rejects archive requests. This validates opening a locally covered target; server transport and downloading an absent target are not covered. An earlier run without a ready archive generation showed offline fallback history rather than the selected message, so the fixture must not interpret that run as a positioning failure.

### Global search downloads a missing target on iPhone

On iPhone 12 Pro, iOS 26.6.1, a separate XCUITest selects the `archive-1` search result and checks that the exact message is initially absent from the isolated in-memory Realm. The mock archive verifies the absence again when the exact archive request arrives, materializes the message only then, and supplies the surrounding pages. The normal archive engine, Realm coverage repository, recents navigation, and unmodified chat controller are used. The test checks both the successful mock persistence marker and that the precise message cell is visible and hittable. The mock does not exercise live XMPP serialization or a deployed server.
