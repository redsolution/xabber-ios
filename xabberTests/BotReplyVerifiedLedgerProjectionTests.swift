import XCTest
@testable import xabber

final class BotReplyVerifiedLedgerProjectionTests: XCTestCase {
    private let owner = "alice@example.test"
    private let peer = "bot@example.test"

    private func cursor(_ value: String) -> ArchiveCursor {
        ArchiveCursor(rawValue: value)!
    }

    private func snapshot(_ ids: [String], start: Bool = true, live: Bool = true,
                          verified: Bool = true) -> ArchiveWindowSnapshot {
        let token = ArchiveFreshnessToken.sessionMAM(connectionGeneration: 7, queryID: "query")
        let segment = ArchiveCoverageSegment(orderedArchiveIDs: ids.map(cursor),
            reachesArchiveStart: start, reachesLiveEdge: live,
            fingerprint: token.fingerprint, isVerified: verified)!
        return ArchiveWindowSnapshot(messagePrimaryIDs: [], target: .latest, verifiedSegment: segment,
                                     coverageGeneration: 4, freshnessToken: token)
    }

    private func record(_ cursorID: String, source: String,
                        state: BotReplyKeyboardResolver.Source.State,
                        owner: String = "alice@example.test", revision: UInt64 = 1)
        -> BotReplyVerifiedLedgerProjection.Record {
        .init(owner: owner, peer: peer, cursor: cursor(cursorID), sourceID: source,
              revision: revision, state: state)
    }

    private func resolve(_ snapshot: ArchiveWindowSnapshot,
                         records: [BotReplyVerifiedLedgerProjection.Record],
                         boundary: BotReplyVerifiedLedgerProjection.Boundary? = nil,
                         currentGeneration: UInt64 = 7) -> BotReplyKeyboardResolver.Result {
        let conversation = ArchiveConversationKey(owner: owner, jid: peer, conversationType: .regular)
        return BotReplyVerifiedLedgerProjection.resolve(conversation: conversation,
            proofConversation: conversation, snapshot: snapshot,
            currentConnectionGeneration: currentGeneration, committedCoverageGeneration: 4,
            records: records, boundary: boundary)
    }

    func testLedgerOrderControlsEvenWhenOpaqueIDsSortDifferently() {
        let items = [record("z", source: "old", state: .reply(dismissed: false)),
                     record("a", source: "new", state: .reply(dismissed: false))]
        XCTAssertEqual(resolve(snapshot(["z", "a"]), records: Array(items.reversed())),
                       .active(id: "new", revision: 1))
    }

    func testSynchronizedHeadProofUsesCurrentConnectionAndVerifiedLedger() {
        let original = snapshot(["z", "a"])
        let token = ArchiveFreshnessToken.synchronizedHead(connectionGeneration: 7,
            revision: UUID(), fingerprint: original.freshnessToken.fingerprint)
        let proof = ArchiveWindowSnapshot(messagePrimaryIDs: original.messagePrimaryIDs,
            target: original.target, verifiedSegment: original.verifiedSegment,
            coverageGeneration: original.coverageGeneration, freshnessToken: token)
        let items = [record("z", source: "old", state: .ordinary, revision: 0),
                     record("a", source: "new", state: .reply(dismissed: false))]
        XCTAssertEqual(resolve(proof, records: items), .active(id: "new", revision: 1))
        XCTAssertEqual(resolve(proof, records: items, currentGeneration: 8), .unknown)
    }

    func testMissingDuplicateOrForeignMaterializationIsUnknown() {
        let proof = snapshot(["first", "last"])
        let first = record("first", source: "old", state: .reply(dismissed: false))
        let last = record("last", source: "new", state: .ordinary)
        XCTAssertEqual(resolve(proof, records: [first]), .unknown)
        XCTAssertEqual(resolve(proof, records: [first, last, last]), .unknown)
        XCTAssertEqual(resolve(proof, records: [first, record("last", source: "new", state: .ordinary, owner: "bob@example.test")]), .unknown)
    }

    func testStartAndLiveCoverageAreRequiredForNoControllingSource() {
        let ordinary = record("x", source: "message", state: .ordinary, revision: 0)
        XCTAssertEqual(resolve(snapshot(["x"]), records: [ordinary]), .none)
        XCTAssertEqual(resolve(snapshot(["x"], start: false), records: [ordinary]), .unknown)
        XCTAssertEqual(resolve(snapshot(["x"], live: false), records: [ordinary]), .unknown)
        XCTAssertEqual(resolve(snapshot(["x"], verified: false), records: [ordinary]), .unknown)
        XCTAssertEqual(resolve(snapshot(["x"]), records: [ordinary], currentGeneration: 8), .unknown)
    }

    func testRemovedBoundaryMustBeAnchoredToThisLedger() {
        let old = record("old-cursor", source: "old", state: .reply(dismissed: false))
        let latest = record("new-cursor", source: "new", state: .reply(dismissed: false))
        let boundary = BotReplyVerifiedLedgerProjection.Boundary(cursor: cursor("new-cursor"),
                                                                   sourceID: "new", revision: 2)
        XCTAssertEqual(resolve(snapshot(["old-cursor", "new-cursor"]), records: [old, latest], boundary: boundary), .none)
        let missing = BotReplyVerifiedLedgerProjection.Boundary(cursor: cursor("missing"), sourceID: "new", revision: 2)
        XCTAssertEqual(resolve(snapshot(["old-cursor", "new-cursor"]), records: [old, latest], boundary: missing), .unknown)
    }
}
