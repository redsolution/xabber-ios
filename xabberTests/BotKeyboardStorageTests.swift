import XCTest
import RealmSwift
import XMPPFramework
@testable import xabber

final class BotKeyboardStorageTests: XCTestCase {
    private var document: DDXMLDocument?

    func testKeyboardReferenceRoundTripsThroughRealm() throws {
        let xml = """
        <reference xmlns='https://xabber.com/protocol/references' type='mutable' begin='0' end='4'>
          <keyboard xmlns='https://xabber.com/protocol/bot-ui' type='reply' one-time='true'>
            <button type='send' label='Go' data='Go'/>
          </keyboard>
        </reference>
        """
        document = try DDXMLDocument(xmlString: xml, options: 0)
        let keyboard = try XCTUnwrap(BotKeyboardParser.parse(reference: try XCTUnwrap(document?.rootElement())))
        let reference = MessageReferenceStorageItem()
        reference.primary = "account-message-keyboard"
        reference.owner = "account@example.org"
        reference.jid = "bot@example.org"
        reference.kind = .keyboard
        try reference.setBotKeyboard(keyboard)

        let configuration = Realm.Configuration(inMemoryIdentifier: UUID().uuidString)
        let realm = try Realm(configuration: configuration)
        try realm.write { realm.add(reference) }
        let saved = try XCTUnwrap(realm.object(ofType: MessageReferenceStorageItem.self, forPrimaryKey: reference.primary))
        XCTAssertEqual(saved.botKeyboard, keyboard)
        XCTAssertEqual(saved.owner, "account@example.org")
        XCTAssertEqual(saved.jid, "bot@example.org")
    }

    func testInvalidStoredKeyboardFailsClosed() {
        let reference = MessageReferenceStorageItem()
        reference.kind = .keyboard
        reference.botKeyboardData = Data("not-json".utf8)
        XCTAssertNil(reference.botKeyboard)
    }

    func testKeyboardDataIsIgnoredForOtherReferenceKinds() throws {
        let reference = MessageReferenceStorageItem()
        reference.botKeyboardData = Data("{}".utf8)
        reference.kind = .contact
        XCTAssertNil(reference.botKeyboard)
    }

    func testDisplaySnapshotCopiesKeyboardAndStorageRevisionTracksActionData() throws {
        let reference = MessageReferenceStorageItem()
        reference.kind = .keyboard
        let button = BotKeyboard.Button(id: nil, label: "Go", action: .send("one"), documentIndex: 0)
        let first = BotKeyboard(kind: .inline, begin: 0, end: 4, language: nil, oneTime: false,
                                placeholder: nil, rows: [[button]], hasRejectedButtons: false)
        try reference.setBotKeyboard(first)
        let message = MessageStorageItem()
        message.references.append(reference)
        let snapshot = ChatMessageReferenceSnapshot(reference)
        let revision = ChatMessageRichStorageRevision.capture(message, revealedSensitiveMediaPrimaries: [])
        let changed = BotKeyboard.Button(id: nil, label: "Go", action: .send("two"), documentIndex: 0)
        try reference.setBotKeyboard(BotKeyboard(kind: .inline, begin: 0, end: 4, language: nil, oneTime: false,
                                                  placeholder: nil, rows: [[changed]], hasRejectedButtons: false))
        XCTAssertEqual(snapshot.botKeyboard, first)
        XCTAssertNotEqual(revision, ChatMessageRichStorageRevision.capture(message, revealedSensitiveMediaPrimaries: []))
    }

    func testIncomingMessageRetainsFallbackAndStoresKeyboard() throws {
        let stanza = try XMPPMessage(xmlString: """
        <message xmlns='jabber:client' type='chat' from='bot@example.org/device' to='account@example.org/device' id='m1'>
          <body>Pick</body>
          <reference xmlns='https://xabber.com/protocol/references' type='mutable' begin='0' end='4'>
            <keyboard xmlns='https://xabber.com/protocol/bot-ui'>
              <button type='send' label='Go' data='Go'/>
            </keyboard>
          </reference>
        </message>
        """)
        let message = MessageStorageItem()
        message.conversationType = .regular
        message.configureIncomingMessage(stanza, owner: "account@example.org", opponent: "bot@example.org", outgoing: false, isRead: false, date: Date())
        XCTAssertEqual(message.body, "Pick")
        XCTAssertEqual(message.legacyBody, "Pick")
        XCTAssertEqual(message.references.filter { $0.kind == .keyboard }.count, 1)
        XCTAssertEqual(message.references.first?.botKeyboard?.rows.first?.first?.action, .send("Go"))
    }

    func testOtherMessageTypesAndRecipientsDoNotStoreKeyboard() throws {
        for (type, recipient) in [("groupchat", "account@example.org"), ("chat", "other@example.org")] {
            let stanza = try XMPPMessage(xmlString: """
            <message xmlns='jabber:client' type='\(type)' from='bot@example.org/device' to='\(recipient)/device' id='m1'>
              <body>Pick</body>
              <reference xmlns='https://xabber.com/protocol/references' type='mutable' begin='0' end='4'>
                <keyboard xmlns='https://xabber.com/protocol/bot-ui'><button type='send' label='Go' data='Go'/></keyboard>
              </reference>
            </message>
            """)
            let references = parseReferences(stanza, primary: "m1", jid: "bot@example.org", owner: "account@example.org")
            XCTAssertFalse(references.contains { $0.kind == .keyboard }, "\(type) \(recipient)")
        }
    }
}
