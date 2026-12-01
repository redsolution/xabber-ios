import XCTest
import RealmSwift
@testable import xabber

final class BotCorrectionCheckpointTests: XCTestCase {
    private func realm() throws -> Realm {
        try Realm(configuration: .init(inMemoryIdentifier: UUID().uuidString))
    }

    func testPendingEntriesAdvanceOnlyInArrivalOrder() throws {
        let realm = try realm()
        let scope = BotCorrectionCheckpointStore.Scope(owner: "a@example.org", archive: "a@example.org")
        var generation: Int64 = 0
        try realm.write {
            generation = try BotCorrectionCheckpointStore.begin(scope: scope, in: realm)
            XCTAssertEqual(try BotCorrectionCheckpointStore.enqueue(scope: scope, generation: generation, version: "z",
                                                                     payload: Data("a".utf8), in: realm), .inserted)
            XCTAssertEqual(try BotCorrectionCheckpointStore.enqueue(scope: scope, generation: generation, version: "1",
                                                                     payload: Data("b".utf8), in: realm), .inserted)
            XCTAssertNil(BotCorrectionCheckpointStore.snapshot(scope: scope, in: realm)?.cursor)
        }
        try realm.write {
            XCTAssertEqual(try BotCorrectionCheckpointStore.applyNext(scope: scope, generation: generation, in: realm) { _, payload in
                XCTAssertEqual(payload, Data("a".utf8))
            }, "z")
        }
        XCTAssertEqual(BotCorrectionCheckpointStore.snapshot(scope: scope, in: realm)?.cursor, "z")
        try realm.write {
            XCTAssertEqual(try BotCorrectionCheckpointStore.applyNext(scope: scope, generation: generation, in: realm) { _, payload in
                XCTAssertEqual(payload, Data("b".utf8))
            }, "1")
        }
        XCTAssertEqual(BotCorrectionCheckpointStore.snapshot(scope: scope, in: realm)?.cursor, "1")
    }

    func testDuplicateAndConflictingVersionFailClosed() throws {
        let realm = try realm()
        let scope = BotCorrectionCheckpointStore.Scope(owner: "a@example.org", archive: "a@example.org")
        try realm.write {
            let generation = try BotCorrectionCheckpointStore.begin(scope: scope, in: realm)
            XCTAssertEqual(try BotCorrectionCheckpointStore.enqueue(scope: scope, generation: generation, version: "v",
                                                                     payload: Data("a".utf8), in: realm), .inserted)
            XCTAssertEqual(try BotCorrectionCheckpointStore.enqueue(scope: scope, generation: generation, version: "v",
                                                                     payload: Data("a".utf8), in: realm), .duplicate)
            XCTAssertEqual(try BotCorrectionCheckpointStore.enqueue(scope: scope, generation: generation, version: "v",
                                                                     payload: Data("b".utf8), in: realm), .unknown)
            XCTAssertNil(try BotCorrectionCheckpointStore.applyNext(scope: scope, generation: generation, in: realm) { _, _ in
                XCTFail("Conflicting event must not apply")
            })
        }
        XCTAssertTrue(try XCTUnwrap(BotCorrectionCheckpointStore.snapshot(scope: scope, in: realm)).unknown)
        XCTAssertNil(BotCorrectionCheckpointStore.snapshot(scope: scope, in: realm)?.cursor)
    }

    func testGenerationFencesOldSessionAndOwnersDoNotCross() throws {
        let realm = try realm()
        let a = BotCorrectionCheckpointStore.Scope(owner: "a@example.org", archive: "a@example.org")
        let b = BotCorrectionCheckpointStore.Scope(owner: "b@example.org", archive: "b@example.org")
        try realm.write {
            let old = try BotCorrectionCheckpointStore.begin(scope: a, in: realm)
            let current = try BotCorrectionCheckpointStore.begin(scope: a, in: realm)
            let other = try BotCorrectionCheckpointStore.begin(scope: b, in: realm)
            XCTAssertEqual(try BotCorrectionCheckpointStore.enqueue(scope: a, generation: old, version: "v",
                                                                     payload: Data("old".utf8), in: realm), .stale)
            XCTAssertEqual(try BotCorrectionCheckpointStore.enqueue(scope: a, generation: current, version: "v",
                                                                     payload: Data("new".utf8), in: realm), .inserted)
            XCTAssertEqual(try BotCorrectionCheckpointStore.enqueue(scope: b, generation: other, version: "v",
                                                                     payload: Data("other".utf8), in: realm), .inserted)
        }
        XCTAssertEqual(BotCorrectionCheckpointStore.snapshot(scope: a, in: realm)?.pendingCount, 1)
        XCTAssertEqual(BotCorrectionCheckpointStore.snapshot(scope: b, in: realm)?.pendingCount, 1)
    }

    func testFailedMutationRollsBackEventAndCursor() throws {
        enum Failure: Error { case expected }
        let realm = try realm()
        let scope = BotCorrectionCheckpointStore.Scope(owner: "a@example.org", archive: "a@example.org")
        var generation: Int64 = 0
        try realm.write {
            generation = try BotCorrectionCheckpointStore.begin(scope: scope, in: realm)
            _ = try BotCorrectionCheckpointStore.enqueue(scope: scope, generation: generation, version: "v",
                                                          payload: Data("a".utf8), in: realm)
        }
        XCTAssertThrowsError(try realm.write {
            _ = try BotCorrectionCheckpointStore.applyNext(scope: scope, generation: generation, in: realm) { _, _ in
                realm.objects(BotCorrectionCheckpoint.self).first?.cursor = "uncommitted"
                throw Failure.expected
            }
        })
        XCTAssertEqual(BotCorrectionCheckpointStore.snapshot(scope: scope, in: realm)?.pendingCount, 1)
        XCTAssertNil(BotCorrectionCheckpointStore.snapshot(scope: scope, in: realm)?.cursor)
    }

    func testPendingBarrierSurvivesFileReopenAndFencesPreviousSession() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("bot-correction-checkpoint-\(UUID().uuidString).realm")
        var configuration = makeRealmMigrationConfiguration(scheme: XabberRealmSchema.current)
        configuration.fileURL = url
        defer { try? Realm.deleteFiles(for: configuration) }
        let scope = BotCorrectionCheckpointStore.Scope(owner: "a@example.org", archive: "a@example.org")
        var old: Int64 = 0
        try autoreleasepool {
            let realm = try Realm(configuration: configuration)
            try realm.write {
                old = try BotCorrectionCheckpointStore.begin(scope: scope, in: realm)
                _ = try BotCorrectionCheckpointStore.enqueue(scope: scope, generation: old, version: "v",
                                                              payload: Data("wire".utf8), in: realm)
            }
        }
        try autoreleasepool {
            let realm = try Realm(configuration: configuration)
            try realm.write {
                let next = try BotCorrectionCheckpointStore.begin(scope: scope, in: realm)
                XCTAssertNil(try BotCorrectionCheckpointStore.applyNext(scope: scope, generation: old, in: realm) { _, _ in
                    XCTFail("Stale session must not apply")
                })
                XCTAssertNil(BotCorrectionCheckpointStore.snapshot(scope: scope, in: realm)?.cursor)
                XCTAssertEqual(try BotCorrectionCheckpointStore.applyNext(scope: scope, generation: next, in: realm) { _, payload in
                    XCTAssertEqual(payload, Data("wire".utf8))
                }, "v")
            }
        }
    }
}
