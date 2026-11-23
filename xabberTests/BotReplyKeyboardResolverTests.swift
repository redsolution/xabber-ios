import XCTest
import RealmSwift
@testable import xabber

final class BotReplyKeyboardResolverTests: XCTestCase {
    private let scope = BotReplyKeyboardResolver.Scope(owner: "a@example.org", peer: "bot@example.org")

    private func source(_ id: String, time: TimeInterval, revision: UInt64 = 1,
                        state: BotReplyKeyboardResolver.Source.State) -> BotReplyKeyboardResolver.Source {
        .init(scope: scope, id: id, position: MessageHistoryOrderKey(primary: id, archivedId: nil,
              messageId: id, date: Date(timeIntervalSince1970: time)), revision: revision, state: state)
    }

    func testOutOfOrderInsertionAndPlainMessageKeepNewestReply() {
        let first = source("first", time: 1, state: .reply(dismissed: false))
        let second = source("second", time: 2, state: .reply(dismissed: false))
        let plain = source("plain", time: 3, state: .ordinary)
        XCTAssertEqual(BotReplyKeyboardResolver.resolve(scope: scope, historyComplete: true,
                        sources: [plain, second, first]), .active(id: "second", revision: 1))
    }

    func testRemovedLatestKeyboardDoesNotResurrectOlderSource() {
        let older = source("older", time: 1, state: .reply(dismissed: false))
        let removed = source("newer", time: 2, revision: 2, state: .removed)
        XCTAssertEqual(BotReplyKeyboardResolver.resolve(scope: scope, historyComplete: true,
                        sources: [removed, older]), .none)
    }

    func testInlineAndOneTimeDismissalKeepBoundary() {
        let older = source("older", time: 1, state: .reply(dismissed: false))
        for state in [BotReplyKeyboardResolver.Source.State.inline, .reply(dismissed: true)] {
            let newer = source("newer", time: 2, state: state)
            XCTAssertEqual(BotReplyKeyboardResolver.resolve(scope: scope, historyComplete: true,
                            sources: [older, newer]), .none)
        }
    }

    func testIncompleteTailDoesNotActivateCachedKeyboard() {
        let saved = source("saved", time: 1, state: .reply(dismissed: false))
        XCTAssertEqual(BotReplyKeyboardResolver.resolve(scope: scope, historyComplete: false,
                        sources: [saved]), .unknown)
    }

    func testLatestRevisionWinsForSameSourceAndOtherAccountIsIgnored() {
        let old = source("same", time: 1, revision: 1, state: .reply(dismissed: false))
        let replacement = source("same", time: 1, revision: 2, state: .removed)
        let other = BotReplyKeyboardResolver.Source(scope: .init(owner: "b@example.org", peer: scope.peer),
            id: "other", position: old.position, revision: 1, state: .reply(dismissed: false))
        XCTAssertEqual(BotReplyKeyboardResolver.resolve(scope: scope, historyComplete: true,
                        sources: [replacement, other, old]), .none)
    }

    func testConflictingSameRevisionDoesNotChooseArbitrarily() {
        let one = source("same", time: 1, state: .reply(dismissed: false))
        let other = source("same", time: 1, state: .removed)
        XCTAssertEqual(BotReplyKeyboardResolver.resolve(scope: scope, historyComplete: true,
                        sources: [one, other]), .unknown)
    }
    func testPersistedRemovalBoundaryPreventsOlderReplyFromResurrecting() throws {
        let realm = try Realm(configuration: .init(inMemoryIdentifier: UUID().uuidString))
        let old = source("old", time: 1, state: .reply(dismissed: false))
        let removed = source("new", time: 2, revision: 2, state: .removed)
        try realm.write { XCTAssertTrue(BotReplyKeyboardBoundaryStore.advance(removed, in: realm)) }
        let boundary = try XCTUnwrap(BotReplyKeyboardBoundaryStore.load(scope: scope, in: realm))
        XCTAssertEqual(BotReplyKeyboardResolver.resolve(scope: scope, historyComplete: true,
                                                        sources: [old, boundary]), .none)
        XCTAssertEqual(BotReplyKeyboardResolver.resolve(scope: scope, historyComplete: false,
                                                        sources: [old, boundary]), .unknown)
    }

    func testBoundaryNeverRegressesAndIsScopedToOwner() throws {
        let realm = try Realm(configuration: .init(inMemoryIdentifier: UUID().uuidString))
        let newer = source("new", time: 2, revision: 2, state: .removed)
        let older = source("old", time: 1, revision: 7, state: .removed)
        let otherScope = BotReplyKeyboardResolver.Scope(owner: "other@example.org", peer: scope.peer)
        let other = BotReplyKeyboardResolver.Source(scope: otherScope, id: "other", position: older.position,
                                                     revision: 1, state: .removed)
        try realm.write {
            XCTAssertTrue(BotReplyKeyboardBoundaryStore.advance(newer, in: realm))
            XCTAssertFalse(BotReplyKeyboardBoundaryStore.advance(older, in: realm))
            XCTAssertTrue(BotReplyKeyboardBoundaryStore.advance(other, in: realm))
        }
        XCTAssertEqual(BotReplyKeyboardBoundaryStore.load(scope: scope, in: realm)?.id, "new")
        XCTAssertEqual(BotReplyKeyboardBoundaryStore.load(scope: otherScope, in: realm)?.id, "other")
        try realm.write { BotReplyKeyboardBoundaryStore.remove(scope: scope, in: realm) }
        XCTAssertNil(BotReplyKeyboardBoundaryStore.load(scope: scope, in: realm))
        XCTAssertNotNil(BotReplyKeyboardBoundaryStore.load(scope: otherScope, in: realm))
    }

    func testInvalidPersistedBoundaryIsReportedInsteadOfFallingBackToOldReply() throws {
        let realm = try Realm(configuration: .init(inMemoryIdentifier: UUID().uuidString))
        let removed = source("new", time: 2, revision: 2, state: .removed)
        try realm.write {
            XCTAssertTrue(BotReplyKeyboardBoundaryStore.advance(removed, in: realm))
            realm.objects(BotReplyKeyboardBoundary.self).first?.revision = -1
        }
        XCTAssertEqual(BotReplyKeyboardBoundaryStore.read(scope: scope, in: realm), .invalid)
        try realm.write { XCTAssertFalse(BotReplyKeyboardBoundaryStore.advance(removed, in: realm)) }
    }

    func testUnknownBoundaryRequiresTransactionAndCannotAdvanceUntilReconciled() throws {
        let realm = try Realm(configuration: .init(inMemoryIdentifier: UUID().uuidString))
        let removed = source("new", time: 2, revision: 2, state: .removed)
        XCTAssertFalse(BotReplyKeyboardBoundaryStore.markUnknown(scope: scope, in: realm))
        try realm.write {
            XCTAssertTrue(BotReplyKeyboardBoundaryStore.advance(removed, in: realm))
            XCTAssertTrue(BotReplyKeyboardBoundaryStore.markUnknown(scope: scope, in: realm))
            XCTAssertFalse(BotReplyKeyboardBoundaryStore.advance(removed, in: realm))
        }
        XCTAssertEqual(BotReplyKeyboardBoundaryStore.read(scope: scope, in: realm), .invalid)
    }

    func testBoundarySurvivesFileReopen() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("BotBoundary-\(UUID().uuidString).realm")
        var configuration = makeRealmMigrationConfiguration(scheme: XabberRealmSchema.current)
        configuration.fileURL = url
        defer { try? Realm.deleteFiles(for: configuration) }
        try autoreleasepool {
            let realm = try Realm(configuration: configuration)
            let removed = source("new", time: 2, revision: 2, state: .removed)
            try realm.write { XCTAssertTrue(BotReplyKeyboardBoundaryStore.advance(removed, in: realm)) }
        }
        try autoreleasepool {
            let realm = try Realm(configuration: configuration)
            XCTAssertEqual(BotReplyKeyboardBoundaryStore.load(scope: scope, in: realm)?.id, "new")
        }
    }

    func testCurrentChatReplyFollowsLatestStoredKeyboardAndIsAccountScoped() throws {
        let realm = try Realm(configuration: .init(inMemoryIdentifier: UUID().uuidString))
        let older = try keyboardMessage(id: "older", owner: scope.owner, time: 1, kind: .reply)
        let latest = try keyboardMessage(id: "latest", owner: scope.owner, time: 2, kind: .reply)
        let foreign = try keyboardMessage(id: "foreign", owner: "b@example.org", time: 3, kind: .reply)
        try realm.write { realm.add([older, latest, foreign]) }
        XCTAssertEqual(BotReplyChatProjection.current(in: realm, owner: scope.owner, peer: scope.peer)?.sourcePrimary, "latest")
        try realm.write { realm.delete(latest) }
        XCTAssertEqual(BotReplyChatProjection.current(in: realm, owner: scope.owner, peer: scope.peer)?.sourcePrimary, "older")
    }

    func testCurrentChatReplyStopsAtNewerInlineAndHonorsOneTimeReceipt() throws {
        let realm = try Realm(configuration: .init(inMemoryIdentifier: UUID().uuidString))
        let older = try keyboardMessage(id: "older", owner: scope.owner, time: 1, kind: .reply)
        let newer = try keyboardMessage(id: "newer", owner: scope.owner, time: 2, kind: .inline)
        try realm.write { realm.add([older, newer]) }
        XCTAssertNil(BotReplyChatProjection.current(in: realm, owner: scope.owner, peer: scope.peer))
        try realm.write {
            realm.delete(newer)
            let receipt = BotKeyboardReplyReceipt()
            receipt.primary = BotKeyboardReplyReceipt.key(owner: scope.owner, peer: scope.peer,
                                                           source: older.primary, revision: older.botKeyboardRevision)
            receipt.owner = scope.owner
            receipt.jid = scope.peer
            receipt.sourcePrimary = older.primary
            receipt.revision = older.botKeyboardRevision
            receipt.messageID = "sent"
            realm.add(receipt)
        }
        XCTAssertNil(BotReplyChatProjection.current(in: realm, owner: scope.owner, peer: scope.peer))
    }

    func testCurrentReplySkipsHiddenDeletedAndExpiredSources() throws {
        let realm = try Realm(configuration: .init(inMemoryIdentifier: UUID().uuidString))
        let older = try keyboardMessage(id: "older", owner: scope.owner, time: 1, kind: .reply)
        let newer = try keyboardMessage(id: "newer", owner: scope.owner, time: 2, kind: .reply)
        try realm.write { realm.add([older, newer]); newer.isLocallyHiddenByReport = true }
        XCTAssertEqual(BotReplyChatProjection.current(in: realm, owner: scope.owner, peer: scope.peer)?.sourcePrimary, "older")
        try realm.write { newer.isLocallyHiddenByReport = false; newer.deleteState = .autoDeleted }
        XCTAssertEqual(BotReplyChatProjection.current(in: realm, owner: scope.owner, peer: scope.peer)?.sourcePrimary, "older")
        try realm.write { newer.deleteState = .visible; newer.autoDeleteExpiresAt = Date().timeIntervalSince1970 - 1 }
        XCTAssertEqual(BotReplyChatProjection.current(in: realm, owner: scope.owner, peer: scope.peer)?.sourcePrimary, "older")
    }

    func testCurrentReplyChangesWhenButtonDataChangesAtSameRevision() throws {
        let realm = try Realm(configuration: .init(inMemoryIdentifier: UUID().uuidString))
        let message = try keyboardMessage(id: "same", owner: scope.owner, time: 1, kind: .reply)
        try realm.write { realm.add(message) }
        let captured = try XCTUnwrap(BotReplyChatProjection.current(in: realm, owner: scope.owner, peer: scope.peer))
        let changed = BotKeyboard.Button(id: nil, label: "same", action: .send("new"), documentIndex: 0)
        try realm.write {
            try message.references[0].setBotKeyboard(.init(kind: .reply, begin: 0, end: 1, language: nil,
                oneTime: true, placeholder: nil, rows: [[changed]], hasRejectedButtons: false))
        }
        XCTAssertNotEqual(BotReplyChatProjection.current(in: realm, owner: scope.owner, peer: scope.peer), captured)
    }

    func testCurrentReplyRejectsUnverifiedLegacyReference() throws {
        let realm = try Realm(configuration: .init(inMemoryIdentifier: UUID().uuidString))
        let source = try keyboardMessage(id: "old-format", owner: scope.owner, time: 1, kind: .reply)
        source.references[0].metadata = nil
        try realm.write { realm.add(source) }
        XCTAssertNil(BotReplyChatProjection.current(in: realm, owner: scope.owner, peer: scope.peer))
    }

    private func keyboardMessage(id: String, owner: String, time: TimeInterval,
                                 kind: BotKeyboard.Kind) throws -> MessageStorageItem {
        let message = MessageStorageItem()
        message.primary = id
        message.owner = owner
        message.opponent = scope.peer
        message.conversationType = .regular
        message.outgoing = false
        message.date = Date(timeIntervalSince1970: time)
        message.botKeyboardRevision = 1
        let reference = MessageReferenceStorageItem()
        reference.kind = .keyboard
        let button = BotKeyboard.Button(id: nil, label: id, action: .send(id), documentIndex: 0)
        try reference.setBotKeyboard(.init(kind: kind, begin: 0, end: 1, language: nil,
                                           oneTime: kind == .reply, placeholder: nil,
                                           rows: [[button]], hasRejectedButtons: false))
        BotKeyboardReferenceAdmission.markValidated(reference)
        message.references.append(reference)
        return message
    }

}
