import XCTest
import RealmSwift
@testable import xabber

final class BotReplyArchiveAdapterTests: XCTestCase {
    private let conversation = ArchiveConversationKey(owner: "alice@example.test", jid: "bot@example.test", conversationType: .regular)

    private func fixture() throws -> (Realm, ArchiveWindowIntent, ArchiveWindowState) {
        let realm = try Realm(configuration: .init(inMemoryIdentifier: UUID().uuidString))
        let intent = ArchiveWindowIntent(conversation: conversation, locator: .latest,
                                         contextBefore: 30, contextAfter: 0, priority: .visibleIntegrity)
        let token = ArchiveFreshnessToken.sessionMAM(connectionGeneration: 7, queryID: "q")
        let ids = ["z", "a"].map { ArchiveCursor(rawValue: $0)! }
        let segment = try XCTUnwrap(ArchiveCoverageSegment(orderedArchiveIDs: ids,
            reachesArchiveStart: true, reachesLiveEdge: true, fingerprint: token.fingerprint, isVerified: true))
        let snapshot = ArchiveWindowSnapshot(messagePrimaryIDs: ["old", "new"], target: .latest,
            verifiedSegment: segment, coverageGeneration: 4, freshnessToken: token)
        try realm.write {
            try BotCatalogStore(owner: conversation.owner).confirmBot(jid: conversation.jid, realm: realm)
            let coverage = ConversationArchiveCoverageStorageItem.ensure(key: conversation, in: realm)
            coverage.archiveFreshnessFingerprint = token.fingerprint
            coverage.coverageGeneration = 4
            coverage.segments = [segment]
            for (primary, archive) in [("old", "z"), ("new", "a")] {
                let message = MessageStorageItem()
                message.primary = primary
                message.owner = conversation.owner
                message.opponent = conversation.jid
                message.conversationType = .regular
                message.mamArchiveId = archive
                message.outgoing = false
                message.botKeyboardRevision = 1
                let reference = MessageReferenceStorageItem()
                reference.kind = .keyboard
                let button = BotKeyboard.Button(id: nil, label: "Choice", action: .send("Choice"), documentIndex: 0)
                try reference.setBotKeyboard(BotKeyboard(kind: .reply, begin: 0, end: 5, language: nil,
                    oneTime: true, placeholder: nil, rows: [[button]], hasRejectedButtons: false))
                message.references.append(reference)
                realm.add(message)
            }
        }
        return (realm, intent, .verified(snapshot))
    }

    func testVerifiedArchiveMaterializesInLedgerOrderAndHonorsReceipt() throws {
        let (realm, intent, state) = try fixture()
        XCTAssertEqual(BotReplyArchiveAdapter.resolve(conversation: conversation, proofIntent: intent,
            state: state, currentGeneration: 7, committedCoverageGeneration: 4, in: realm),
            .active(id: "new", revision: 1))
        try realm.write {
            let receipt = BotKeyboardReplyReceipt()
            receipt.primary = BotKeyboardReplyReceipt.key(owner: conversation.owner, peer: conversation.jid, source: "new", revision: 1)
            receipt.owner = conversation.owner
            receipt.jid = conversation.jid
            receipt.sourcePrimary = "new"
            receipt.revision = 1
            receipt.messageID = "sent"
            realm.add(receipt)
            let sent = MessageStorageItem()
            sent.primary = MessageStorageItem.genPrimary(messageId: "sent", owner: conversation.owner)
            sent.owner = conversation.owner
            sent.opponent = conversation.jid
            sent.messageId = "sent"
            sent.outgoing = true
            sent.conversationType = .regular
            realm.add(sent)
        }
        XCTAssertEqual(BotReplyArchiveAdapter.resolve(conversation: conversation, proofIntent: intent,
            state: state, currentGeneration: 7, committedCoverageGeneration: 4, in: realm), .none)
    }

    func testMissingRowsStaleScopeAndUnknownBoundaryReturnUnknown() throws {
        let (realm, intent, state) = try fixture()
        XCTAssertEqual(BotReplyArchiveAdapter.resolve(conversation: conversation, proofIntent: intent,
            state: state, currentGeneration: 8, committedCoverageGeneration: 4, in: realm), .unknown)
        try realm.write { realm.delete(realm.object(ofType: MessageStorageItem.self, forPrimaryKey: "new")!) }
        XCTAssertEqual(BotReplyArchiveAdapter.resolve(conversation: conversation, proofIntent: intent,
            state: state, currentGeneration: 7, committedCoverageGeneration: 4, in: realm), .unknown)
        try realm.write {
            _ = BotReplyKeyboardBoundaryStore.markUnknown(scope: .init(owner: conversation.owner, peer: conversation.jid), in: realm)
        }
        XCTAssertEqual(BotReplyArchiveAdapter.resolve(conversation: conversation, proofIntent: intent,
            state: state, currentGeneration: 7, committedCoverageGeneration: 4, in: realm), .unknown)
    }

    func testUnknownBoundaryAndUnanchoredIncomingDisableProjection() throws {
        let (realm, intent, state) = try fixture()
        try realm.write {
            _ = BotReplyKeyboardBoundaryStore.markUnknown(
                scope: .init(owner: conversation.owner, peer: conversation.jid), in: realm)
        }
        XCTAssertEqual(BotReplyArchiveAdapter.resolve(conversation: conversation, proofIntent: intent,
            state: state, currentGeneration: 7, committedCoverageGeneration: 4, in: realm), .unknown)
        try realm.write {
            BotReplyKeyboardBoundaryStore.remove(scope: .init(owner: conversation.owner, peer: conversation.jid), in: realm)
            let live = MessageStorageItem()
            live.primary = "live-unanchored"
            live.owner = conversation.owner
            live.opponent = conversation.jid
            live.conversationType = .regular
            live.outgoing = false
            realm.add(live)
        }
        XCTAssertEqual(BotReplyArchiveAdapter.resolve(conversation: conversation, proofIntent: intent,
            state: state, currentGeneration: 7, committedCoverageGeneration: 4, in: realm), .unknown)
    }

    func testDifferentAccountIntentCannotAuthorizeRows() throws {
        let (realm, _, state) = try fixture()
        let other = ArchiveConversationKey(owner: "bob@example.test", jid: conversation.jid, conversationType: .regular)
        let intent = ArchiveWindowIntent(conversation: other, locator: .latest, contextBefore: 30,
                                         contextAfter: 0, priority: .visibleIntegrity)
        XCTAssertEqual(BotReplyArchiveAdapter.resolve(conversation: conversation, proofIntent: intent,
            state: state, currentGeneration: 7, committedCoverageGeneration: 4, in: realm), .unknown)
    }

    func testSynchronizedHeadProofResolvesKeyboardOnlyWhileRevisionIsCurrent() throws {
        let (realm, intent, state) = try fixture()
        guard case .verified(let original) = state else { return XCTFail("Expected fixture proof") }
        let revision = UUID()
        let token = ArchiveFreshnessToken.synchronizedHead(connectionGeneration: 7,
            revision: revision, fingerprint: original.freshnessToken.fingerprint)
        let proof = ArchiveWindowState.verified(ArchiveWindowSnapshot(
            messagePrimaryIDs: original.messagePrimaryIDs, target: original.target,
            verifiedSegment: original.verifiedSegment, coverageGeneration: original.coverageGeneration,
            freshnessToken: token))
        try realm.write {
            let message = realm.object(ofType: MessageStorageItem.self, forPrimaryKey: "new")!
            message.archivedId = "a"
            message.messageId = "last"
            let chat = LastChatsStorageItem()
            chat.owner = conversation.owner
            chat.jid = conversation.jid
            chat.conversationType = .regular
            chat.primary = LastChatsStorageItem.genPrimary(jid: conversation.jid,
                owner: conversation.owner, conversationType: .regular)
            chat.isSynced = true
            chat.isInitialArchiveLoaded = true
            chat.archiveSyncHead = ChatArchiveSyncHead(stanzaID: "a", messageID: "last",
                awaitsFirstPage: false, revision: revision)
            realm.add(chat)
        }

        XCTAssertEqual(BotReplyArchiveAdapter.resolve(conversation: conversation, proofIntent: intent,
            state: proof, currentGeneration: 7, committedCoverageGeneration: 4, in: realm),
            .active(id: "new", revision: 1))
        let chat = try XCTUnwrap(realm.object(ofType: LastChatsStorageItem.self,
            forPrimaryKey: LastChatsStorageItem.genPrimary(jid: conversation.jid,
                owner: conversation.owner, conversationType: .regular)))
        try realm.write {
            chat.archiveSyncHead = ChatArchiveSyncHead(stanzaID: "a", messageID: "last", awaitsFirstPage: true)
            chat.isSynced = false
        }
        XCTAssertEqual(BotReplyArchiveAdapter.resolve(conversation: conversation, proofIntent: intent,
            state: proof, currentGeneration: 7, committedCoverageGeneration: 4, in: realm), .unknown)
    }

}
