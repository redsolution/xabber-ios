import XCTest
import RealmSwift
import XMPPFramework
@testable import xabber

final class RedmineIssue51336Tests: XCTestCase {
    private let owner = "muc-test@example.org"
    private let sender = "room@conference.example.org"
    private var previousRealm: Realm.Configuration!
    private var previousLockedType = ""
    private var realm: Realm!
    private var manager: MessageManager!

    override func setUpWithError() throws {
        try super.setUpWithError()
        previousRealm = Realm.Configuration.defaultConfiguration
        previousLockedType = CommonConfigManager.shared.config.locked_conversation_type
        CommonConfigManager.shared.config.locked_conversation_type = ""
        Realm.Configuration.defaultConfiguration = Realm.Configuration(inMemoryIdentifier: "Redmine51336-\(UUID())")
        realm = try WRealm.safe()
        manager = MessageManager(withOwner: owner, activeStream: false)
        manager.unsubscribeReceiver()
    }

    override func tearDown() {
        manager.unsubscribeReceiver()
        manager = nil
        realm = nil
        Realm.Configuration.defaultConfiguration = previousRealm
        CommonConfigManager.shared.config.locked_conversation_type = previousLockedType
        super.tearDown()
    }

    func testMarkedMUCChatMessagesDoNotEnterQueueOrCreateUnread() throws {
        let namespaces = [
            "http://jabber.org/protocol/muc",
            "http://jabber.org/protocol/muc#user",
            "http://jabber.org/protocol/muc#admin",
            "http://jabber.org/protocol/muc/extension"
        ]
        for (index, namespace) in namespaces.enumerated() {
            let message = try incoming(id: "muc-\(index)", extra: "<x xmlns='\(namespace)'/>")
            manager.receiveRuntime(message)
            manager.receiveRuntime(message)
        }
        XCTAssertTrue(manager.performMessageQueueSync { manager.queuedMessages.isEmpty })
        _ = manager.storeMessagesNow()
        realm.refresh()
        XCTAssertEqual(realm.objects(MessageStorageItem.self).count, 0)
        XCTAssertEqual(realm.objects(LastChatsStorageItem.self).count, 0)
    }

    func testOrdinaryChatFromFullJIDIsSavedAndCountedUnread() throws {
        let chat = LastChatsStorageItem()
        chat.owner = owner
        chat.jid = sender
        chat.primary = LastChatsStorageItem.genPrimary(jid: sender, owner: owner, conversationType: .regular)
        chat.conversationType = .regular
        try realm.write { realm.add(chat) }
        let message = try incoming(id: "plain-chat", extra: "")
        manager.receiveRuntime(message)
        _ = manager.storeMessagesNow()
        realm.refresh()
        let row = try XCTUnwrap(realm.objects(MessageStorageItem.self).first)
        XCTAssertEqual(row.messageId, "plain-chat")
        XCTAssertEqual(row.opponent, sender)
        XCTAssertEqual(row.body, "Hello")
        XCTAssertEqual(chat.unread, 1)
    }

    func testSimilarButDifferentNamespaceDoesNotMarkMessageAsMUC() throws {
        let message = try incoming(id: "ordinary", extra: "<x xmlns='http://jabber.org/protocol/muc-extra'/>")
        manager.receiveRuntime(message)
        XCTAssertEqual(manager.performMessageQueueSync { manager.queuedMessages.count }, 1)
    }

    func testMUCInsideForwardedContentDoesNotDiscardOrdinaryParent() throws {
        let quote = "<reference xmlns='https://xabber.com/protocol/references'><forwarded xmlns='urn:xmpp:forward:0'><message xmlns='jabber:client'><body>Quoted</body><x xmlns='http://jabber.org/protocol/muc#user'/></message></forwarded></reference>"
        manager.receiveRuntime(try incoming(id: "ordinary-forward", extra: quote))
        XCTAssertEqual(manager.performMessageQueueSync { manager.queuedMessages.count }, 1)
    }

    func testMarkedMUCCarbonAndArchiveMessagesAreIgnored() throws {
        let inner = try incoming(id: "muc-wrapped", extra: "<x xmlns='http://jabber.org/protocol/muc#user'/>")
        let received = try carbon(inner: inner, sent: false)
        let sent = try carbon(inner: inner, sent: true)
        let archived = try archive(inner: inner)
        manager.receiveCarbonForwarded(received)
        manager.receiveCarbon(sent)
        manager.receiveArchived(archived)
        XCTAssertTrue(manager.performMessageQueueSync { manager.queuedMessages.isEmpty })
        let summary = manager.storeMessagesNowSummary(forQueryId: "query-51336")
        XCTAssertEqual(summary.received, 1)
        XCTAssertEqual(summary.skipped, 1)
        XCTAssertEqual(summary.queued, 0)
        _ = manager.storeMessagesNow()
        realm.refresh()
        XCTAssertEqual(realm.objects(MessageStorageItem.self).count, 0)
        XCTAssertEqual(realm.objects(LastChatsStorageItem.self).count, 0)
    }

    func testOrdinaryCarbonAndArchiveRemainEligible() throws {
        let plain = try incoming(id: "plain-wrapped", extra: "")
        manager.receiveCarbonForwarded(try carbon(inner: plain, sent: false))
        XCTAssertEqual(manager.performMessageQueueSync { manager.queuedMessages.count }, 1)
        manager.clearQueue()
        manager.receiveArchived(try archive(inner: plain))
        XCTAssertEqual(manager.performMessageQueueSync { manager.queuedMessages.count }, 1)
    }

    func testCanonicalXabberGroupMessageRemainsRoutable() throws {
        let group = try incoming(id: "group-message", extra: "<x xmlns='https://xabber.com/protocol/groups'><user id='member-1'><nickname>Member</nickname></user></x>")
        guard case .message? = try GroupStanzaRouter.route(group) else {
            return XCTFail("Expected a canonical Xabber group message")
        }
        manager.receiveRuntime(group)
        XCTAssertEqual(manager.performMessageQueueSync { manager.queuedMessages.count }, 1)
    }

    func testMarkedMUCPushPreviewsAreRejectedWhileOrdinaryChatIsPreserved() throws {
        let marked = try incoming(id: "push-muc", extra: "<x xmlns='http://jabber.org/protocol/muc#user'/>")
        let plain = try incoming(id: "push-plain", extra: "")
        XCTAssertNil(PushNotificationArchiveParser.parseArchivedMessage(marked, owner: owner))
        let archived = try archive(inner: marked)
        XCTAssertNil(PushNotificationArchiveParser.parseArchivedMessage(archived, owner: owner))
        XCTAssertNil(PushNotificationArchiveParser.parseHTTPArchivedMessage(archived, owner: owner))
        XCTAssertTrue(PushNotificationArchiveParser.isUnsupportedMUCMessage(archived))
        let preview = try XCTUnwrap(PushNotificationArchiveParser.parseArchivedMessage(plain, owner: owner))
        XCTAssertEqual(preview.route.routeJid, sender)
        XCTAssertEqual(preview.body, "Hello")
    }

    func testPrefixedAndNestedMUCNamespacesAreIgnored() throws {
        let prefixed = try incoming(id: "prefixed", extra: "<m:x xmlns:m='http://jabber.org/protocol/muc#user'/>")
        let nested = try incoming(id: "nested", extra: "<metadata xmlns='urn:fixture'><x xmlns='http://jabber.org/protocol/muc#owner'/></metadata>")
        manager.receiveRuntime(prefixed)
        manager.receiveRuntime(nested)
        XCTAssertTrue(manager.performMessageQueueSync { manager.queuedMessages.isEmpty })
    }

    func testSyncIngressRejectsMarkedMessage() throws {
        let message = try incoming(id: "sync-muc", extra: "<x xmlns='http://jabber.org/protocol/muc#user'/>")
        XCTAssertNil(manager.receiveClientSyncRaw(message, groupchatUserCard: nil, isRead: false,
                                                  state: .deliver, date: Date()))
        manager.receiveClientSync(message, isRead: false, state: .deliver, date: Date())
        XCTAssertTrue(manager.performMessageQueueSync { manager.queuedMessages.isEmpty })
    }

    func testAccountStreamIgnoresMarkedMessageAndAcceptsOrdinaryChat() throws {
        let previousUsers = AccountManager.shared.users
        let account = Account(jid: owner, queue: DispatchQueue(label: "Redmine51336.account"))
        let stream = XMPPStream()
        stream.myJID = XMPPJID(string: owner, resource: "ios")
        account.xmppStream = stream
        account.messages.unsubscribeReceiver()
        AccountManager.shared.users = [account]
        defer {
            AccountManager.shared.users = previousUsers
            account.messages.unsubscribeReceiver()
        }
        account.xmppStream(stream, didReceive: try incoming(id: "wire-muc", extra: "<x xmlns='http://jabber.org/protocol/muc#user'/>"))
        XCTAssertTrue(account.messages.performMessageQueueSync { account.messages.queuedMessages.isEmpty })
        account.xmppStream(stream, didReceive: try incoming(id: "wire-chat", extra: ""))
        XCTAssertEqual(account.messages.performMessageQueueSync { account.messages.queuedMessages.count }, 1)
    }

    func testSyncPushIgnoresMarkedMUCConversationButKeepsOrdinaryChat() throws {
        let sync = ClientSynchronizationManager(withOwner: owner)
        defer { sync.reset(); ClientSynchronizationManager.remove(for: owner, commitTransaction: false) }
        let muc = try incoming(id: "sync-muc-message", extra: "<x xmlns='http://jabber.org/protocol/muc#user'/>")
        let plain = try XMPPMessage(xmlString: """
        <message xmlns='jabber:client' from='friend@example.org/ios' to='\(owner)' type='chat' id='sync-plain-message'>
          <body>Ordinary</body><time xmlns='https://xabber.com/protocol/delivery' stamp='2026-12-07T08:00:00Z'/>
        </message>
        """)
        let iq = try XMPPIQ(xmlString: """
        <iq xmlns='jabber:client' type='set' id='sync-51336' from='\(owner)' to='\(owner)/ios'>
          <query xmlns='https://xabber.com/protocol/synchronization' stamp='1711283296000001'>
            <conversation jid='\(sender)' type='urn:xabber:chat' stamp='1711283296000001' status='active'>
              <metadata node='https://xabber.com/protocol/synchronization'><unread count='1'/><last-message>\(muc.xmlString)</last-message></metadata>
            </conversation>
            <conversation jid='friend@example.org' type='urn:xabber:chat' stamp='1711283296000001' status='active'>
              <metadata node='https://xabber.com/protocol/synchronization'><unread count='1'/><last-message>\(plain.xmlString)</last-message></metadata>
            </conversation>
          </query>
        </iq>
        """)
        XCTAssertTrue(sync.read(withIQ: iq))
        realm.refresh()
        let mucPrimary = LastChatsStorageItem.genPrimary(jid: sender, owner: owner, conversationType: .regular)
        let ordinaryPrimary = LastChatsStorageItem.genPrimary(jid: "friend@example.org", owner: owner, conversationType: .regular)
        XCTAssertNil(realm.object(ofType: LastChatsStorageItem.self, forPrimaryKey: mucPrimary))
        XCTAssertEqual(realm.object(ofType: LastChatsStorageItem.self, forPrimaryKey: ordinaryPrimary)?.unread, 1)
        XCTAssertEqual(SettingManager.shared.getKey(for: owner, scope: .clientSynchronization,
                                                     key: "last_recognized_event_stamp"), "1711283296000001")
    }

    func testSyncDeletionStillRemovesExistingChatWithMarkedPreview() throws {
        let chat = LastChatsStorageItem()
        chat.owner = owner
        chat.jid = sender
        chat.primary = LastChatsStorageItem.genPrimary(jid: sender, owner: owner, conversationType: .regular)
        chat.conversationType = .regular
        try realm.write { realm.add(chat) }
        let primary = chat.primary
        let sync = ClientSynchronizationManager(withOwner: owner)
        defer { sync.reset(); ClientSynchronizationManager.remove(for: owner, commitTransaction: false) }
        let muc = try incoming(id: "old-muc", extra: "<x xmlns='http://jabber.org/protocol/muc#user'/>")
        let iq = try XMPPIQ(xmlString: """
        <iq xmlns='jabber:client' type='set' id='delete-51336' from='\(owner)' to='\(owner)/ios'>
          <query xmlns='https://xabber.com/protocol/synchronization' stamp='1711283296000002'>
            <conversation jid='\(sender)' type='urn:xabber:chat' stamp='1711283296000002' status='deleted'>
              <metadata node='https://xabber.com/protocol/synchronization'><last-message>\(muc.xmlString)</last-message></metadata>
            </conversation>
          </query>
        </iq>
        """)
        XCTAssertTrue(sync.read(withIQ: iq))
        realm.refresh()
        XCTAssertNil(realm.object(ofType: LastChatsStorageItem.self, forPrimaryKey: primary))
    }

    func testSyncSnapshotSkipsMUCWithoutLosingOrdinaryChat() throws {
        let sync = ClientSynchronizationManager(withOwner: owner)
        sync.isAvailable = true
        defer { sync.waitForPendingSnapshotApplies(); sync.reset(); ClientSynchronizationManager.remove(for: owner, commitTransaction: false) }
        XCTAssertTrue(sync.sync(XMPPStream()))
        let queryID = try XCTUnwrap(sync.queryIds.last)
        let muc = try incoming(id: "snapshot-muc", extra: "<x xmlns='http://jabber.org/protocol/muc#user'/>")
        let plain = try XMPPMessage(xmlString: """
        <message xmlns='jabber:client' from='friend@example.org/ios' to='\(owner)' type='chat' id='snapshot-plain'>
          <body>Ordinary</body><time xmlns='https://xabber.com/protocol/delivery' stamp='2026-12-07T08:00:00Z'/>
        </message>
        """)
        let iq = try XMPPIQ(xmlString: """
        <iq xmlns='jabber:client' type='result' id='\(queryID)' from='\(owner)' to='\(owner)/ios'>
          <query xmlns='https://xabber.com/protocol/synchronization' stamp='1711283296000003'>
            <conversation jid='\(sender)' type='urn:xabber:chat' stamp='1711283296000003' status='active'>
              <metadata node='https://xabber.com/protocol/synchronization'><unread count='1'/><last-message>\(muc.xmlString)</last-message></metadata>
            </conversation>
            <conversation jid='friend@example.org' type='urn:xabber:chat' stamp='1711283296000003' status='active'>
              <metadata node='https://xabber.com/protocol/synchronization'><unread count='1'/><last-message>\(plain.xmlString)</last-message></metadata>
            </conversation>
            <set xmlns='http://jabber.org/protocol/rsm'><first index='0'>first</first><last>last</last><count>2</count></set>
          </query>
        </iq>
        """)
        XCTAssertTrue(sync.read(withIQ: iq))
        sync.waitForPendingSnapshotApplies()
        realm.refresh()
        let mucPrimary = LastChatsStorageItem.genPrimary(jid: sender, owner: owner, conversationType: .regular)
        let plainPrimary = LastChatsStorageItem.genPrimary(jid: "friend@example.org", owner: owner, conversationType: .regular)
        XCTAssertNil(realm.object(ofType: LastChatsStorageItem.self, forPrimaryKey: mucPrimary))
        XCTAssertEqual(realm.object(ofType: LastChatsStorageItem.self, forPrimaryKey: plainPrimary)?.unread, 1)
    }

    private func incoming(id: String, extra: String) throws -> XMPPMessage {
        try XMPPMessage(xmlString: """
        <message xmlns='jabber:client' from='\(sender)/member' to='\(owner)/ios' type='chat' id='\(id)'>
          <body>Hello</body><origin-id xmlns='urn:xmpp:sid:0' id='\(id)'/>
          <time xmlns='https://xabber.com/protocol/delivery' stamp='2026-12-07T08:00:00Z'/>
          \(extra)
        </message>
        """)
    }

    private func carbon(inner: XMPPMessage, sent: Bool) throws -> XMPPMessage {
        let kind = sent ? "sent" : "received"
        return try XMPPMessage(xmlString: """
        <message xmlns='jabber:client' from='\(owner)' to='\(owner)/ios' type='chat'>
          <\(kind) xmlns='urn:xmpp:carbons:2'><forwarded xmlns='urn:xmpp:forward:0'>
            <delay xmlns='urn:xmpp:delay' stamp='2026-12-07T08:00:00Z'/>\(inner.xmlString)
          </forwarded></\(kind)>
        </message>
        """)
    }

    private func archive(inner: XMPPMessage) throws -> XMPPMessage {
        try XMPPMessage(xmlString: """
        <message xmlns='jabber:client' from='\(owner)' to='\(owner)/ios'>
          <result xmlns='urn:xmpp:mam:2' queryid='query-51336' id='1730000000000001'>
            <forwarded xmlns='urn:xmpp:forward:0'>
              <delay xmlns='urn:xmpp:delay' stamp='2026-12-07T08:00:00Z'/>\(inner.xmlString)
            </forwarded>
          </result>
        </message>
        """)
    }
}
