import XCTest
import RealmSwift
import XMPPFramework
@testable import xabber

final class BotKeyboardRewriteAuthorityTests: XCTestCase {
    private var previous: Realm.Configuration!
    private let owner = "owner@example.test"
    private let peer = "bot@example.test"
    private var documents: [DDXMLDocument] = []

    override func setUp() {
        super.setUp()
        previous = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = .init(inMemoryIdentifier: UUID().uuidString)
    }

    override func tearDown() {
        Realm.Configuration.defaultConfiguration = previous
        super.tearDown()
    }

    private func message(type: ClientSynchronizationManager.ConversationType, id: String) throws -> MessageStorageItem {
        let row = MessageStorageItem()
        row.primary = id
        row.owner = owner
        row.opponent = peer
        row.archivedId = "same-archive-id"
        row.messageId = id
        row.conversationType = type
        row.body = "before"
        row.legacyBody = "before"
        let keyboard = MessageReferenceStorageItem()
        keyboard.kind = .keyboard
        row.references.append(keyboard)
        let realm = try WRealm.safe()
        try realm.write { realm.add(row) }
        return row
    }

    private func notification(from: String, conversation: String = "bot@example.test", type: String = "regular",
                              body: String = "after", childFrom: String = "bot@example.test",
                              extra: String = "") throws -> XMPPMessage {
        let document = try DDXMLDocument(xmlString: """
        <message xmlns='jabber:client' type='headline' from='\(from)' to='\(owner)'>
          <replace xmlns='https://xabber.com/protocol/rewrite#notify'
                   conversation='\(conversation)' type='\(type)' id='same-archive-id' version='new-version'>
            <message from='\(childFrom)' to='\(owner)'>
              <body xml:lang='ru'>\(body)</body>
              \(extra)
              <replaced xmlns='https://xabber.com/protocol/rewrite' stamp='2026-01-01T00:00:00Z'/>
            </message>
          </replace>
        </message>
        """, options: 0)
        documents.append(document)
        return XMPPMessage(from: try XCTUnwrap(document.rootElement()))
    }

    private func startReceipt(owner: String, peer: String, id: String) -> BotStartReceipt {
        let receipt = BotStartReceipt()
        receipt.primary = [peer, owner].prp()
        receipt.owner = owner
        receipt.jid = peer
        receipt.messageID = id
        receipt.subscriptionRequested = true
        receipt.subscriptionSession = "session"
        return receipt
    }

    private func startRow(owner: String, peer: String, id: String,
                          state: MessageStorageItem.MessageSendingState = .sended) -> MessageStorageItem {
        let row = MessageStorageItem()
        row.primary = "start-\(owner)-\(peer)-\(id)"
        row.owner = owner
        row.opponent = peer
        row.messageId = id
        row.archivedId = "archive-\(id)"
        row.mamArchiveId = "mam-\(id)"
        row.outgoing = true
        row.body = "/start"
        row.conversationType = .regular
        row.state = state
        return row
    }

    private func retractAll(from: String? = nil, to: String? = nil,
                            conversation: String = "bot@example.test",
                            type: String = "regular", version: String = "v2") throws -> XMPPMessage {
        let document = try DDXMLDocument(xmlString: """
        <message xmlns='jabber:client' type='headline' from='\(from ?? owner)' to='\(to ?? owner)'>
          <retract-all xmlns='https://xabber.com/protocol/rewrite#notify'
            conversation='\(conversation)' type='\(type)' version='\(version)'/>
        </message>
        """, options: 0)
        documents.append(document)
        return XMPPMessage(from: try XCTUnwrap(document.rootElement()))
    }

    func testConfirmedRetractAllReleasesOnlyMatchingDeliveredStartReceipt() throws {
        let realm = try WRealm.safe()
        let receipt = startReceipt(owner: owner, peer: peer, id: "start-a")
        let otherPeer = startReceipt(owner: owner, peer: "other@example.test", id: "start-b")
        let otherOwner = startReceipt(owner: "other@example.test", peer: peer, id: "start-c")
        let row = startRow(owner: owner, peer: peer, id: receipt.messageID)
        let chat = LastChatsStorageItem()
        chat.owner = owner
        chat.jid = peer
        chat.conversationType = .regular
        chat.setPrimary(withOwner: owner)
        chat.lastMessageId = row.messageId
        chat.syncSnapshotLastArchiveId = row.archivedId
        chat.lastMessage = row
        try realm.write { realm.add([receipt, otherPeer, otherOwner, row, chat] as [Object]) }

        XCTAssertTrue(MessageDeleteManager(withOwner: owner).readRetractAllNotify(try retractAll()))

        XCTAssertTrue(row.isInvalidated)
        XCTAssertEqual(receipt.messageID, "")
        XCTAssertTrue(receipt.subscriptionRequested)
        XCTAssertEqual(receipt.subscriptionSession, "session")
        XCTAssertEqual(otherPeer.messageID, "start-b")
        XCTAssertEqual(otherOwner.messageID, "start-c")
        XCTAssertEqual(chat.lastMessageId, "")
        XCTAssertNil(chat.syncSnapshotLastArchiveId)
        XCTAssertNil(chat.lastMessage)
    }

    func testRetractAllDoesNotClearUnmatchedSyncIdentity() throws {
        let realm = try WRealm.safe()
        let receipt = startReceipt(owner: owner, peer: peer, id: "start-a")
        let row = startRow(owner: owner, peer: peer, id: receipt.messageID)
        let chat = LastChatsStorageItem()
        chat.owner = owner
        chat.jid = peer
        chat.conversationType = .regular
        chat.setPrimary(withOwner: owner)
        chat.lastMessageId = "unknown-newer-message"
        chat.syncSnapshotLastArchiveId = "unknown-newer-archive"
        try realm.write { realm.add([receipt, row, chat] as [Object]) }

        XCTAssertTrue(MessageDeleteManager(withOwner: owner).readRetractAllNotify(try retractAll()))

        XCTAssertEqual(receipt.messageID, "")
        XCTAssertEqual(chat.lastMessageId, "unknown-newer-message")
        XCTAssertEqual(chat.syncSnapshotLastArchiveId, "unknown-newer-archive")
    }

    func testUntrustedOrInvalidRetractAllCannotReleaseStartReceipt() throws {
        for (from, to, version) in [("attacker@example.test", owner, "v2"),
                                    (owner, "other@example.test", "v2"),
                                    (owner, owner, "")] {
            let realm = try WRealm.safe()
            let receipt = startReceipt(owner: owner, peer: peer, id: "start-a")
            let row = startRow(owner: owner, peer: peer, id: receipt.messageID)
            try realm.write { realm.add([receipt, row] as [Object], update: .modified) }
            let packet = try retractAll(from: from, to: to, version: version)
            if version.isEmpty { packet.element(forName: "retract-all", xmlns: "https://xabber.com/protocol/rewrite#notify")?.removeAttribute(forName: "version") }

            _ = MessageDeleteManager(withOwner: owner).readRetractAllNotify(packet)

            XCTAssertEqual(receipt.messageID, "start-a", "from=\(from), to=\(to), version=\(version)")
            try realm.write { realm.delete(realm.objects(BotStartReceipt.self)); realm.delete(realm.objects(MessageStorageItem.self)) }
        }
    }

    func testRetractAllKeepsReceiptWhenStartIsStillPendingOrQueued() throws {
        for pendingQueue in [false, true] {
            let realm = try WRealm.safe()
            let receipt = startReceipt(owner: owner, peer: peer, id: "start-a")
            let row = startRow(owner: owner, peer: peer, id: receipt.messageID,
                               state: pendingQueue ? .sended : .sending)
            try realm.write {
                realm.add([receipt, row] as [Object], update: .modified)
                if pendingQueue {
                    let queued = OutgoingMessageQueueItem()
                    queued.primary = "pending-start"
                    queued.owner = owner
                    queued.conversationJid = peer
                    queued.conversationType = .regular
                    queued.originId = receipt.messageID
                    queued.state = .awaitingReceipt
                    realm.add(queued, update: .modified)
                }
            }

            XCTAssertTrue(MessageDeleteManager(withOwner: owner).readRetractAllNotify(try retractAll()))
            XCTAssertEqual(receipt.messageID, "start-a")
            try realm.write { realm.delete(realm.objects(BotStartReceipt.self)); realm.delete(realm.objects(OutgoingMessageQueueItem.self)) }
        }
    }

    func testRewriteAddingKeyboardRequiresSameAuthorityAsExistingKeyboard() throws {
        let row = try message(type: .regular, id: "regular")
        let realm = try WRealm.safe()
        try realm.write { row.references.removeAll() }
        let keyboard = """
        <reference xmlns='https://xabber.com/protocol/references' type='mutable' begin='0' end='5' xml:lang='ru'>
          <keyboard xmlns='https://xabber.com/protocol/bot-ui'><button type='send' label='Go' data='Go'/></keyboard>
        </reference>
        """
        let manager = MessageDeleteManager(withOwner: owner)
        let initial = manager.version
        XCTAssertTrue(manager.readRewriteNotify(try notification(from: "attacker@example.test", extra: keyboard)))
        XCTAssertEqual(row.body, "before")
        XCTAssertEqual(manager.version, initial)
        XCTAssertTrue(manager.readRewriteNotify(try notification(from: owner, extra: keyboard)))
        XCTAssertEqual(row.body, "after")
        XCTAssertEqual(row.references.filter { $0.kind == .keyboard }.count, 1)
        XCTAssertEqual(row.references.first?.botKeyboard?.language, "ru")
    }

    func testCanonicalElementCopyPreservesLanguageAndOtherNamespacedAttributes() throws {
        let document = try DDXMLDocument(xmlString: """
        <reference xmlns='https://xabber.com/protocol/references' xmlns:other='urn:example:test'
                   xml:lang='ru' other:marker='present'><other:child/></reference>
        """, options: 0)
        let source = try XCTUnwrap(document.rootElement())
        let copy = SCEReceivePolicy.canonicalElementCopy(source)
        let roundTripDocument = try DDXMLDocument(xmlString: copy.xmlString, options: 0)
        let roundTrip = try XCTUnwrap(roundTripDocument.rootElement())
        let attributes = try XCTUnwrap(roundTrip.attributes)
        XCTAssertTrue(attributes.contains { $0.localName == "lang" &&
            $0.uri == "http://www.w3.org/XML/1998/namespace" && $0.stringValue == "ru" })
        XCTAssertTrue(attributes.contains { $0.localName == "marker" &&
            $0.uri == "urn:example:test" && $0.stringValue == "present" })
        XCTAssertEqual((roundTrip.children ?? []).compactMap { $0 as? DDXMLElement }.first?.uri,
                       "urn:example:test")
    }

    func testSpoofedOwnerAndConflictingInnerSenderDoNotMutateOrAdvanceVersion() throws {
        let row = try message(type: .regular, id: "regular")
        let manager = MessageDeleteManager(withOwner: owner)
        let initial = manager.version
        for input in [try notification(from: "attacker@example.test"),
                      try notification(from: owner, childFrom: "attacker@example.test")] {
            XCTAssertTrue(manager.readRewriteNotify(input))
            XCTAssertEqual(row.body, "before")
            XCTAssertEqual(manager.version, initial)
        }
    }

    func testRewriteTargetsExactConversationType() throws {
        let regular = try message(type: .regular, id: "regular")
        let encrypted = try message(type: .omemo, id: "encrypted")
        let manager = MessageDeleteManager(withOwner: owner)
        XCTAssertTrue(manager.readRewriteNotify(try notification(from: owner)))
        XCTAssertEqual(regular.body, "after")
        XCTAssertEqual(encrypted.body, "before")
        XCTAssertEqual(BotReplyKeyboardBoundaryStore.read(
            scope: .init(owner: owner, peer: peer), in: try WRealm.safe()), .invalid)
    }

    func testRetractingKeyboardMarksOnlyItsAccountBoundaryUnknown() throws {
        let row = try message(type: .regular, id: "regular")
        let primary = row.primary
        let realm = try WRealm.safe()
        let otherScope = BotReplyKeyboardResolver.Scope(owner: "other@example.test", peer: peer)
        let otherSource = BotReplyKeyboardResolver.Source(
            scope: otherScope, id: "other", position: MessageHistoryOrderKey(
                primary: "other", archivedId: nil, messageId: "other", date: Date()
            ), revision: 1, state: .removed
        )
        try realm.write { XCTAssertTrue(BotReplyKeyboardBoundaryStore.advance(otherSource, in: realm)) }
        let document = try DDXMLDocument(xmlString: """
        <message xmlns='jabber:client' type='headline' from='\(owner)' to='\(owner)'>
          <retract-message xmlns='https://xabber.com/protocol/rewrite#notify'
            conversation='\(peer)' type='regular' id='same-archive-id' version='v2'/>
        </message>
        """, options: 0)
        documents.append(document)
        let notification = XMPPMessage(from: try XCTUnwrap(document.rootElement()))
        XCTAssertTrue(MessageDeleteManager(withOwner: owner).readRetractMessageNotify(notification))
        XCTAssertEqual(BotReplyKeyboardBoundaryStore.read(
            scope: .init(owner: owner, peer: peer), in: realm), .invalid)
        XCTAssertEqual(BotReplyKeyboardBoundaryStore.load(scope: otherScope, in: realm)?.id, "other")
        XCTAssertNil(realm.object(ofType: MessageStorageItem.self, forPrimaryKey: primary))
    }

    func testRetractAllDeletesReferencesOnlyForItsOwner() throws {
        let realm = try WRealm.safe()
        let otherOwner = "other@example.test"
        let removedMessage = MessageStorageItem()
        removedMessage.primary = "removed-message"
        removedMessage.owner = owner
        removedMessage.opponent = peer
        removedMessage.conversationType = .regular
        let keptMessage = MessageStorageItem()
        keptMessage.primary = "kept-message"
        keptMessage.owner = otherOwner
        keptMessage.opponent = peer
        keptMessage.conversationType = .regular
        let removedRef = MessageReferenceStorageItem()
        removedRef.owner = owner
        removedRef.jid = peer
        removedRef.conversationType = .regular
        let keptRef = MessageReferenceStorageItem()
        keptRef.owner = otherOwner
        keptRef.jid = peer
        keptRef.conversationType = .regular
        let rows: [Object] = [removedMessage, keptMessage, removedRef, keptRef]
        try realm.write { realm.add(rows) }
        let document = try DDXMLDocument(xmlString: """
        <message xmlns='jabber:client' type='headline' from='\(owner)' to='\(owner)'>
          <retract-all xmlns='https://xabber.com/protocol/rewrite#notify'
            conversation='\(peer)' type='regular' version='v2'/>
        </message>
        """, options: 0)
        documents.append(document)
        let notification = XMPPMessage(from: try XCTUnwrap(document.rootElement()))

        XCTAssertTrue(MessageDeleteManager(withOwner: owner).readRetractAllNotify(notification))
        XCTAssertTrue(removedMessage.isInvalidated)
        XCTAssertTrue(removedRef.isInvalidated)
        XCTAssertFalse(keptMessage.isInvalidated)
        XCTAssertFalse(keptRef.isInvalidated)
    }

    func testRewritePreservesBodyLanguageAndAcceptsExactServerDomain() throws {
        let row = try message(type: .regular, id: "regular")
        let manager = MessageDeleteManager(withOwner: owner)
        XCTAssertTrue(manager.readRewriteNotify(try notification(from: "example.test")))
        let realm = try WRealm.safe()
        let xml = try XCTUnwrap(realm.object(ofType: MessageStanzaStorageItem.self,
                                              forPrimaryKey: row.primary + "_stanza")?.stanza)
        let document = try DDXMLDocument(xmlString: xml, options: 0)
        let body = try XCTUnwrap(document.rootElement()?.element(forName: "body"))
        let language = body.attributes?.first { $0.localName == "lang" && $0.uri == "http://www.w3.org/XML/1998/namespace" }?.stringValue
        XCTAssertEqual(language, "ru", "stored XML: \(xml); attributes: \(body.attributes ?? [])")
    }
}
