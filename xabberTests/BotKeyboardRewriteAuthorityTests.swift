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
