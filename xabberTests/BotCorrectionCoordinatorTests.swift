import XCTest
import RealmSwift
@testable import xabber

final class BotCorrectionCoordinatorTests: XCTestCase {
    private let owner = "owner@example.org"

    private func event(_ version: String, peer: String = "bot@example.org") -> LegacyCorrectionEvent {
        LegacyCorrectionEvent(owner: owner, archive: owner, conversation: peer,
                              conversationType: "urn:xabber:chat", version: version,
                              kind: .retractMessage(id: "message-\(version)"))
    }

    func testLeaderOrderDuplicateAndPassiveStream() throws {
        let realm = try Realm(configuration: .init(inMemoryIdentifier: UUID().uuidString))
        let coordinator = BotCorrectionCoordinator(owner: owner, archive: owner)
        let leader = try coordinator.activate(stream: "primary", in: realm)
        let passive = try XCTUnwrap(coordinator.passive(stream: "ui"))
        XCTAssertEqual(try coordinator.ingest(event("1"), token: leader, in: realm), .inserted)
        XCTAssertEqual(try coordinator.ingest(event("1"), token: leader, in: realm), .duplicate)
        XCTAssertEqual(try coordinator.ingest(event("1"), token: passive, in: realm), .duplicate)
        XCTAssertEqual(try coordinator.ingest(event("2"), token: leader, in: realm), .inserted)
        XCTAssertNil(BotCorrectionCheckpointStore.snapshot(scope: .init(owner: owner, archive: owner), in: realm)?.cursor)
        XCTAssertEqual(try coordinator.applyNext(token: leader, in: realm) { event, _ in
            XCTAssertEqual(event.version, "1")
        }, "1")
        XCTAssertEqual(try coordinator.applyNext(token: leader, in: realm) { event, _ in
            XCTAssertEqual(event.version, "2")
        }, "2")
    }

    func testFailoverFencesOldTokensAndMarksPendingUnknown() throws {
        let realm = try Realm(configuration: .init(inMemoryIdentifier: UUID().uuidString))
        let coordinator = BotCorrectionCoordinator(owner: owner, archive: owner)
        let old = try coordinator.activate(stream: "primary", in: realm)
        XCTAssertEqual(try coordinator.ingest(event("v"), token: old, in: realm), .inserted)
        let next = try coordinator.activate(stream: "ui", in: realm)
        XCTAssertEqual(try coordinator.ingest(event("later"), token: old, in: realm), .stale)
        XCTAssertNil(try coordinator.applyNext(token: old, in: realm) { _, _ in XCTFail("stale token") })
        XCTAssertNil(try coordinator.applyNext(token: next, in: realm) { _, _ in XCTFail("unknown order") })
        let state = try XCTUnwrap(BotCorrectionCheckpointStore.snapshot(scope: .init(owner: owner, archive: owner), in: realm))
        XCTAssertEqual(state.pendingCount, 1)
        XCTAssertTrue(state.unknown)
    }

    func testUnseenPassiveEventMakesArchiveUnknownWithoutAddingOrApplyingIt() throws {
        let realm = try Realm(configuration: .init(inMemoryIdentifier: UUID().uuidString))
        let coordinator = BotCorrectionCoordinator(owner: owner, archive: owner)
        let leader = try coordinator.activate(stream: "primary", in: realm)
        let passive = try XCTUnwrap(coordinator.passive(stream: "ui"))
        XCTAssertEqual(try coordinator.ingest(event("2"), token: passive, in: realm), .unknown)
        XCTAssertEqual(try coordinator.ingest(event("1"), token: leader, in: realm), .unknown)
        let state = try XCTUnwrap(BotCorrectionCheckpointStore.snapshot(scope: .init(owner: owner, archive: owner), in: realm))
        XCTAssertTrue(state.unknown)
        XCTAssertNil(state.cursor)
        XCTAssertEqual(state.pendingCount, 0)
    }

    func testFailureKeepsPendingAndRollsBackMutation() throws {
        enum Failure: Error { case transient }
        let realm = try Realm(configuration: .init(inMemoryIdentifier: UUID().uuidString))
        let coordinator = BotCorrectionCoordinator(owner: owner, archive: owner)
        let token = try coordinator.activate(stream: "primary", in: realm)
        XCTAssertEqual(try coordinator.ingest(event("v"), token: token, in: realm), .inserted)
        XCTAssertThrowsError(try coordinator.applyNext(token: token, in: realm) { _, realm in
            realm.objects(BotCorrectionCheckpoint.self).first?.cursor = "uncommitted"
            throw Failure.transient
        })
        let snapshot = try XCTUnwrap(BotCorrectionCheckpointStore.snapshot(scope: .init(owner: owner, archive: owner), in: realm))
        XCTAssertNil(snapshot.cursor)
        XCTAssertEqual(snapshot.pendingCount, 1)
    }

    func testScopeMismatchAndInvalidStreamCannotAdvance() throws {
        let realm = try Realm(configuration: .init(inMemoryIdentifier: UUID().uuidString))
        let coordinator = BotCorrectionCoordinator(owner: owner, archive: owner)
        XCTAssertThrowsError(try coordinator.activate(stream: "", in: realm))
        let token = try coordinator.activate(stream: "primary", in: realm)
        let foreign = LegacyCorrectionEvent(owner: "other@example.org", archive: owner,
                                            conversation: "bot@example.org", conversationType: "urn:xabber:chat",
                                            version: "v", kind: .retractAll)
        XCTAssertEqual(try coordinator.ingest(foreign, token: token, in: realm), .invalidScope)
        XCTAssertNil(try coordinator.applyNext(token: token, in: realm) { _, _ in XCTFail("wrong scope") })
    }
}
