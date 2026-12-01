import XCTest
import RealmSwift
import XMPPFramework
@testable import xabber

@MainActor
final class ForwardRewritePersistenceTests: XCTestCase {
    private let owner = "forward-edit-owner@example.test"
    private let peer = "edit-peer@example.test"
    private var previous: Realm.Configuration!
    private var realm: Realm!

    override func setUp() {
        super.setUp()
        previous = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = .init(inMemoryIdentifier: name)
        realm = try! WRealm.safe()
    }

    override func tearDown() {
        realm = nil
        Realm.Configuration.defaultConfiguration = previous
        super.tearDown()
    }

    func testSubmittedCommentKeepsConfirmedGraphUntilServerNotification() throws {
        let (manager, row) = try carrier()

        XCTAssertTrue(manager.editSimpleMessage("new 😀 & comment", primary: row.primary))

        XCTAssertEqual(row.body, "old comment")
        XCTAssertNil(row.editDate)
        XCTAssertEqual(row.inlineForwards.count, 1)
        XCTAssertEqual(row.inlineForwards.first?.parentId, row.primary)
        XCTAssertEqual(row.inlineForwards.first?.messageId, "original")
        let raw = try XCTUnwrap(MessageManager.preparedForwardingContent(for: row, in: realm))
        let ref = try XCTUnwrap(admittedInlineForwardReferences(in: raw).first)
        let original = try XCTUnwrap(inlineForwardPayloadMessage(from: ref)?.message)
        XCTAssertEqual(original.body, "Original text")
        XCTAssertEqual(original.element(forName: "extension", xmlns: "urn:example:original")?.stringValue, "keep")
        XCTAssertEqual(ForwardContactDataCodec.cards(in: raw).first?.jid, peer)
        XCTAssertEqual(parseInlineMessages(raw, parentId: row.primary, jid: peer, owner: owner).first?.body,
                       row.inlineForwards.first?.body)
        XCTAssertTrue(raw.body?.hasSuffix("old comment") == true)
    }

    func testMissingRawRejectsEditWithoutChangingCurrentGraphOrComment() throws {
        let (manager, row) = try carrier()
        row.originalStanza = nil
        let stored = try XCTUnwrap(realm.object(ofType: MessageStanzaStorageItem.self, forPrimaryKey: row.primary + "_stanza"))
        try realm.write { realm.delete(stored) }

        XCTAssertFalse(manager.editSimpleMessage("must stay in draft", primary: row.primary))

        XCTAssertEqual(row.body, "old comment")
        XCTAssertEqual(row.inlineForwards.first?.messageId, "original")
        XCTAssertNil(row.editDate)
    }

    func testForeignOwnerCannotEditPreparedForwardingCarrier() throws {
        let (_, row) = try carrier()
        let foreignManager = MessageManager(withOwner: "another-edit-owner@example.test", activeStream: false)

        XCTAssertFalse(foreignManager.editSimpleMessage("wrong owner", primary: row.primary))

        XCTAssertEqual(row.body, "old comment")
        XCTAssertNil(row.editDate)
    }

    func testInvalidOriginalRangeRejectsReplacementWithoutChangingProjection() throws {
        let (manager, row) = try carrier()
        let raw = try XCTUnwrap(MessageManager.preparedForwardingContent(for: row, in: realm))
        let ref = try XCTUnwrap(admittedInlineForwardReferences(in: raw).first)
        ref.removeAttribute(forName: "end")
        ref.addAttribute(withName: "end", integerValue: 999_999)
        row.originalStanza = nil
        try realm.write {
            realm.object(ofType: MessageStanzaStorageItem.self, forPrimaryKey: row.primary + "_stanza")?.stanza = raw.xmlString
        }

        XCTAssertFalse(manager.editSimpleMessage("replacement", primary: row.primary))

        XCTAssertEqual(row.body, "old comment")
        XCTAssertEqual(row.inlineForwards.first?.messageId, "original")
        XCTAssertNil(row.editDate)
    }

    func testPreparedTrailingPlainCommentStaysConfirmedUntilNotification() throws {
        let (manager, row) = try carrier(donatedOnly: true)
        XCTAssertTrue(row.inlineForwards.isEmpty)

        XCTAssertTrue(manager.editSimpleMessage("edited plain comment", primary: row.primary))

        XCTAssertEqual(row.body, "old comment")
        let raw = try XCTUnwrap(MessageManager.preparedForwardingContent(for: row, in: realm))
        XCTAssertEqual(raw.body, "old comment")
        XCTAssertTrue(admittedInlineForwardReferences(in: raw).isEmpty)
    }

    func testVerifiedOwnSentEncryptedHistoryEditDoesNotMutateConfirmedContent() throws {
        let (manager, row, _) = try receivedEncryptedCarrier(verified: true)

        XCTAssertTrue(manager.editSimpleMessage("verified history edit", primary: row.primary))

        let edited = try XMPPMessage(xmlString: storedXML(row))
        XCTAssertEqual(SCEReceivePolicy.children(of: edited, named: "encrypted", xmlns: "urn:xmpp:omemo:2").count, 1)
        XCTAssertEqual(SCEReceivePolicy.children(of: edited, named: "encryption", xmlns: "urn:xmpp:eme:0")
            .filter { $0.attributeStringValue(forName: "namespace") == "urn:xmpp:omemo:2" }.count, 1)
        XCTAssertNotNil(edited.element(forName: "encryption", xmlns: "urn:example:opaque"))
        XCTAssertEqual(row.body, "old comment")
        XCTAssertEqual(row.inlineForwards.count, 1)
        let reference = try XCTUnwrap(admittedInlineForwardReferences(in: edited).first)
        let original = try XCTUnwrap(inlineForwardPayloadMessage(from: reference)?.message)
        XCTAssertEqual(original.elementID, "original")
        XCTAssertEqual(original.body, "Original text")
        XCTAssertEqual(original.element(forName: "extension", xmlns: "urn:example:original")?.stringValue, "keep")
        XCTAssertEqual(ForwardContactDataCodec.cards(in: edited).first?.jid, peer)
    }

    func testMissingEncryptedHistoryProofRejectsEditBeforeChangingLocalOrRawContent() throws {
        let (manager, row, raw) = try receivedEncryptedCarrier(verified: false)

        XCTAssertFalse(manager.editSimpleMessage("unverified edit", primary: row.primary))

        XCTAssertEqual(row.body, "old comment")
        XCTAssertNil(row.editDate)
        XCTAssertEqual(try storedXML(row), raw)
        XCTAssertEqual(row.inlineForwards.first?.messageId, "original")
    }

    func testStaleEncryptedHistoryProofCannotAuthorizeChangedOpaqueContent() throws {
        let (manager, row, _) = try receivedEncryptedCarrier(verified: true)
        let changed = try XMPPMessage(xmlString: storedXML(row))
        changed.element(forName: "encryption", xmlns: "urn:example:opaque")?.stringValue = "changed"
        try realm.write {
            realm.object(ofType: MessageStanzaStorageItem.self, forPrimaryKey: row.primary + "_stanza")?.stanza = changed.xmlString
        }

        XCTAssertFalse(manager.editSimpleMessage("stale proof edit", primary: row.primary))

        XCTAssertEqual(row.body, "old comment")
        XCTAssertNil(row.editDate)
        XCTAssertEqual(try storedXML(row), changed.xmlString)
    }


    func testLocalRetractHidesMessageBeforeTransportAndKeepsOtherOwner() throws {
        let (_, row) = try carrier()
        let other = MessageStorageItem(value: row)
        other.owner = "other@example.test"
        other.primary = "other-account-row"
        try realm.write { realm.add(other) }

        let selected = Set([row.primary, other.primary])
        let hidden = try MessageDeleteManager.hideLocally(primaries: selected, owner: owner, in: realm)
        _ = try MessageDeleteManager.hideLocally(primaries: selected, owner: owner, in: realm)

        XCTAssertEqual(hidden, [row.primary])
        XCTAssertTrue(row.isDeleted)
        XCTAssertFalse(other.isDeleted)
        XCTAssertNotNil(realm.object(ofType: MessageStorageItem.self, forPrimaryKey: row.primary))
    }

    func testLocalRetractDoesNotWaitForIQAndWrongStreamCannotCompleteIt() throws {
        let (_, row) = try carrier()
        let stream = CapturingRewriteStream()
        stream.myJID = XMPPJID(string: owner + "/phone")
        let wrongStream = CapturingRewriteStream()
        wrongStream.myJID = XMPPJID(string: owner + "/desktop")
        let manager = MessageDeleteManager(withOwner: owner)
        var callbackAvailability: [Bool] = []
        stream.onSend = { _ in XCTAssertTrue(row.isDeleted) }

        manager.deleteMessage(stream, primary: row.primary, symmetric: true) { _, success in
            callbackAvailability.append(success)
        }

        XCTAssertTrue(row.isDeleted)
        XCTAssertTrue(callbackAvailability.isEmpty)
        let iq = try XCTUnwrap(stream.sentIQs.first)
        let operation = try XCTUnwrap(iq.element(forName: "retract-message", xmlns: MessageDeleteManager.namespace))
        XCTAssertEqual(iq.to?.bare, owner)
        XCTAssertEqual(operation.attributeStringValue(forName: "conversation"), peer)
        XCTAssertEqual(operation.attributeStringValue(forName: "symmetric"), "true")
        let sid = try XCTUnwrap(operation.element(forName: "stanza-id", xmlns: "urn:xmpp:sid:0"))
        XCTAssertEqual(sid.attributeStringValue(forName: "by"), owner)
        XCTAssertEqual(sid.attributeStringValue(forName: "id"), "archive-carrier")

        let response = XMPPIQ(iqType: .result, to: nil, elementID: iq.elementID, child: nil)
        XCTAssertFalse(manager.readSuccess(response, sourceStream: wrongStream))
        XCTAssertTrue(callbackAvailability.isEmpty)
        XCTAssertTrue(manager.readSuccess(response, sourceStream: stream))
        XCTAssertFalse(manager.readSuccess(response, sourceStream: stream))
        XCTAssertEqual(callbackAvailability, [true])
        XCTAssertTrue(row.isDeleted)
    }

    func testItemNotFoundPreservesLocalVisibilityChoiceAndReportsServerFailure() throws {
        let (_, row) = try carrier()
        let stream = CapturingRewriteStream()
        stream.myJID = XMPPJID(string: owner + "/phone")
        let manager = MessageDeleteManager(withOwner: owner)
        var rejected = false
        manager.deleteMessage(stream, primary: row.primary, symmetric: false) { error, success in
            rejected = error != nil && !success
        }
        let iqID = try XCTUnwrap(stream.sentIQs.first?.elementID)
        let response = XMPPIQ(from: try DDXMLElement(xmlString: """
        <iq type='error' from='\(owner)' id='\(iqID)'>
          <error type='cancel'><item-not-found xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error>
        </iq>
        """))

        XCTAssertTrue(manager.readError(response, sourceStream: stream))
        XCTAssertTrue(rejected)
        XCTAssertTrue(row.isDeleted)
        XCTAssertNotNil(realm.object(ofType: MessageStorageItem.self, forPrimaryKey: row.primary))
    }

    func testWideRetractImmediatelyHidesOnlyArchivedRowsInConfirmedHistory() throws {
        let cutoff = Date(timeIntervalSince1970: 1_000)
        let archived = MessageStorageItem()
        archived.primary = "archived"
        archived.owner = owner
        archived.opponent = peer
        archived.conversationType = .regular
        archived.date = cutoff.addingTimeInterval(-1)
        archived.archivedId = "sid-before"
        let draft = MessageStorageItem(value: archived)
        draft.primary = "draft"
        draft.archivedId = ""
        let newer = MessageStorageItem(value: archived)
        newer.primary = "newer"
        newer.archivedId = "sid-after"
        newer.date = cutoff.addingTimeInterval(1)
        let omemo = MessageStorageItem(value: archived)
        omemo.primary = "encrypted"
        omemo.conversationType = .omemo
        try realm.write {
            for item in [archived, draft, newer, omemo] { realm.add(item) }
        }

        let manager = MessageDeleteManager(withOwner: owner)
        let stream = CapturingRewriteStream()
        stream.myJID = XMPPJID(string: owner)
        var result: Bool?
        manager.deleteAllMessages(stream, jid: peer, conversationType: .regular,
                                  confirmedThrough: cutoff) { _, success in result = success }

        XCTAssertTrue(archived.isDeleted)
        XCTAssertFalse(draft.isDeleted)
        XCTAssertFalse(newer.isDeleted)
        XCTAssertFalse(omemo.isDeleted)
        XCTAssertTrue(stream.sentIQs.isEmpty, "A newly archived message widened the confirmed scope")
        XCTAssertEqual(result, false)
    }

    private final class CapturingRewriteStream: XMPPStream {
        var onSend: ((XMPPIQ) -> Void)?
        var sentIQs: [XMPPIQ] = []
        override var isAuthenticated: Bool { true }

        override func send(_ element: DDXMLElement) {
            guard let iq = element as? XMPPIQ else { return }
            sentIQs.append(iq)
            onSend?(iq)
        }
    }

    private func receivedEncryptedCarrier(verified: Bool) throws -> (MessageManager, MessageStorageItem, String) {
        let (manager, row) = try carrier()
        let raw = try XMPPMessage(xmlString: storedXML(row))
        raw.addChild(try DDXMLElement(xmlString: "<encrypted xmlns='urn:xmpp:omemo:2'><header sid='42'/><payload>old ciphertext</payload></encrypted>"))
        raw.addChild(try DDXMLElement(xmlString: "<encryption xmlns='urn:xmpp:eme:0' namespace='urn:xmpp:omemo:2' name='OMEMO'/>"))
        raw.addChild(try DDXMLElement(xmlString: "<encryption xmlns='urn:example:opaque'>keep opaque</encryption>"))
        row.originalStanza = raw
        row.incomingEncryption = verified ? .authenticatedSCE(profile: .omemo2) : .unverifiedOMEMO
        try realm.write {
            row.systemMetadata = nil
            row.conversationType = .omemo
            row.storeStanza(in: realm)
        }
        let saved = try storedXML(row)
        XCTAssertEqual(row.canForwardAuthenticatedPlaintext(stanzaXML: saved, owner: owner), verified)
        row.originalStanza = nil
        row.incomingEncryption = .plaintext
        return (manager, row, saved)
    }

    private func storedXML(_ row: MessageStorageItem) throws -> String {
        try XCTUnwrap(realm.object(ofType: MessageStanzaStorageItem.self, forPrimaryKey: row.primary + "_stanza")).stanza
    }

    private func carrier(donatedOnly: Bool = false) throws -> (MessageManager, MessageStorageItem) {
        let source = MessageStorageItem()
        source.primary = "edit-source"
        source.owner = owner
        source.opponent = peer
        source.messageId = "original"
        source.sentDate = Date(timeIntervalSince1970: 1)
        let raw = MessageStanzaStorageItem()
        raw.set(source.messageId, for: owner, with: """
        <message xmlns='jabber:client' from='\(peer)/phone' to='\(owner)' type='chat' id='original'>
          <body>Original text</body><extension xmlns='urn:example:original'>keep</extension>
        </message>
        """, at: source.sentDate, primary: source.primary)
        if donatedOnly {
            let original = try XMPPMessage(xmlString: raw.stanza)
            let snapshot = ForwardSourceSnapshot(message: original, date: source.sentDate, selectionID: "original")
            let second = XMPPMessage(from: original.copy() as! DDXMLElement)
            second.removeAttribute(forName: "id")
            second.addAttribute(withName: "id", stringValue: "second-original")
            let secondSnapshot = ForwardSourceSnapshot(message: second, date: source.sentDate, selectionID: "second-original")
            let unit = try XCTUnwrap(ForwardSendPlanner.plan(sources: [snapshot, secondSnapshot], comment: "").first)
            let wrapper = XMPPMessage(messageType: .chat, to: XMPPJID(string: owner), elementID: "selected-carrier", child: nil)
            wrapper.setXmlns("jabber:client")
            wrapper.addAttribute(withName: "from", stringValue: peer)
            unit.appendContent(to: wrapper)
            raw.stanza = wrapper.xmlString
            source.messageId = "selected-carrier"
        }
        try realm.write { realm.add(source); realm.add(raw) }
        let manager = MessageManager(withOwner: owner, activeStream: false)
        let id = manager.sendSimpleMessage("old comment", to: peer, forwarded: [source.primary], conversationType: .regular)
        let row = try XCTUnwrap(realm.object(ofType: MessageStorageItem.self,
                                             forPrimaryKey: MessageStorageItem.genPrimary(messageId: id, owner: owner)))
        let archived = try XMPPMessage(xmlString: storedXML(row))
        archived.addChild(try DDXMLElement(xmlString: """
        <stanza-id xmlns='urn:xmpp:sid:0' by='\(owner)' id='archive-carrier'/>
        """))
        row.originalStanza = archived
        try realm.write {
            row.archivedId = "archive-carrier"
            row.storeStanza(in: realm)
        }
        return (manager, row)
    }
}
