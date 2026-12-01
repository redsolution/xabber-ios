import XCTest
import XMPPFramework
import RealmSwift
@testable import xabber

final class BotKeyboardIdentityRevisionTests: XCTestCase {
    private func stanza(id: String = "source-id", origin: String = "", action: String = "A") throws -> XMPPMessage {
        try XMPPMessage(xmlString: """
        <message xmlns='jabber:client' type='chat' from='bot@example.org/device' to='owner@example.org/device' id='\(id)'>
          \(origin)
          <stanza-id xmlns='urn:xmpp:sid:0' by='owner@example.org' id='server-id'/>
          <body>Choose</body>
          <reference xmlns='https://xabber.com/protocol/references' type='mutable' begin='0' end='6'>
            <keyboard xmlns='https://xabber.com/protocol/bot-ui'><button type='send' label='Go' data='\(action)'/></keyboard>
          </reference>
        </message>
        """)
    }

    private func incoming(_ stanza: XMPPMessage) -> MessageStorageItem {
        let item = MessageStorageItem()
        item.configureIncomingMessage(stanza, owner: "owner@example.org", opponent: "bot@example.org",
                                      outgoing: false, isRead: false, date: Date())
        return item
    }

    func testCallbackSourcePrefersDirectOriginThenOriginalMessageID() throws {
        let origin = "<origin-id xmlns='urn:xmpp:sid:0' id='origin'/>"
        XCTAssertEqual(incoming(try stanza(origin: origin)).botKeyboardCallbackSourceID, "origin")
        XCTAssertEqual(incoming(try stanza()).botKeyboardCallbackSourceID, "source-id")
        XCTAssertNil(incoming(try stanza(id: "")).botKeyboardCallbackSourceID)
    }

    func testDuplicateOrInvalidOriginNeverFallsBackToServerOrMessageID() throws {
        let duplicate = "<origin-id xmlns='urn:xmpp:sid:0' id='a'/><origin-id xmlns='urn:xmpp:sid:0' id='b'/>"
        XCTAssertNil(incoming(try stanza(origin: duplicate)).botKeyboardCallbackSourceID)
        let missing = "<origin-id xmlns='urn:xmpp:sid:0'/>"
        XCTAssertNil(incoming(try stanza(origin: missing)).botKeyboardCallbackSourceID)
    }

    func testReplayAndABAIncrementRevisionWithoutReplacingSourceID() throws {
        let item = incoming(try stanza(origin: "<origin-id xmlns='urn:xmpp:sid:0' id='original'/>"))
        XCTAssertEqual(item.botKeyboardRevision, 1)
        _ = item.editMessage(try stanza(id: "replacement", action: "A"), editDate: Date())
        XCTAssertEqual(item.botKeyboardRevision, 1)
        _ = item.editMessage(try stanza(id: "replacement", action: "B"), editDate: Date())
        XCTAssertEqual(item.botKeyboardRevision, 2)
        _ = item.editMessage(try stanza(id: "replacement", action: "A"), editDate: Date())
        XCTAssertEqual(item.botKeyboardRevision, 3)
        XCTAssertEqual(item.botKeyboardCallbackSourceID, "original")
    }

    func testAlreadyReplacedArchiveMessageWithoutOriginHasNoCallbackIdentity() throws {
        let replacement = "<replaced xmlns='https://xabber.com/protocol/rewrite' stamp='2026-01-01T00:00:00Z'/>"
        XCTAssertNil(incoming(try stanza(id: "replacement", origin: replacement)).botKeyboardCallbackSourceID)
    }

    func testLateOriginalReplayKeepsPersistedRevisionAfterReopen() throws {
        let configuration = Realm.Configuration(inMemoryIdentifier: UUID().uuidString)
        let keeper = try Realm(configuration: configuration)
        let original = try stanza(origin: "<origin-id xmlns='urn:xmpp:sid:0' id='original'/>")
        let item = incoming(original)
        let primary = item.primary
        try autoreleasepool {
            let realm = try Realm(configuration: configuration)
            try realm.write {
                realm.add(item)
                _ = item.editMessage(try stanza(action: "B"), editDate: Date())
                _ = item.editMessage(try stanza(action: "A"), editDate: Date())
            }
            XCTAssertEqual(item.botKeyboardRevision, 3)
            let replay = incoming(original)
            try realm.write { _ = replay.applyMessagePersistence(in: realm, silentNotifications: true) }
        }
        let reopened = try Realm(configuration: configuration)
        let stored = try XCTUnwrap(reopened.object(ofType: MessageStorageItem.self, forPrimaryKey: primary))
        XCTAssertEqual(stored.botKeyboardRevision, 3)
        XCTAssertEqual(stored.botKeyboardCallbackSourceID, "original")
        XCTAssertEqual(keeper.configuration.inMemoryIdentifier, configuration.inMemoryIdentifier)
    }

    func testSchema33UpgradePreservesExistingMessageAndInitializesIdentity() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("bot-keyboard-migration-\(UUID().uuidString).realm")
        defer {
            var cleanup = Realm.Configuration(fileURL: url)
            cleanup.schemaVersion = XabberRealmSchema.current
            try? Realm.deleteFiles(for: cleanup)
        }
        let old = Realm.Configuration(fileURL: url, schemaVersion: 33)
        try autoreleasepool {
            let realm = try Realm(configuration: old)
            let row = MessageStorageItem()
            row.primary = "legacy-message"
            row.owner = "owner@example.org"
            row.opponent = "bot@example.org"
            row.legacyBody = "Original fallback"
            try realm.write { realm.add(row) }
        }
        var current = makeRealmMigrationConfiguration(scheme: XabberRealmSchema.current)
        current.fileURL = url
        try autoreleasepool {
            let realm = try Realm(configuration: current)
            let row = try XCTUnwrap(realm.object(ofType: MessageStorageItem.self, forPrimaryKey: "legacy-message"))
            XCTAssertEqual(row.legacyBody, "Original fallback")
            XCTAssertNil(row.botKeyboardCallbackSourceID)
            XCTAssertEqual(row.botKeyboardRevision, 0)
        }
    }
}
