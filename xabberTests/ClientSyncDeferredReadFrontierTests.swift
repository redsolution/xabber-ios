import XCTest
import RealmSwift
import XMPPFramework
@testable import xabber

final class ClientSyncDeferredReadFrontierTests: XCTestCase {
    private let owner = "reader@example.test"
    private let peer = "peer@example.test"

    private func iq(_ conversations: String, id: String = "request-1") throws -> XMPPIQ {
        let xml = "<iq type='result' id='\(id)' from='reader@example.test'><query xmlns='https://xabber.com/protocol/synchronization'>\(conversations)</query></iq>"
        return XMPPIQ(from: try XCTUnwrap(DDXMLDocument(xmlString: xml, options: 0).rootElement()))
    }

    private func conversation(_ jid: String, after: String, type: String = ClientSynchronizationManager.ConversationType.regular.rawValue) -> String {
        "<conversation jid='\(jid)' type='\(type)' status='active'><metadata node='https://xabber.com/protocol/synchronization'><unread count='0' after='\(after)'/></metadata></conversation>"
    }

    func testOnlyExactScopedSingleConversationSuppliesAfter() throws {
        let response = try iq(conversation(peer, after: "server-id"))
        XCTAssertEqual(ClientSyncDeferredReadFrontierParser.after(in: response, owner: owner, jid: peer,
            type: .regular), "server-id")
        XCTAssertNil(ClientSyncDeferredReadFrontierParser.after(in: response, owner: owner,
            jid: "other@example.test", type: .regular))
        let duplicate = try iq(conversation(peer, after: "a") + conversation(peer, after: "b"))
        XCTAssertNil(ClientSyncDeferredReadFrontierParser.after(in: duplicate, owner: owner, jid: peer, type: .regular))
        let wrongType = try iq(conversation(peer, after: "a", type: ClientSynchronizationManager.ConversationType.group.rawValue))
        XCTAssertNil(ClientSyncDeferredReadFrontierParser.after(in: wrongType, owner: owner, jid: peer, type: .regular))
    }

    func testCorrelatedCurrentStreamAndGenerationAreRequired() throws {
        let tracker = ClientSyncDeferredReadFrontierRequests()
        let stream = XMPPStream(), foreign = XMPPStream()
        XCTAssertTrue(tracker.begin(id: "request-1", owner: owner, jid: peer, type: .regular,
            stream: stream, generation: 42))
        let response = try iq(conversation(peer, after: "server-id"))
        XCTAssertNil(tracker.consume(response, stream: foreign, generation: 42))
        XCTAssertNil(tracker.consume(response, stream: stream, generation: 43))
        XCTAssertNotNil(tracker.consume(response, stream: stream, generation: 42))
        XCTAssertNil(tracker.consume(response, stream: stream, generation: 42), "An IQ witness is single use")
    }

    func testWrongAndPreexistingIQCannotBecomeWitness() throws {
        let tracker = ClientSyncDeferredReadFrontierRequests()
        let stream = XMPPStream()
        XCTAssertTrue(tracker.begin(id: "new-request", owner: owner, jid: peer, type: .regular,
            stream: stream, generation: 1))
        XCTAssertNil(tracker.consume(try iq(conversation(peer, after: "server-id"), id: "old-request"),
            stream: stream, generation: 1))
        XCTAssertNotNil(tracker.consume(try iq(conversation(peer, after: "server-id"), id: "new-request"),
            stream: stream, generation: 1))
    }

    func testAfterRequiresUniqueOwnerQualifiedStoredStanzaMapping() throws {
        let realm = try Realm(configuration: .init(inMemoryIdentifier: UUID().uuidString))
        func add(_ primary: String, by: String, archive: String) throws {
            let item = MessageStorageItem()
            item.primary = primary; item.owner = owner; item.opponent = peer
            item.conversationType = .regular; item.mamArchiveId = archive; item.archivedId = "server-id"; item.messageId = primary
            let stanza = MessageStanzaStorageItem()
            stanza.primary = "\(primary)_stanza"; stanza.owner = owner; stanza.messageId = primary
            stanza.stanza = "<message from='\(peer)' to='\(owner)' id='\(primary)'><stanza-id xmlns='urn:xmpp:sid:0' by='\(by)' id='server-id'/></message>"
            try realm.write { realm.add(item); realm.add(stanza) }
        }
        try add("foreign-issuer", by: peer, archive: "archive-foreign")
        XCTAssertNil(ClientSyncDeferredReadFrontierParser.cursor(forAfter: "server-id", owner: owner,
            jid: peer, type: .regular, in: realm))
        try add("matching", by: owner, archive: "archive-valid")
        XCTAssertEqual(ClientSyncDeferredReadFrontierParser.cursor(forAfter: "server-id", owner: owner,
            jid: peer, type: .regular, in: realm)?.rawValue, "archive-valid")
        try add("duplicate", by: owner, archive: "archive-duplicate")
        XCTAssertNil(ClientSyncDeferredReadFrontierParser.cursor(forAfter: "server-id", owner: owner,
            jid: peer, type: .regular, in: realm))
    }

    func testMappingRejectsMismatchedStanzaAndAmbiguousArchiveCursor() throws {
        let realm = try Realm(configuration: .init(inMemoryIdentifier: UUID().uuidString))
        let message = MessageStorageItem()
        message.primary = "row"; message.owner = owner; message.opponent = peer
        message.messageId = "original"; message.archivedId = "server-id"; message.mamArchiveId = "cursor"
        message.conversationType = .regular
        let stored = MessageStanzaStorageItem()
        stored.primary = "row_stanza"; stored.owner = owner; stored.messageId = "other"
        stored.stanza = "<message from='\(peer)' to='\(owner)' id='original'><stanza-id xmlns='urn:xmpp:sid:0' by='\(owner)' id='server-id'/></message>"
        try realm.write { realm.add(message); realm.add(stored) }
        XCTAssertNil(ClientSyncDeferredReadFrontierParser.cursor(forAfter: "server-id", owner: owner, jid: peer, type: .regular, in: realm))
        try realm.write { stored.messageId = "original"; stored.stanza = "<message from='impostor@example.test' to='\(owner)' id='original'><stanza-id xmlns='urn:xmpp:sid:0' by='\(owner)' id='server-id'/></message>" }
        XCTAssertNil(ClientSyncDeferredReadFrontierParser.cursor(forAfter: "server-id", owner: owner, jid: peer, type: .regular, in: realm))
        try realm.write { stored.stanza = "<message from='\(peer)' to='\(owner)' id='original'><stanza-id xmlns='urn:xmpp:sid:0' by='\(owner)' id='server-id'/></message>" }
        let duplicate = MessageStorageItem()
        duplicate.primary = "duplicate-cursor"; duplicate.owner = owner; duplicate.opponent = peer
        duplicate.conversationType = .regular; duplicate.mamArchiveId = "cursor"
        try realm.write { realm.add(duplicate) }
        XCTAssertNil(ClientSyncDeferredReadFrontierParser.cursor(forAfter: "server-id", owner: owner, jid: peer, type: .regular, in: realm))
    }
}
