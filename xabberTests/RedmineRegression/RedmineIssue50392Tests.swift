import XCTest
import RealmSwift
import XMPPFramework
@testable import xabber

final class RedmineIssue50392Tests: XCTestCase {
    // Regression coverage for https://redmine.redsolution.ru/issues/50392
    func testRedmineIssue50392_notificationsRegression() throws {
        // Arrange
        let owner = "romeo@example.org"
        let contact = "juliet@example.org"
        let sentCarbon = """
        <message from='romeo@example.org/laptop' to='romeo@example.org/ios' type='chat'>
          <sent xmlns='urn:xmpp:carbons:2'>
            <forwarded xmlns='urn:xmpp:forward:0'>
              <delay xmlns='urn:xmpp:delay' stamp='2018-04-18T12:00:00Z'/>
              <message from='romeo@example.org/laptop' to='juliet@example.org/mobile' type='chat' id='own-carbon-1'>
                <body>Sent while the phone was sleeping</body>
                <stanza-id xmlns='urn:xmpp:sid:0' by='romeo@example.org' id='own-archive-1'/>
              </message>
            </forwarded>
          </sent>
        </message>
        """

        // Act
        let firstPreview = try XCTUnwrap(
            PushNotificationArchiveParser.parseArchivedMessage(
                xmlString: sentCarbon,
                owner: owner
            )
        )
        let repeatedPreview = try XCTUnwrap(
            PushNotificationArchiveParser.parseArchivedMessage(
                xmlString: sentCarbon,
                owner: owner
            )
        )
        let decodedRoute = try XCTUnwrap(
            PushNotificationRoutePayload(userInfo: firstPreview.route.userInfo())
        )

        // Assert
        XCTAssertEqual(firstPreview.route.kind, .message)
        XCTAssertEqual(firstPreview.route.owner, owner)
        XCTAssertEqual(
            firstPreview.route.routeJid,
            contact,
            "A sent carbon must target the remote conversation, not the owner's own JID"
        )
        XCTAssertEqual(firstPreview.route.senderJid, owner)
        XCTAssertEqual(firstPreview.route.messageId, "own-carbon-1")
        XCTAssertEqual(firstPreview.route.stanzaId, "own-archive-1")
        XCTAssertEqual(firstPreview.body, "Sent while the phone was sleeping")
        XCTAssertEqual(decodedRoute, firstPreview.route)
        XCTAssertEqual(
            repeatedPreview.route,
            firstPreview.route,
            "A repeated carbon must retain one stable notification identity and route"
        )
        XCTAssertEqual(repeatedPreview.body, firstPreview.body)
    }
    func testSentCarbonPersistsOnceAsOutgoingWithoutUnread() throws {
        let owner = "carbon50392@example.org"
        let contact = "juliet@example.org"
        let previousConfiguration = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = Realm.Configuration(inMemoryIdentifier: "Redmine50392-\(UUID())")
        let realm = try WRealm.safe()
        let manager = MessageManager(withOwner: owner, activeStream: false)
        manager.unsubscribeReceiver()
        defer {
            manager.unsubscribeReceiver()
            Realm.Configuration.defaultConfiguration = previousConfiguration
        }
        let chat = LastChatsStorageItem()
        chat.owner = owner
        chat.jid = contact
        chat.conversationType = .regular
        chat.primary = LastChatsStorageItem.genPrimary(jid: contact, owner: owner, conversationType: .regular)
        try realm.write { realm.add(chat) }
        let timestamp = ISO8601DateFormatter().string(from: Date())
        let carbon = try XMPPMessage(xmlString: """
        <message xmlns='jabber:client' from='\(owner)/laptop' to='\(owner)/ios' type='chat'>
          <sent xmlns='urn:xmpp:carbons:2'><forwarded xmlns='urn:xmpp:forward:0'>
            <delay xmlns='urn:xmpp:delay' stamp='\(timestamp)'/>
            <message xmlns='jabber:client' from='\(owner)/laptop' to='\(contact)/mobile' type='chat' id='carbon-50392'>
              <body>Sent on another device</body>
              <origin-id xmlns='urn:xmpp:sid:0' id='carbon-50392'/>
              <stanza-id xmlns='urn:xmpp:sid:0' by='\(owner)' id='archive-50392'/>
            </message>
          </forwarded></sent>
        </message>
        """)

        manager.receiveCarbon(carbon)
        _ = manager.storeMessagesNow()
        realm.refresh()
        let stored = try XCTUnwrap(realm.objects(MessageStorageItem.self).first)
        XCTAssertEqual(realm.objects(MessageStorageItem.self).count, 1)
        XCTAssertEqual(stored.owner, owner)
        XCTAssertEqual(stored.opponent, contact)
        XCTAssertEqual(stored.body, "Sent on another device")
        XCTAssertEqual(stored.messageId, "carbon-50392")
        XCTAssertEqual(stored.archivedId, "archive-50392")
        XCTAssertTrue(stored.outgoing)
        XCTAssertFalse(stored.countsAsRuntimeUnread)
        XCTAssertEqual(chat.unread, 0)

        manager.receiveCarbon(carbon)
        _ = manager.storeMessagesNow()
        realm.refresh()
        XCTAssertEqual(realm.objects(MessageStorageItem.self).count, 1)
        XCTAssertEqual(chat.unread, 0)
    }

    func testFreshOutgoingMessageProducesNoLocalNotification() throws {
        let previousConfiguration = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = Realm.Configuration(inMemoryIdentifier: "Redmine50392-notification-\(UUID())")
        defer { Realm.Configuration.defaultConfiguration = previousConfiguration }
        let realm = try WRealm.safe()
        let message = MessageStorageItem()
        message.owner = "carbon50392@example.org"
        message.opponent = "juliet@example.org"
        message.messageId = "carbon-50392"
        message.archivedId = "archive-50392"
        message.body = "Sent on another device"
        message.legacyBody = message.body
        message.conversationType = .regular
        message.date = Date()
        message.sentDate = message.date
        message.outgoing = true
        message.isRead = false
        message.displayAs = .text
        var result: MessageStorageItem.SaveSideEffects?
        try realm.write { result = message.applyMessagePersistence(in: realm) }
        XCTAssertNotNil(result)
        XCTAssertNil(result?.notification)
        XCTAssertEqual(realm.objects(MessageStorageItem.self).count, 1)
    }

}
