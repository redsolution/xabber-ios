import XCTest
import RealmSwift
import XMPPFramework
@testable import xabber

private final class ClientSyncRequestRecorder {
    private let lock = NSLock()
    private var recordedRequests: [ClientSynchronizationManager.SyncRequestDiagnostics] = []

    func record(_ request: ClientSynchronizationManager.SyncRequestDiagnostics) {
        lock.lock()
        recordedRequests.append(request)
        lock.unlock()
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return recordedRequests.count
    }

    var last: ClientSynchronizationManager.SyncRequestDiagnostics? {
        lock.lock()
        defer { lock.unlock() }
        return recordedRequests.last
    }

    func request(at index: Int) -> ClientSynchronizationManager.SyncRequestDiagnostics? {
        lock.lock()
        defer { lock.unlock() }
        guard recordedRequests.indices.contains(index) else {
            return nil
        }
        return recordedRequests[index]
    }
}

final class ClientSynchronizationPaginationTests: XCTestCase {
    private var owner: String = ""
    private var previousRealmConfiguration: Realm.Configuration?
    private var managers: [ClientSynchronizationManager] = []

    override func setUp() {
        super.setUp()
        previousRealmConfiguration = Realm.Configuration.defaultConfiguration
        owner = "sync-\(UUID().uuidString.lowercased())@example.com"
        Realm.Configuration.defaultConfiguration = Realm.Configuration(inMemoryIdentifier: "ClientSynchronizationPaginationTests-\(name)")
        ClientSynchronizationManager.remove(for: owner, commitTransaction: false)
        AccountManager.shared.users.removeAll()
        AccountManager.shared.activeUsers.accept(Set<String>())
        AccountManager.shared.connectingUsers.accept(Set<String>())
        AccountManager.shared.authenticatedUsers.accept(Set<String>())
        let realm = try! WRealm.safe()
        try! realm.write {
            realm.deleteAll()
            let account = AccountStorageItem()
            account.jid = owner
            account.username = "sync"
            account.enabled = true
            realm.add(account, update: .modified)
        }
    }

    override func tearDown() {
        managers.forEach { $0.waitForPendingSnapshotApplies() }
        managers.forEach { manager in
            manager.syncRequestObserver = nil
            manager.beforeApplyingSyncPayload = nil
            manager.beforeCommittingSyncPage = nil
            manager.initialPresenceSendAttemptObserver = nil
            manager.beforeResettingSyncResult = nil
            manager.beforeResettingSnapshotFailure = nil
            manager.beforeDispatchingSnapshotContinuation = nil
            manager.reset()
        }
        ClientSynchronizationManager.remove(for: owner, commitTransaction: false)
        AccountManager.shared.users.removeAll()
        AccountManager.shared.activeUsers.accept(Set<String>())
        AccountManager.shared.connectingUsers.accept(Set<String>())
        AccountManager.shared.authenticatedUsers.accept(Set<String>())
        managers.removeAll()
        if let previousRealmConfiguration {
            Realm.Configuration.defaultConfiguration = previousRealmConfiguration
        }
        previousRealmConfiguration = nil
        owner = ""
        super.tearDown()
    }

    private func makeManager(
        recording requests: ClientSyncRequestRecorder? = nil
    ) -> ClientSynchronizationManager {
        let manager = ClientSynchronizationManager(withOwner: owner)
        manager.isAvailable = true
        if let requests {
            manager.syncRequestObserver = { requests.record($0) }
        }
        managers.append(manager)
        return manager
    }

    private func startTrackedSnapshot(
        with manager: ClientSynchronizationManager,
        recording requests: ClientSyncRequestRecorder,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> ClientSynchronizationManager.SyncRequestDiagnostics {
        XCTAssertTrue(manager.sync(XMPPStream()), file: file, line: line)
        return try XCTUnwrap(
            requests.request(at: 0),
            "Initial synchronization request was not recorded",
            file: file,
            line: line
        )
    }

    private func waitForRequest(
        at index: Int,
        in requests: ClientSyncRequestRecorder,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> ClientSynchronizationManager.SyncRequestDiagnostics {
        try waitUntil("sync request at index \(index)", file: file, line: line) {
            requests.count > index
        }
        return try XCTUnwrap(
            requests.request(at: index),
            "Synchronization request at index \(index) was not recorded",
            file: file,
            line: line
        )
    }

    private func prepareManagedAccount() {
        // Install only the in-memory sync fixture. AccountManager.add also
        // enforces the production App Group wipe marker, unavailable to this
        // unsigned simulator test host, and may intentionally refuse to add.
        let account = Account(jid: owner, queue: DispatchQueue(
            label: "ClientSynchronizationPaginationTests.account.\(owner)"
        ))
        account.blocked.lastUpdate = Date()
        AccountManager.shared.users.append(account)
    }

    private func makeElement(_ xml: String) throws -> DDXMLElement {
        let document = try DDXMLDocument(xmlString: xml, options: 0)
        return try XCTUnwrap(document.rootElement())
    }

    private func makeIQ(_ xml: String) throws -> XMPPIQ {
        XMPPIQ(from: try makeElement(xml))
    }

    private func storedClientSyncValue(_ key: String) -> String? {
        SettingManager.shared.getKey(for: owner, scope: .clientSynchronization, key: key)
    }

    private func storedClientSyncBool(_ key: String) -> Bool {
        SettingManager.shared.getKeyBool(for: owner, scope: .clientSynchronization, key: key) == true
    }

    private func prepareCompletedSyncBaseline() {
        for key in ["last_completed_snapshot_stamp", "last_recognized_event_stamp"] {
            SettingManager.shared.saveItem(
                for: owner,
                scope: .clientSynchronization,
                key: key,
                value: "1700000000000000"
            )
        }
    }

    private func lastChatCount() throws -> Int {
        try WRealm.safe().objects(LastChatsStorageItem.self).filter("owner == %@", owner).count
    }

    private func waitUntil(
        _ description: String,
        timeout: TimeInterval = 2,
        file: StaticString = #filePath,
        line: UInt = #line,
        condition: () throws -> Bool
    ) throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if try condition() {
                return
            }
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        XCTFail("Timed out waiting for \(description)", file: file, line: line)
    }

    private func conversationXML(
        jid: String,
        messageId: String,
        archiveId: String,
        stamp: String = "1776840442469439",
        body: String = "Hello",
        messageTimeXML: String = "<time xmlns='https://xabber.com/protocol/delivery' stamp='2026-03-24T12:34:56Z'/>"
    ) -> String {
        """
        <conversation jid='\(jid)' type='urn:xabber:chat' stamp='\(stamp)' status='active'>
          <metadata node='https://xabber.com/protocol/synchronization'>
            <unread count='0'/>
            <last-message>
              <message xmlns='jabber:client' from='\(jid)' to='\(owner)' id='\(messageId)'>
                <stanza-id xmlns='urn:xmpp:sid:0' by='\(owner)' id='\(archiveId)'/>
                \(messageTimeXML)
                <body>\(body)</body>
              </message>
            </last-message>
          </metadata>
        </conversation>
        """
    }

    private func unreadConversationXML(
        jid: String,
        unread: Int,
        after: String,
        stamp: String = "1776840442469439"
    ) -> String {
        """
        <conversation jid='\(jid)' type='urn:xabber:chat' stamp='\(stamp)' status='active'>
          <metadata node='https://xabber.com/protocol/synchronization'>
            <unread count='\(unread)' after='\(after)'/>
          </metadata>
        </conversation>
        """
    }

    private func groupListConversationXML(
        jid: String,
        unread: Int = 0,
        stamp: String = "1776840442469439"
    ) -> String {
        """
        <conversation jid='\(jid)'
                      type='https://xabber.com/protocol/groups'
                      stamp='\(stamp)'
                      status='active'>
          <metadata node='https://xabber.com/protocol/synchronization'>
            <unread count='\(unread)'/>
          </metadata>
        </conversation>
        """
    }

    private var timelineConversationTypes: [ClientSynchronizationManager.ConversationType] {
        [
            .regular,
            .group,
            .channel,
            .omemo,
            .omemo1,
            .axolotl,
            .saved,
        ]
    }

    private func listOnlyConversationXML(
        jid: String,
        type: ClientSynchronizationManager.ConversationType,
        index: Int,
        stamp: String = "1776840442469439"
    ) -> String {
        let archiveID = 9_000_000 + index
        let status = index.isMultiple(of: 2) ? "active" : "archived"
        let archiveOwner = type == .group ? jid : owner
        return """
        <conversation jid='\(jid)'
                      type='\(type.rawValue)'
                      stamp='\(stamp)'
                      status='\(status)'
                      pinned='\(index + 1)'
                      mute='1893456000'>
          <metadata node='https://xabber.com/protocol/synchronization'>
            <unread count='\(index + 1)' after='\(archiveID - 1)'/>
            <displayed id='\(archiveID - 2)'/>
            <delivered id='\(archiveID - 3)'/>
            <last-message>
              <message xmlns='jabber:client' from='\(jid)' to='\(owner)' id='list-message-\(index)'>
                <stanza-id xmlns='urn:xmpp:sid:0' by='\(archiveOwner)' id='\(archiveID)'/>
                <time xmlns='https://xabber.com/protocol/delivery' stamp='2026-03-24T12:34:56Z'/>
                <body>Preview \(index)</body>
              </message>
            </last-message>
          </metadata>
          <presence from='\(jid)' type='subscribe'/>
        </conversation>
        """
    }

    private func seedRosterPresenceAndAvatar(
        jid: String,
        avatarURL: String
    ) throws -> String {
        let realm = try WRealm.safe()
        let rosterPrimary = RosterStorageItem.genPrimary(
            jid: jid,
            owner: owner
        )
        try realm.write {
            let roster = RosterStorageItem()
            roster.primary = rosterPrimary
            roster.owner = owner
            roster.jid = jid
            roster.username = "Egor Merkushkin"
            roster.subscribtion = .both
            roster.avatarMinUrl = avatarURL
            realm.add(roster, update: .modified)

            let resource = ResourceStorageItem()
            resource.primary = ResourceStorageItem.genPrimary(
                jid: jid,
                owner: owner,
                resource: "xabber-web"
            )
            resource.owner = owner
            resource.jid = jid
            resource.resource = "xabber-web"
            resource.priority = 67
            resource.timestamp = Date(timeIntervalSince1970: 1_787_651_471)
            resource.status = .online
            resource.entity = .contact
            realm.add(resource, update: .modified)
        }
        return rosterPrimary
    }

    private func cachedRegularArchiveMessage(
        jid: String,
        primary: String,
        messageId: String,
        archivedId: String,
        date: Date
    ) -> MessageStorageItem {
        let message = MessageStorageItem()
        message.primary = primary
        message.owner = owner
        message.opponent = jid
        message.conversationType = .regular
        message.body = "Cached archive message"
        message.legacyBody = message.body
        message.displayAs = .text
        message.messageId = messageId
        message.archivedId = archivedId
        message.date = date
        message.sentDate = date
        message.outgoing = false
        message.isRead = true
        message.state = .deliver
        return message
    }

    private func applyRegularListOnlyPush(
        manager: ClientSynchronizationManager,
        jid: String,
        id: String
    ) throws {
        let push = try makeIQ("""
        <iq type='set' id='\(id)'>
          <synchronization xmlns='https://xabber.com/protocol/synchronization'
                           stamp='1787651471639186'>
            \(listOnlyConversationXML(
                jid: jid,
                type: .regular,
                index: 0,
                stamp: "1784625681843225"
            ))
          </synchronization>
        </iq>
        """)
        XCTAssertTrue(manager.read(withIQ: push))
    }

    private func assertListOnlyTimelineProjection(
        expectedUnreadOffset: Int = 1,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let realm = try WRealm.safe()
        let chats = realm.objects(LastChatsStorageItem.self)
            .filter("owner == %@", owner)
        let previewDate = try XCTUnwrap(
            ISO8601DateFormatter().date(from: "2026-03-24T12:34:56Z"),
            file: file,
            line: line
        )
        XCTAssertEqual(chats.count, timelineConversationTypes.count, file: file, line: line)
        XCTAssertEqual(
            Set(chats.map(\.conversationType_)),
            Set(timelineConversationTypes.map(\.rawValue)),
            file: file,
            line: line
        )
        for (index, type) in timelineConversationTypes.enumerated() {
            let jid = type == .saved
                ? "favorites.example.com"
                : "list-\(index)@example.com"
            let chat = try XCTUnwrap(
                realm.object(
                    ofType: LastChatsStorageItem.self,
                    forPrimaryKey: LastChatsStorageItem.genPrimary(
                        jid: jid,
                        owner: owner,
                        conversationType: type
                    )
                ),
                file: file,
                line: line
            )
            XCTAssertEqual(chat.syncUnreadCount, index + expectedUnreadOffset, file: file, line: line)
            XCTAssertEqual(chat.unread, index + expectedUnreadOffset, file: file, line: line)
            XCTAssertEqual(chat.pinnedPosition, Double(index + 1), file: file, line: line)
            XCTAssertTrue(chat.isPinned, file: file, line: line)
            XCTAssertEqual(chat.muteExpired, 1_893_456_000, file: file, line: line)
            XCTAssertEqual(chat.lastMessageId, "list-message-\(index)", file: file, line: line)
            XCTAssertEqual(
                chat.messageDate.timeIntervalSince1970,
                previewDate.timeIntervalSince1970,
                accuracy: 0.001,
                file: file,
                line: line
            )
            XCTAssertEqual(chat.displayedId, String(8_999_998 + index), file: file, line: line)
            XCTAssertEqual(chat.deliveredId, String(8_999_997 + index), file: file, line: line)
            XCTAssertEqual(chat.syncUnreadAfterId, String(8_999_999 + index), file: file, line: line)
            XCTAssertEqual(chat.syncSnapshotLastArchiveId, String(9_000_000 + index), file: file, line: line)
            XCTAssertEqual(chat.isArchived, !index.isMultiple(of: 2), file: file, line: line)
            XCTAssertEqual(chat.lastMessage?.messageId, "list-message-\(index)", file: file, line: line)
            XCTAssertEqual(chat.lastMessage?.body, "Preview \(index)", file: file, line: line)
            XCTAssertTrue(chat.lastMessage?.mamArchiveId.isEmpty == true, file: file, line: line)
            XCTAssertNil(chat.rosterItem, file: file, line: line)
            let synchronizedPreview = try XCTUnwrap(
                LastChatListSyncPreviewStore.shared.projection(
                    owner: owner,
                    conversationPrimary: chat.primary,
                    expectedLastMessageID: chat.lastMessageId
                ),
                file: file,
                line: line
            )
            XCTAssertEqual(
                synchronizedPreview.text,
                "Preview \(index)",
                file: file,
                line: line
            )
        }
        XCTAssertEqual(
            realm.objects(MessageStorageItem.self).filter("owner == %@", owner).count,
            timelineConversationTypes.count,
            file: file,
            line: line
        )
        XCTAssertEqual(
            realm.objects(RosterStorageItem.self).filter("owner == %@", owner).count,
            0,
            file: file,
            line: line
        )
        XCTAssertEqual(
            realm.objects(ResourceStorageItem.self).filter("owner == %@", owner).count,
            0,
            file: file,
            line: line
        )
        XCTAssertEqual(
            realm.objects(ConversationArchiveCoverageStorageItem.self)
                .filter("owner == %@", owner)
                .count,
            0,
            file: file,
            line: line
        )
        XCTAssertEqual(
            realm.objects(RegularChatArchiveSyncStateStorageItem.self)
                .filter("owner == %@", owner)
                .count,
            0,
            file: file,
            line: line
        )
        XCTAssertEqual(
            realm.objects(GroupSelfMembershipStorageItem.self)
                .filter("owner == %@", owner)
                .count,
            0,
            file: file,
            line: line
        )
        XCTAssertEqual(
            realm.objects(GroupSnapshotStorageItem.self)
                .filter("owner == %@", owner)
                .count,
            0,
            file: file,
            line: line
        )
        let account = try XCTUnwrap(
            AccountManager.shared.find(for: owner),
            file: file,
            line: line
        )
        let queuedItems = account.messages.performMessageQueueSync {
            account.messages.queuedMessages
        }
        XCTAssertTrue(queuedItems.isEmpty, file: file, line: line)
    }

    private func snapshotIQ(
        id: String,
        stamp: String = "1776840442469439",
        conversations: [String],
        rsmFirst: String? = nil,
        rsmFirstIndex: Int? = nil,
        rsmLast: String? = nil,
        rsmCount: Int? = nil
    ) throws -> XMPPIQ {
        let firstXML: String
        if let rsmFirst {
            let index = rsmFirstIndex.map { " index='\($0)'" } ?? ""
            firstXML = "<first\(index)>\(rsmFirst)</first>"
        } else {
            firstXML = ""
        }
        let lastXML = rsmLast.map { "<last>\($0)</last>" } ?? ""
        let countXML = rsmCount.map { "<count>\($0)</count>" } ?? ""
        return try makeIQ("""
        <iq type='result' id='\(id)'>
          <query xmlns='https://xabber.com/protocol/synchronization' stamp='\(stamp)'>
            \(conversations.joined(separator: "\n"))
            <set xmlns='http://jabber.org/protocol/rsm'>
              \(firstXML)
              \(lastXML)
              \(countXML)
            </set>
          </query>
        </iq>
        """)
    }

    private func insertSyncedLastChat(jid: String) throws {
        let realm = try WRealm.safe()
        let chat = LastChatsStorageItem()
        chat.owner = owner
        chat.jid = jid
        chat.conversationType = .regular
        chat.primary = LastChatsStorageItem.genPrimary(jid: jid, owner: owner, conversationType: .regular)
        chat.isSynced = true
        LastChatUnreadCounter.refreshTotal(for: chat)
        try realm.write {
            realm.add(chat, update: .modified)
            _ = RegularChatArchiveSyncStateStorageItem.ensure(owner: owner, jid: jid, conversationType: .regular, in: realm)
        }
    }

    func testSyncLastMessageIsPersistedAndLinkedToChat() throws {
        let jid = "sync-linked@example.com"
        let manager = makeManager()
        let push = try makeIQ("""
        <iq type='set' id='linked-sync'>
          <synchronization xmlns='https://xabber.com/protocol/synchronization' stamp='1776840442469439'>
            \(conversationXML(jid: jid, messageId: "sync-linked-message", archiveId: "sync-archive", body: "Visible immediately"))
          </synchronization>
        </iq>
        """)
        XCTAssertTrue(manager.read(withIQ: push))
        let realm = try WRealm.safe()
        let chat = try XCTUnwrap(realm.object(ofType: LastChatsStorageItem.self,
            forPrimaryKey: LastChatsStorageItem.genPrimary(jid: jid, owner: owner, conversationType: .regular)))
        let message = try XCTUnwrap(chat.lastMessage)
        XCTAssertEqual(message.messageId, "sync-linked-message")
        XCTAssertEqual(message.body, "Visible immediately")
        XCTAssertEqual(message.owner, owner)
        XCTAssertEqual(message.opponent, jid)
        XCTAssertTrue(message.mamArchiveId.isEmpty, "Sync is not proof of MAM archive coverage")
        XCTAssertEqual(chat.unread, 0)
    }

    func testSyncPersistsGroupMessageAddressedToGroup() throws {
        let jid = "group-sync@example.com"
        let manager = makeManager()
        let push = try makeIQ("""
        <iq type='set' id='group-address-sync'>
          <synchronization xmlns='https://xabber.com/protocol/synchronization' stamp='1776840442469439'>
            <conversation jid='\(jid)' type='https://xabber.com/protocol/groups' stamp='1776840442469439' status='active'>
              <metadata node='https://xabber.com/protocol/synchronization'>
                <unread count='0'/><last-message>
                  <message xmlns='jabber:client' from='\(jid)/member' to='\(jid)' id='group-message'>
                    <stanza-id xmlns='urn:xmpp:sid:0' by='\(jid)' id='group-archive'/>
                    <body>Group message from sync</body>
                  </message>
                </last-message>
              </metadata>
            </conversation>
          </synchronization>
        </iq>
        """)
        XCTAssertTrue(manager.read(withIQ: push))
        let realm = try WRealm.safe()
        let chat = try XCTUnwrap(realm.object(ofType: LastChatsStorageItem.self,
            forPrimaryKey: LastChatsStorageItem.genPrimary(jid: jid, owner: owner, conversationType: .group)))
        XCTAssertEqual(chat.lastMessage?.messageId, "group-message")
        XCTAssertEqual(chat.lastMessage?.body, "Group message from sync")
    }

    func testSyncRejectsGroupMessageFromAnotherGroup() throws {
        let jid = "group-sync@example.com"
        let manager = makeManager()
        let push = try makeIQ("""
        <iq type='set' id='foreign-group-sync'>
          <synchronization xmlns='https://xabber.com/protocol/synchronization' stamp='1776840442469439'>
            <conversation jid='\(jid)' type='https://xabber.com/protocol/groups' stamp='1776840442469439' status='active'>
              <metadata node='https://xabber.com/protocol/synchronization'><unread count='0'/><last-message>
                <message xmlns='jabber:client' from='other-group@example.com/member' to='\(jid)' id='foreign-message'>
                  <body>Wrong group</body>
                </message>
              </last-message></metadata>
            </conversation>
          </synchronization>
        </iq>
        """)
        XCTAssertTrue(manager.read(withIQ: push))
        let realm = try WRealm.safe()
        let chat = try XCTUnwrap(realm.object(ofType: LastChatsStorageItem.self,
            forPrimaryKey: LastChatsStorageItem.genPrimary(jid: jid, owner: owner, conversationType: .group)))
        XCTAssertNil(chat.lastMessage)
    }

    @MainActor
    func testRecentChatsDisplaysPersistedSyncMessageWithoutPreviewCache() throws {
        let jid = "sync-visible@example.com"
        let manager = makeManager()
        let push = try makeIQ("""
        <iq type='set' id='visible-sync'>
          <synchronization xmlns='https://xabber.com/protocol/synchronization' stamp='1776840442469439'>
            \(conversationXML(jid: jid, messageId: "visible-message", archiveId: "visible-stanza", body: "Visible from sync"))
          </synchronization>
        </iq>
        """)
        XCTAssertTrue(manager.read(withIQ: push))
        LastChatListSyncPreviewStore.shared.removeAll(for: owner)
        let controller = LastChatsViewController()
        controller.enabledAccounts.accept([owner])
        controller.showSkeleton.accept(false)
        controller.runDatasetUpdateTask()
        try waitUntil("sync message displayed in Recent Chats") {
            controller.datasource.first(where: { $0.jid == jid })?.message == "Visible from sync"
        }
    }

    func testNewerSyncLastMessageReplacesExistingLink() throws {
        let jid = "sync-replace@example.com"
        let manager = makeManager()
        for (id, stamp) in [("old", "1776840442469439"), ("new", "1776840442469440")] {
            let push = try makeIQ("""
            <iq type='set' id='sync-\(id)'>
              <synchronization xmlns='https://xabber.com/protocol/synchronization' stamp='\(stamp)'>
                \(conversationXML(jid: jid, messageId: id, archiveId: "archive-\(id)", stamp: stamp, body: "Body \(id)"))
              </synchronization>
            </iq>
            """)
            XCTAssertTrue(manager.read(withIQ: push))
        }
        let realm = try WRealm.safe()
        let chat = try XCTUnwrap(realm.object(ofType: LastChatsStorageItem.self,
            forPrimaryKey: LastChatsStorageItem.genPrimary(jid: jid, owner: owner, conversationType: .regular)))
        XCTAssertEqual(chat.lastMessage?.messageId, "new")
        XCTAssertEqual(chat.lastMessage?.body, "Body new")
    }

    func testSyncReusesExistingMessageWithoutChangingUnreadOrDuplicatingIt() throws {
        let jid = "sync-existing@example.com"
        let realm = try WRealm.safe()
        let existing = MessageStorageItem()
        existing.owner = owner
        existing.opponent = jid
        existing.conversationType = .regular
        existing.messageId = "same-message"
        existing.primary = MessageStorageItem.genPrimary(messageId: existing.messageId, owner: owner)
        existing.body = "Stored content"
        try realm.write { realm.add(existing) }
        let manager = makeManager()
        let conversation = conversationXML(jid: jid, messageId: existing.messageId, archiveId: "same-archive")
            .replacingOccurrences(of: "<unread count='0'/>", with: "<unread count='3'/>")
        let push = try makeIQ("""
        <iq type='set' id='existing-sync'>
          <synchronization xmlns='https://xabber.com/protocol/synchronization' stamp='1776840442469439'>
            \(conversation)
          </synchronization>
        </iq>
        """)
        XCTAssertTrue(manager.read(withIQ: push))
        let chat = try XCTUnwrap(realm.object(ofType: LastChatsStorageItem.self,
            forPrimaryKey: LastChatsStorageItem.genPrimary(jid: jid, owner: owner, conversationType: .regular)))
        XCTAssertEqual(chat.lastMessage?.primary, existing.primary)
        XCTAssertEqual(chat.lastMessage?.body, "Stored content")
        XCTAssertEqual(chat.unread, 3)
        XCTAssertEqual(realm.objects(MessageStorageItem.self).filter("owner == %@", owner).count, 1)
    }

    func testSyncNeverLinksMessageBelongingToAnotherConversation() throws {
        let realm = try WRealm.safe()
        let existing = MessageStorageItem()
        existing.owner = owner
        existing.opponent = "different@example.com"
        existing.conversationType = .regular
        existing.messageId = "colliding-id"
        existing.primary = MessageStorageItem.genPrimary(messageId: existing.messageId, owner: owner)
        existing.body = "Private content in another conversation"
        try realm.write { realm.add(existing) }
        let jid = "collision@example.com"
        let manager = makeManager()
        let push = try makeIQ("""
        <iq type='set' id='collision-sync'>
          <synchronization xmlns='https://xabber.com/protocol/synchronization' stamp='1776840442469439'>
            \(conversationXML(jid: jid, messageId: existing.messageId, archiveId: "archive-collision"))
          </synchronization>
        </iq>
        """)
        XCTAssertTrue(manager.read(withIQ: push))
        let chat = try XCTUnwrap(realm.object(ofType: LastChatsStorageItem.self,
            forPrimaryKey: LastChatsStorageItem.genPrimary(jid: jid, owner: owner, conversationType: .regular)))
        XCTAssertNil(chat.lastMessage)
        XCTAssertEqual(existing.opponent, "different@example.com")
        XCTAssertEqual(existing.body, "Private content in another conversation")
    }

    func testUnverifiedSyncDoesNotPersistMessage() throws {
        let jid = "sync-peer@example.com"
        let manager = makeManager()
        let push = try makeIQ("""
        <iq type='set' from='foreign.example' id='unverified-sync'>
          <synchronization xmlns='https://xabber.com/protocol/synchronization' stamp='1776840442469439'>
            \(conversationXML(jid: jid, messageId: "unverified", archiveId: "unverified-stanza"))
          </synchronization>
        </iq>
        """)
        XCTAssertTrue(manager.read(withIQ: push))
        let realm = try WRealm.safe()
        let chat = realm.object(ofType: LastChatsStorageItem.self,
            forPrimaryKey: LastChatsStorageItem.genPrimary(jid: jid, owner: owner, conversationType: .regular))
        XCTAssertNil(chat?.lastMessage)
        XCTAssertTrue(realm.objects(MessageStorageItem.self).filter("owner == %@", owner).isEmpty)
    }

    func testArchiveReplayReconcilesSyncMessageWithoutDuplicate() throws {
        let jid = "sync-replay@example.com"
        let messageID = "sync-replay-message"
        let manager = makeManager()
        let push = try makeIQ("""
        <iq type='set' id='replay-sync'>
          <synchronization xmlns='https://xabber.com/protocol/synchronization' stamp='1776840442469439'>
            \(conversationXML(jid: jid, messageId: messageID, archiveId: "stanza-replay", body: "Sync body"))
          </synchronization>
        </iq>
        """)
        XCTAssertTrue(manager.read(withIQ: push))
        let realm = try WRealm.safe()
        let chat = try XCTUnwrap(realm.object(ofType: LastChatsStorageItem.self,
            forPrimaryKey: LastChatsStorageItem.genPrimary(jid: jid, owner: owner, conversationType: .regular)))
        let linked = try XCTUnwrap(chat.lastMessage)
        let replay = MessageStorageItem()
        replay.owner = owner
        replay.opponent = jid
        replay.conversationType = .regular
        replay.messageId = messageID
        replay.updatePrimary()
        replay.mamArchiveId = "mam-result-id"
        replay.shouldReconcileMAMArchiveIdentity = true
        try realm.write { _ = replay.applyMessagePersistence(in: realm, silentNotifications: true) }
        XCTAssertEqual(chat.lastMessage?.primary, linked.primary)
        XCTAssertEqual(chat.lastMessage?.body, "Sync body")
        XCTAssertEqual(chat.lastMessage?.mamArchiveId, "mam-result-id")
        XCTAssertEqual(realm.objects(MessageStorageItem.self).filter("owner == %@", owner).count, 1)
    }

    func testSyncOutgoingLastMessageUsesDisplayedMarker() throws {
        let jid = "sync-outgoing@example.com"
        let archiveID = "displayed-stanza"
        let conversation = conversationXML(jid: jid, messageId: "outgoing-message", archiveId: archiveID)
            .replacingOccurrences(of: "from='\(jid)' to='\(owner)'", with: "from='\(owner)' to='\(jid)'")
            .replacingOccurrences(of: "<unread count='0'/>",
                                  with: "<unread count='0'/><displayed id='\(archiveID)'/>")
        let manager = makeManager()
        let push = try makeIQ("""
        <iq type='set' id='outgoing-sync'>
          <synchronization xmlns='https://xabber.com/protocol/synchronization' stamp='1776840442469439'>
            \(conversation)
          </synchronization>
        </iq>
        """)
        XCTAssertTrue(manager.read(withIQ: push))
        let realm = try WRealm.safe()
        let chat = try XCTUnwrap(realm.object(ofType: LastChatsStorageItem.self,
            forPrimaryKey: LastChatsStorageItem.genPrimary(jid: jid, owner: owner, conversationType: .regular)))
        let message = try XCTUnwrap(chat.lastMessage)
        XCTAssertTrue(message.outgoing)
        XCTAssertTrue(message.isRead)
        XCTAssertEqual(message.state, .read)
    }

    func testSyncUpdatesLinkedMessageWhenSameMessageWasEdited() throws {
        let jid = "sync-edit@example.com"
        let manager = makeManager()
        for (index, body) in ["Original", "Edited"].enumerated() {
            let stamp = index == 0 ? "1776840442469439" : "1776840442469440"
            var conversation = conversationXML(jid: jid, messageId: "same-edit", archiveId: "same-archive", stamp: stamp, body: body)
            if index == 1 {
                conversation = conversation.replacingOccurrences(of: "</body>",
                    with: "</body><replaced xmlns='https://xabber.com/protocol/rewrite' stamp='2026-03-25T12:34:56Z'/>")
            }
            let push = try makeIQ("""
            <iq type='set' id='edit-sync-\(index)'>
              <synchronization xmlns='https://xabber.com/protocol/synchronization' stamp='\(stamp)'>
                \(conversation)
              </synchronization>
            </iq>
            """)
            XCTAssertTrue(manager.read(withIQ: push))
        }
        let realm = try WRealm.safe()
        let chat = try XCTUnwrap(realm.object(ofType: LastChatsStorageItem.self,
            forPrimaryKey: LastChatsStorageItem.genPrimary(jid: jid, owner: owner, conversationType: .regular)))
        XCTAssertEqual(chat.lastMessage?.body, "Edited")
        XCTAssertEqual(chat.lastMessage?.editDate, "2026-03-25T12:34:56Z".xmppDate)
        XCTAssertEqual(realm.objects(MessageStorageItem.self).filter("owner == %@", owner).count, 1)
    }

    func testLegacyMissingLastMessageRequestsFullSnapshotWithoutResettingCursor() throws {
        prepareCompletedSyncBaseline()
        let realm = try WRealm.safe()
        let chat = LastChatsStorageItem()
        chat.jid = "legacy-missing@example.com"
        chat.conversationType = .regular
        chat.setPrimary(withOwner: owner)
        chat.lastMessageId = "legacy-message"
        try realm.write { realm.add(chat) }
        let requests = ClientSyncRequestRecorder()
        let manager = makeManager(recording: requests)
        XCTAssertTrue(manager.sync(XMPPStream()))
        XCTAssertNil(try XCTUnwrap(requests.last).stamp)
        XCTAssertEqual(storedClientSyncValue("last_recognized_event_stamp"), "1700000000000000")
        XCTAssertEqual(storedClientSyncValue("last_completed_snapshot_stamp"), "1700000000000000")
    }

    func testPreviouslyCompletedMigrationRecoversMissingGroupMessage() throws {
        prepareCompletedSyncBaseline()
        SettingManager.shared.saveItem(for: owner, scope: .clientSynchronization,
            key: "last_message_migration_completed_v1", value: true)
        SettingManager.shared.saveItem(for: owner, scope: .clientSynchronization,
            key: "last_message_migration_completed_v2", value: true)
        let realm = try WRealm.safe()
        let chat = LastChatsStorageItem()
        chat.jid = "legacy-group@example.com"
        chat.conversationType = .group
        chat.setPrimary(withOwner: owner)
        chat.lastMessageId = "legacy-group-message"
        try realm.write { realm.add(chat) }
        let requests = ClientSyncRequestRecorder()
        let manager = makeManager(recording: requests)
        XCTAssertTrue(manager.sync(XMPPStream()))
        XCTAssertNil(try XCTUnwrap(requests.last).stamp)
        XCTAssertEqual(storedClientSyncValue("last_recognized_event_stamp"), "1700000000000000")
    }

    func testMissingEncryptedContentAloneDoesNotForceFullSync() throws {
        prepareCompletedSyncBaseline()
        let realm = try WRealm.safe()
        let chat = LastChatsStorageItem()
        chat.jid = "encrypted-missing@example.com"
        chat.conversationType = .omemo
        chat.setPrimary(withOwner: owner)
        chat.lastMessageId = "encrypted-message"
        try realm.write { realm.add(chat) }
        let requests = ClientSyncRequestRecorder()
        let manager = makeManager(recording: requests)
        XCTAssertTrue(manager.sync(XMPPStream()))
        XCTAssertEqual(try XCTUnwrap(requests.last).stamp, "1700000000000000")
    }

    func testCompletedLegacySnapshotRestoresMessageAndDoesNotRepeat() throws {
        prepareCompletedSyncBaseline()
        let jid = "legacy-recovered@example.com"
        let realm = try WRealm.safe()
        let chat = LastChatsStorageItem()
        chat.jid = jid
        chat.conversationType = .regular
        chat.setPrimary(withOwner: owner)
        chat.lastMessageId = "legacy-message"
        try realm.write { realm.add(chat) }
        let requests = ClientSyncRequestRecorder()
        let manager = makeManager(recording: requests)
        XCTAssertTrue(manager.sync(XMPPStream()))
        let first = try XCTUnwrap(requests.last)
        XCTAssertNil(first.stamp)
        XCTAssertTrue(manager.read(withIQ: try snapshotIQ(id: first.id,
            conversations: [conversationXML(jid: jid, messageId: "legacy-message", archiveId: "legacy-stanza", body: "Recovered")],
            rsmFirst: "legacy-first", rsmFirstIndex: 0, rsmLast: "legacy-last", rsmCount: 1)))
        try waitUntil("legacy full snapshot completed") {
            self.storedClientSyncBool("last_message_migration_completed_v3")
        }
        realm.refresh()
        XCTAssertEqual(chat.lastMessage?.body, "Recovered")
        XCTAssertTrue(manager.sync(XMPPStream()))
        XCTAssertEqual(try XCTUnwrap(requests.last).stamp, "1776840442469439")
    }

    func testLegacySnapshotDoesNotMoveCompletedCursorBackwards() throws {
        prepareCompletedSyncBaseline()
        let jid = "legacy-older-snapshot@example.com"
        let realm = try WRealm.safe()
        let chat = LastChatsStorageItem()
        chat.jid = jid
        chat.conversationType = .regular
        chat.setPrimary(withOwner: owner)
        chat.lastMessageId = "legacy-message"
        try realm.write { realm.add(chat) }
        let requests = ClientSyncRequestRecorder()
        let manager = makeManager(recording: requests)
        XCTAssertTrue(manager.sync(XMPPStream()))
        let first = try XCTUnwrap(requests.last)
        XCTAssertNil(first.stamp)
        let oldStamp = "1600000000000000"
        XCTAssertTrue(manager.read(withIQ: try snapshotIQ(id: first.id, stamp: oldStamp,
            conversations: [conversationXML(jid: jid, messageId: "legacy-message", archiveId: "legacy-stanza", stamp: oldStamp)],
            rsmFirst: "legacy-first", rsmFirstIndex: 0, rsmLast: "legacy-last", rsmCount: 1)))
        try waitUntil("older snapshot completed") {
            self.storedClientSyncBool("last_message_migration_completed_v3")
        }
        XCTAssertEqual(storedClientSyncValue("last_completed_snapshot_stamp"), "1700000000000000")
        XCTAssertEqual(storedClientSyncValue("last_recognized_event_stamp"), "1700000000000000")
    }

    func testIncrementalSyncAfterCompletedSnapshotIsNotInitialChatListSynchronization() throws {
        let completedStamp = "1784280770721454"
        SettingManager.shared.saveItem(
            for: owner,
            scope: .clientSynchronization,
            key: "last_completed_snapshot_stamp",
            value: completedStamp
        )
        SettingManager.shared.saveItem(
            for: owner,
            scope: .clientSynchronization,
            key: "last_recognized_event_stamp",
            value: completedStamp
        )
        let requests = ClientSyncRequestRecorder()
        let manager = makeManager(recording: requests)

        XCTAssertTrue(manager.sync(XMPPStream()))
        XCTAssertEqual(try XCTUnwrap(requests.last).stamp, completedStamp)
        XCTAssertFalse(manager.isInitialChatListSynchronizationInProgress())
        XCTAssertFalse(manager.isInitialListSynchronizationTrafficGateActive())
    }

    func testInitialSyncWithoutCompletedSnapshotMarksChatListSynchronization() {
        let manager = makeManager()

        XCTAssertTrue(manager.sync(XMPPStream()))
        XCTAssertTrue(manager.isInitialChatListSynchronizationInProgress())
        XCTAssertTrue(manager.isInitialListSynchronizationTrafficGateActive())

        manager.reset()

        XCTAssertFalse(
            manager.isInitialListSynchronizationTrafficGateActive(),
            "A failed/reset initial request must not strand auxiliary work"
        )
    }

    func testFreshSnapshotUsesFortyItemPagesAndTrackedMaximumForFinality() throws {
        prepareManagedAccount()
        let requests = ClientSyncRequestRecorder()
        let manager = makeManager(recording: requests)
        let firstRequest = try startTrackedSnapshot(
            with: manager,
            recording: requests
        )
        XCTAssertNil(firstRequest.stamp)
        XCTAssertNil(firstRequest.after)
        XCTAssertEqual(firstRequest.max, 40)

        let firstPage = (0..<40).map { index in
            conversationXML(
                jid: "viewport-\(index)@example.com",
                messageId: "viewport-message-\(index)",
                archiveId: "viewport-archive-\(index)"
            )
        }
        XCTAssertTrue(manager.read(withIQ: try snapshotIQ(
            id: firstRequest.id,
            conversations: firstPage,
            rsmFirst: "viewport-cursor-0",
            rsmFirstIndex: 0,
            rsmLast: "viewport-cursor-39"
        )))

        try waitUntil("viewport page applied") {
            try self.lastChatCount() == 40
        }
        let continuation = try waitForRequest(at: 1, in: requests)
        XCTAssertEqual(continuation.after, "viewport-cursor-39")
        XCTAssertEqual(continuation.max, 40)

        XCTAssertTrue(manager.read(withIQ: try snapshotIQ(
            id: continuation.id,
            conversations: [
                conversationXML(
                    jid: "viewport-tail@example.com",
                    messageId: "viewport-tail-message",
                    archiveId: "viewport-tail-archive"
                )
            ],
            rsmFirst: "viewport-cursor-40",
            rsmFirstIndex: 40,
            rsmLast: "viewport-cursor-40"
        )))

        try waitUntil("short continuation completes snapshot") {
            try self.lastChatCount() == 41 &&
                self.storedClientSyncValue("last_completed_snapshot_stamp") == "1776840442469439"
        }
        XCTAssertEqual(requests.count, 2)
    }

    func testIncrementalSyncUsesFortyItemPageSize() throws {
        let completedStamp = "1784280770721454"
        SettingManager.shared.saveItem(
            for: owner,
            scope: .clientSynchronization,
            key: "last_completed_snapshot_stamp",
            value: completedStamp
        )
        SettingManager.shared.saveItem(
            for: owner,
            scope: .clientSynchronization,
            key: "last_recognized_event_stamp",
            value: completedStamp
        )
        let requests = ClientSyncRequestRecorder()
        let manager = makeManager(recording: requests)

        XCTAssertTrue(manager.sync(XMPPStream()))
        let request = try XCTUnwrap(requests.last)
        XCTAssertEqual(request.stamp, completedStamp)
        XCTAssertNil(request.after)
        XCTAssertEqual(request.max, 40)
    }

    func testColdRelaunchRequestsLegacyRecoveryWithoutClearingEventStamp() throws {
        let completedStamp = "1784280770721454"
        SettingManager.shared.saveItem(
            for: owner,
            scope: .clientSynchronization,
            key: "last_completed_snapshot_stamp",
            value: completedStamp
        )
        SettingManager.shared.saveItem(
            for: owner,
            scope: .clientSynchronization,
            key: "last_recognized_event_stamp",
            value: completedStamp
        )
        let realm = try WRealm.safe()
        try realm.write {
            let chat = LastChatsStorageItem()
            chat.jid = "missing-preview@example.com"
            chat.conversationType = .regular
            chat.setPrimary(withOwner: owner)
            chat.lastMessageId = "missing-preview-message"
            realm.add(chat)
        }
        XCTAssertEqual(
            LastChatListSyncPreviewStore.shared.projectionCount(for: owner),
            0
        )

        let requests = ClientSyncRequestRecorder()
        let manager = makeManager(recording: requests)

        XCTAssertTrue(manager.sync(XMPPStream()))
        let request = try XCTUnwrap(requests.last)
        XCTAssertNil(request.stamp)
        XCTAssertEqual(storedClientSyncValue("last_recognized_event_stamp"), completedStamp)
        XCTAssertNil(request.after)
        XCTAssertEqual(request.max, 40)
    }

    func testMissingPreviewAlongsideExistingProjectionTriggersRecoveryWithoutResettingCursor() throws {
        let completedStamp = "1784280770721454"
        SettingManager.shared.saveItem(
            for: owner,
            scope: .clientSynchronization,
            key: "last_completed_snapshot_stamp",
            value: completedStamp
        )
        SettingManager.shared.saveItem(
            for: owner,
            scope: .clientSynchronization,
            key: "last_recognized_event_stamp",
            value: completedStamp
        )
        let projectedJID = "projected-preview@example.com"
        let projectedMessageID = "projected-preview-message"
        let missingJID = "still-missing-preview@example.com"
        let realm = try WRealm.safe()
        try realm.write {
            [
                (projectedJID, projectedMessageID),
                (missingJID, "still-missing-preview-message")
            ].forEach { jid, messageID in
                let chat = LastChatsStorageItem()
                chat.jid = jid
                chat.conversationType = .regular
                chat.setPrimary(withOwner: owner)
                chat.lastMessageId = messageID
                realm.add(chat)
            }
        }
        LastChatListSyncPreviewStore.shared.apply(
            [
                .upsert(LastChatListSyncPreviewProjection(
                    owner: owner,
                    conversationPrimary: LastChatsStorageItem.genPrimary(
                        jid: projectedJID,
                        owner: owner,
                        conversationType: .regular
                    ),
                    lastMessageID: projectedMessageID,
                    text: "Already projected"
                ))
            ],
            for: owner
        )
        XCTAssertEqual(
            LastChatListSyncPreviewStore.shared.projectionCount(for: owner),
            1
        )

        let requests = ClientSyncRequestRecorder()
        let manager = makeManager(recording: requests)

        XCTAssertTrue(manager.sync(XMPPStream()))
        let request = try XCTUnwrap(requests.last)
        XCTAssertNil(request.stamp)
        XCTAssertEqual(storedClientSyncValue("last_recognized_event_stamp"), completedStamp)
        XCTAssertNil(request.after)
        XCTAssertEqual(request.max, 40)
    }

    func testInterruptedLegacyRecoveryRestartsFullSnapshotWithoutResettingCursor() throws {
        let completedStamp = "1784280770721454"
        SettingManager.shared.saveItem(
            for: owner,
            scope: .clientSynchronization,
            key: "last_completed_snapshot_stamp",
            value: completedStamp
        )
        SettingManager.shared.saveItem(
            for: owner,
            scope: .clientSynchronization,
            key: "last_recognized_event_stamp",
            value: completedStamp
        )
        let recoveredJID = "interrupted-recovered@example.com"
        let missingJID = "interrupted-missing@example.com"
        let realm = try WRealm.safe()
        try realm.write {
            [recoveredJID, missingJID].forEach { jid in
                let chat = LastChatsStorageItem()
                chat.jid = jid
                chat.conversationType = .regular
                chat.setPrimary(withOwner: owner)
                chat.lastMessageId = "message-\(jid)"
                realm.add(chat)
            }
        }

        let firstRequests = ClientSyncRequestRecorder()
        let firstManager = makeManager(recording: firstRequests)
        XCTAssertTrue(firstManager.sync(XMPPStream()))
        let firstRequest = try XCTUnwrap(firstRequests.last)
        XCTAssertNil(firstRequest.stamp)
        XCTAssertTrue(firstManager.read(withIQ: try snapshotIQ(
            id: firstRequest.id,
            conversations: [
                conversationXML(
                    jid: recoveredJID,
                    messageId: "message-\(recoveredJID)",
                    archiveId: "interrupted-archive-1"
                )
            ],
            rsmFirst: "interrupted-cursor-0",
            rsmFirstIndex: 0,
            rsmLast: "interrupted-cursor-1",
            rsmCount: 2
        )))
        try waitUntil("partial preview recovery applied") {
            LastChatListSyncPreviewStore.shared.projection(
                owner: self.owner,
                conversationPrimary: LastChatsStorageItem.genPrimary(
                    jid: recoveredJID,
                    owner: self.owner,
                    conversationType: .regular
                ),
                expectedLastMessageID: "message-\(recoveredJID)"
            ) != nil
        }
        XCTAssertTrue(storedClientSyncBool("snapshot_bootstrap_in_progress"))

        let relaunchedRequests = ClientSyncRequestRecorder()
        let relaunchedManager = makeManager(recording: relaunchedRequests)
        XCTAssertTrue(relaunchedManager.sync(XMPPStream()))
        let relaunchedRequest = try XCTUnwrap(relaunchedRequests.last)
        XCTAssertNil(relaunchedRequest.stamp)
        XCTAssertNil(relaunchedRequest.after)
        XCTAssertEqual(relaunchedRequest.max, 40)
    }

    func testListOnlyPushPreservesMaterializedLinkWithMatchingArchiveIdentity() throws {
        let jid = "materialized-preview@example.com"
        let messagePrimary = "materialized-preview-primary"
        let sharedArchiveID = "1784280770721455"
        let realm = try WRealm.safe()
        try realm.write {
            let message = MessageStorageItem()
            message.primary = messagePrimary
            message.owner = owner
            message.opponent = jid
            message.conversationType = .regular
            message.messageId = "materialized-message"
            message.archivedId = sharedArchiveID
            message.body = "Already materialized preview"
            message.date = Date(timeIntervalSince1970: 100)
            realm.add(message)

            let chat = LastChatsStorageItem()
            chat.jid = jid
            chat.conversationType = .regular
            chat.setPrimary(withOwner: owner)
            chat.lastMessageId = message.messageId
            chat.lastMessage = message
            chat.messageDate = message.date
            realm.add(chat)
        }

        let manager = makeManager()
        let push = try makeIQ("""
        <iq type='set' id='preserve-materialized-preview'>
          <synchronization xmlns='https://xabber.com/protocol/synchronization'
                           stamp='1784280770721455'>
            \(conversationXML(
                jid: jid,
                messageId: sharedArchiveID,
                archiveId: sharedArchiveID,
                body: "Same archived message from synchronization"
            ))
          </synchronization>
        </iq>
        """)

        XCTAssertTrue(manager.read(withIQ: push))

        let stored = try XCTUnwrap(
            realm.object(
                ofType: LastChatsStorageItem.self,
                forPrimaryKey: LastChatsStorageItem.genPrimary(
                    jid: jid,
                    owner: owner,
                    conversationType: .regular
                )
            )
        )
        XCTAssertEqual(stored.lastMessageId, sharedArchiveID)
        XCTAssertEqual(stored.lastMessage?.primary, messagePrimary)
    }

    func testMetadataOnlyEncryptedSyncPreservesKnownMaterializedPreviewInsteadOfMarkingChatFresh() throws {
        let realm = try WRealm.safe()
        let types: [ClientSynchronizationManager.ConversationType] = [.omemo, .omemo1, .axolotl]
        let knownDate = Date(timeIntervalSince1970: 1_792_413_798.701)
        let manager = makeManager()

        for (index, type) in types.enumerated() {
            let jid = "known-encrypted-preview-\(index)@example.com"
            let message = cachedRegularArchiveMessage(
                jid: jid,
                primary: "known-encrypted-preview-\(index)",
                messageId: "known-encrypted-message-\(index)",
                archivedId: "known-encrypted-archive-\(index)",
                date: knownDate
            )
            message.conversationType = type
            let chat = LastChatsStorageItem()
            chat.jid = jid
            chat.conversationType = type
            chat.setPrimary(withOwner: owner)
            chat.lastMessageId = message.messageId
            chat.lastMessage = message
            chat.messageDate = knownDate
            chat.unread = 94
            chat.syncUnreadCount = 94
            chat.isFreshNotEmptyEncryptedChat = true
            try realm.write { realm.add(message); realm.add(chat) }

            XCTAssertTrue(manager.read(withIQ: try makeIQ("""
            <iq type='set' id='known-encrypted-preview-\(index)'>
              <synchronization xmlns='https://xabber.com/protocol/synchronization' stamp='1792415000000000'>
                <conversation jid='\(jid)' type='\(type.rawValue)' stamp='1792415000000000' status='active'>
                  <metadata node='https://xabber.com/protocol/synchronization'><unread count='94'/></metadata>
                </conversation>
              </synchronization>
            </iq>
            """)))

            XCTAssertFalse(chat.isFreshNotEmptyEncryptedChat,
                "Omitting last-message XML cannot turn accepted encrypted content into a fresh-chat invitation")
            XCTAssertEqual(chat.lastMessage?.primary, message.primary)
            XCTAssertEqual(chat.lastMessage?.body, "Cached archive message")
            XCTAssertEqual(chat.lastMessageId, message.messageId)
            XCTAssertEqual(chat.messageDate, knownDate)
            XCTAssertEqual(chat.unread, 94)
            XCTAssertEqual(chat.syncUnreadCount, 94)
            XCTAssertEqual(chat.updateTS, 1_792_415_000_000_000)
        }
    }

    func testMetadataOnlyEncryptedSyncWithKnownIdentityAndMissingLinkIsNotAFreshChat() throws {
        let realm = try WRealm.safe()
        let jid = "unmaterialized-encrypted-preview@example.com"
        let chat = LastChatsStorageItem()
        chat.jid = jid
        chat.conversationType = .omemo
        chat.setPrimary(withOwner: owner)
        chat.lastMessageId = "known-but-not-materialized"
        chat.messageDate = Date(timeIntervalSince1970: 1_792_413_798.701)
        try realm.write { realm.add(chat) }
        let manager = makeManager()

        XCTAssertTrue(manager.read(withIQ: try makeIQ("""
        <iq type='set' id='unmaterialized-encrypted-preview'>
          <synchronization xmlns='https://xabber.com/protocol/synchronization' stamp='1792415000000000'>
            <conversation jid='\(jid)' type='\(ClientSynchronizationManager.ConversationType.omemo.rawValue)' stamp='1792415000000000' status='active'>
              <metadata node='https://xabber.com/protocol/synchronization'><unread count='94'/></metadata>
            </conversation>
          </synchronization>
        </iq>
        """)))

        XCTAssertFalse(chat.isFreshNotEmptyEncryptedChat,
            "A list-only known message identity is not evidence of a new empty encrypted conversation")
        XCTAssertEqual(chat.lastMessageId, "known-but-not-materialized")
        XCTAssertNil(chat.lastMessage, "Freshness correction must not materialize or invent a preview")
        XCTAssertEqual(chat.messageDate, Date(timeIntervalSince1970: 1_792_413_798.701))
        XCTAssertEqual(chat.unread, 94)
        XCTAssertEqual(chat.syncUnreadCount, 94)
        XCTAssertEqual(realm.objects(MessageStorageItem.self).count, 0)
    }

    func testMetadataOnlyNewEncryptedChatKeepsFreshInvitationWithoutInventingContentFromUnreadCount() throws {
        let jid = "new-encrypted-session@example.com"
        let manager = makeManager()

        XCTAssertTrue(manager.read(withIQ: try makeIQ("""
        <iq type='set' id='new-encrypted-session'>
          <synchronization xmlns='https://xabber.com/protocol/synchronization' stamp='1792415000000000'>
            <conversation jid='\(jid)' type='\(ClientSynchronizationManager.ConversationType.omemo.rawValue)' stamp='1792415000000000' status='active'>
              <metadata node='https://xabber.com/protocol/synchronization'><unread count='94'/></metadata>
            </conversation>
          </synchronization>
        </iq>
        """)))

        let realm = try WRealm.safe()
        let chat = try XCTUnwrap(realm.object(ofType: LastChatsStorageItem.self,
            forPrimaryKey: LastChatsStorageItem.genPrimary(jid: jid, owner: owner, conversationType: .omemo)))
        XCTAssertTrue(chat.isFreshNotEmptyEncryptedChat)
        XCTAssertTrue(chat.lastMessageId.isEmpty)
        XCTAssertNil(chat.lastMessage)
        XCTAssertEqual(chat.messageDate, Date(timeIntervalSince1970: 0))
        XCTAssertEqual(chat.unread, 94)
        XCTAssertEqual(chat.syncUnreadCount, 94)
        XCTAssertEqual(realm.objects(MessageStorageItem.self).count, 0)
    }

    func testListOnlySyncLinksRosterStateThatPredatesNewRegularLastChatsProjection() throws {
        let jid = "egor.merkushkin@example.com"
        let avatarURL = "https://gallery.example.com/egor/64_avatar.webp"
        let rosterPrimary = try seedRosterPresenceAndAvatar(
            jid: jid,
            avatarURL: avatarURL
        )
        let manager = makeManager()

        try applyRegularListOnlyPush(
            manager: manager,
            jid: jid,
            id: "list-only-existing-roster"
        )

        let realm = try WRealm.safe()
        let chat = try XCTUnwrap(
            realm.object(
                ofType: LastChatsStorageItem.self,
                forPrimaryKey: LastChatsStorageItem.genPrimary(
                    jid: jid,
                    owner: owner,
                    conversationType: .regular
                )
            )
        )
        XCTAssertEqual(chat.rosterItem?.primary, rosterPrimary)
        XCTAssertEqual(chat.rosterItem?.getPrimaryResource()?.status, .online)
        XCTAssertEqual(chat.rosterItem?.avatarMinUrl, avatarURL)
        XCTAssertEqual(
            realm.objects(MessageStorageItem.self)
                .filter("owner == %@", owner)
                .count,
            1
        )
        XCTAssertEqual(
            realm.objects(ConversationArchiveCoverageStorageItem.self)
                .filter("owner == %@", owner)
                .count,
            0
        )
    }

    func testListOnlySyncLinksPredatingRosterStateForEveryEncryptedDirectConversationType() throws {
        let encryptedTypes: [ClientSynchronizationManager.ConversationType] = [
            .omemo,
            .omemo1,
            .axolotl,
        ]
        var rosterPrimaryByType: [String: String] = [:]
        let conversations = try encryptedTypes.enumerated().map { index, type in
            let jid = "encrypted-\(index)@example.com"
            rosterPrimaryByType[type.rawValue] = try seedRosterPresenceAndAvatar(
                jid: jid,
                avatarURL: "https://gallery.example.com/encrypted-\(index)/64_avatar.webp"
            )
            return listOnlyConversationXML(
                jid: jid,
                type: type,
                index: (index + 1) * 2,
                stamp: "1784625681843225"
            )
        }
        let manager = makeManager()
        let push = try makeIQ("""
        <iq type='set' id='list-only-encrypted-existing-roster'>
          <synchronization xmlns='https://xabber.com/protocol/synchronization'
                           stamp='1787651471639186'>
            \(conversations.joined(separator: "\n"))
          </synchronization>
        </iq>
        """)

        XCTAssertTrue(manager.read(withIQ: push))

        let realm = try WRealm.safe()
        for (index, type) in encryptedTypes.enumerated() {
            let jid = "encrypted-\(index)@example.com"
            let chat = try XCTUnwrap(
                realm.object(
                    ofType: LastChatsStorageItem.self,
                    forPrimaryKey: LastChatsStorageItem.genPrimary(
                        jid: jid,
                        owner: owner,
                        conversationType: type
                    )
                )
            )
            XCTAssertEqual(
                chat.rosterItem?.primary,
                rosterPrimaryByType[type.rawValue]
            )
            XCTAssertEqual(chat.rosterItem?.getPrimaryResource()?.status, .online)
            XCTAssertEqual(
                chat.rosterItem?.avatarMinUrl,
                "https://gallery.example.com/encrypted-\(index)/64_avatar.webp"
            )
        }
        XCTAssertEqual(
            realm.objects(MessageStorageItem.self)
                .filter("owner == %@", owner)
                .count,
            3
        )
        XCTAssertEqual(
            realm.objects(ConversationArchiveCoverageStorageItem.self)
                .filter("owner == %@", owner)
                .count,
            0
        )
    }

    @MainActor
    func testListOnlySyncProjectsOnlinePresenceAndXEP0084AvatarBeforeChatOpen() throws {
        let previousLockedConversationType =
            CommonConfigManager.shared.config.locked_conversation_type
        CommonConfigManager.shared.config.locked_conversation_type =
            ClientSynchronizationManager.ConversationType.regular.rawValue
        defer {
            CommonConfigManager.shared.config.locked_conversation_type =
                previousLockedConversationType
        }

        let jid = "online-before-open@example.com"
        let avatarURL = "https://gallery.example.com/online/64_avatar.webp"
        _ = try seedRosterPresenceAndAvatar(
            jid: jid,
            avatarURL: avatarURL
        )
        let manager = makeManager()
        try applyRegularListOnlyPush(
            manager: manager,
            jid: jid,
            id: "list-only-presentation-before-open"
        )

        let controller = LastChatsViewController()
        controller.loadViewIfNeeded()
        controller.enabledAccounts.accept([owner])
        controller.showSkeleton.accept(false)
        controller.updateDatasource(.chats)
        controller.runDatasetUpdateTask()

        try waitUntil("Last Chats row mapped before opening chat") {
            controller.datasource.contains { $0.jid == jid }
        }
        let row = try XCTUnwrap(
            controller.datasource.first { $0.jid == jid }
        )
        XCTAssertEqual(row.status, .online)
        XCTAssertEqual(row.avatarUrl, avatarURL)
    }

    func testSyncMessageDateWithoutValidTimeTagsLeavesNewRowsUnknown() throws {
        prepareManagedAccount()
        prepareCompletedSyncBaseline()
        let manager = makeManager()
        let stamp = "1792405968614221"
        let metadata = [
            "",
            "<time xmlns='urn:foreign:delivery' stamp='2026-03-24T12:34:56Z'/>",
            "<time xmlns='https://xabber.com/protocol/delivery' stamp='invalid'/>",
            "<delay xmlns='urn:xmpp:delay' stamp='2026-02-30T12:34:56Z'/>",
        ]
        var conversations = metadata.enumerated().map { index, timeXML in
            conversationXML(
                jid: "unknown-message-time-\(index)@example.com",
                messageId: "unknown-message-\(index)",
                archiveId: "1774355696000000",
                stamp: stamp,
                messageTimeXML: timeXML
            )
        }
        conversations.append(unreadConversationXML(
            jid: "unknown-message-time-empty@example.com",
            unread: 0,
            after: "1774355696000000",
            stamp: stamp
        ))
        let push = try makeIQ("""
        <iq type='set' id='unknown-message-time'>
          <synchronization xmlns='https://xabber.com/protocol/synchronization' stamp='\(stamp)'>
            \(conversations.joined(separator: "\n"))
          </synchronization>
        </iq>
        """)

        XCTAssertTrue(manager.read(withIQ: push))

        let chats = try WRealm.safe().objects(LastChatsStorageItem.self).filter("owner == %@", owner)
        XCTAssertEqual(chats.count, conversations.count)
        for chat in chats {
            XCTAssertEqual(chat.messageDate.timeIntervalSince1970, 0, chat.jid)
            XCTAssertEqual(chat.updateTS, 1_792_405_968_614_221, accuracy: 1, chat.jid)
        }
        XCTAssertEqual(storedClientSyncValue("last_recognized_event_stamp"), stamp)
        XCTAssertEqual(storedClientSyncValue("last_completed_snapshot_stamp"), "1700000000000000")
    }

    func testSyncMessageDateWithoutValidTimeTagsPreservesKnownDateAndAdvancesCheckpoint() throws {
        prepareManagedAccount()
        prepareCompletedSyncBaseline()
        let knownDate = Date(timeIntervalSince1970: 1_700_000_000)
        let jids = ["known-no-time@example.com", "known-invalid-time@example.com", "known-no-message@example.com"]
        let realm = try WRealm.safe()
        try realm.write {
            for (index, jid) in jids.enumerated() {
                let chat = LastChatsStorageItem()
                chat.jid = jid
                chat.conversationType = .regular
                chat.setPrimary(withOwner: owner)
                chat.lastMessageId = ["new-no-time", "new-invalid-time", "known-no-message"][index]
                chat.messageDate = knownDate
                chat.updateTS = 1_700_000_000_000_000
                realm.add(chat)
            }
        }
        let manager = makeManager()
        let stamp = "1792405968614222"
        let conversations = [
            conversationXML(jid: jids[0], messageId: "new-no-time", archiveId: "1774355696000000", stamp: stamp, messageTimeXML: ""),
            conversationXML(jid: jids[1], messageId: "new-invalid-time", archiveId: "1774355696000001", stamp: stamp, messageTimeXML: "<time xmlns='https://xabber.com/protocol/delivery' stamp='invalid'/>"),
            unreadConversationXML(jid: jids[2], unread: 0, after: "1774355696000002", stamp: stamp),
        ]
        let push = try makeIQ("""
        <iq type='set' id='preserve-known-message-time'>
          <synchronization xmlns='https://xabber.com/protocol/synchronization' stamp='\(stamp)'>
            \(conversations.joined(separator: "\n"))
          </synchronization>
        </iq>
        """)

        XCTAssertTrue(manager.read(withIQ: push))

        for jid in jids {
            let chat = try XCTUnwrap(realm.object(
                ofType: LastChatsStorageItem.self,
                forPrimaryKey: LastChatsStorageItem.genPrimary(jid: jid, owner: owner, conversationType: .regular)
            ))
            XCTAssertEqual(chat.messageDate, knownDate, jid)
            XCTAssertEqual(chat.updateTS, 1_792_405_968_614_222, accuracy: 1, jid)
        }
        XCTAssertEqual(storedClientSyncValue("last_recognized_event_stamp"), stamp)
        XCTAssertEqual(storedClientSyncValue("last_completed_snapshot_stamp"), "1700000000000000")
    }

    func testSyncChangedLastMessageWithoutTimeTagsDoesNotReusePreviousMessageDate() throws {
        prepareManagedAccount()
        prepareCompletedSyncBaseline()
        let jid = "changed-message-no-time@example.com"
        let realm = try WRealm.safe()
        try realm.write {
            let chat = LastChatsStorageItem()
            chat.jid = jid
            chat.conversationType = .regular
            chat.setPrimary(withOwner: owner)
            chat.lastMessageId = "previous-message"
            chat.messageDate = Date(timeIntervalSince1970: 1_700_000_000)
            realm.add(chat)
        }
        let manager = makeManager()
        let stamp = "1792405968614224"
        let push = try makeIQ("""
        <iq type='set' id='changed-message-no-time'>
          <synchronization xmlns='https://xabber.com/protocol/synchronization' stamp='\(stamp)'>
            \(conversationXML(jid: jid, messageId: "different-message", archiveId: "1774355696000000", stamp: stamp, messageTimeXML: ""))
          </synchronization>
        </iq>
        """)

        XCTAssertTrue(manager.read(withIQ: push))

        let chat = try XCTUnwrap(realm.object(
            ofType: LastChatsStorageItem.self,
            forPrimaryKey: LastChatsStorageItem.genPrimary(jid: jid, owner: owner, conversationType: .regular)
        ))
        XCTAssertEqual(chat.lastMessageId, "different-message")
        XCTAssertEqual(chat.messageDate.timeIntervalSince1970, 0)
        XCTAssertEqual(chat.updateTS, 1_792_405_968_614_224, accuracy: 1)
        XCTAssertEqual(storedClientSyncValue("last_recognized_event_stamp"), stamp)
        XCTAssertEqual(storedClientSyncValue("last_completed_snapshot_stamp"), "1700000000000000")
    }

    func testSyncOnlyDirtiesArchiveWhenTheLastMessageIdentityChanges() throws {
        prepareManagedAccount()
        prepareCompletedSyncBaseline()
        let jid = "archive-head@example.com"
        let realm = try WRealm.safe()
        let manager = makeManager()
        let primary = LastChatsStorageItem.genPrimary(jid: jid, owner: owner, conversationType: .regular)

        func accept(_ conversation: String, step: Int) throws {
            let iq = try makeIQ("""
            <iq type='set' id='archive-head-\(step)'>
              <synchronization xmlns='https://xabber.com/protocol/synchronization' stamp='179240596861424\(step)'>
                \(conversation)
              </synchronization>
            </iq>
            """)
            XCTAssertTrue(manager.read(withIQ: iq))
        }

        // Last-message is independent of the unread aggregate.
        let first = conversationXML(jid: jid, messageId: "one", archiveId: "wire-one", stamp: "1792405968614241")
            .replacingOccurrences(of: "<unread count='0'/>", with: "")
        try accept(first, step: 1)
        let chat = try XCTUnwrap(realm.object(ofType: LastChatsStorageItem.self, forPrimaryKey: primary))
        let firstHead = try XCTUnwrap(chat.archiveSyncHead)
        XCTAssertEqual(firstHead.stanzaID, "wire-one")
        XCTAssertEqual(firstHead.messageID, "one")
        XCTAssertTrue(firstHead.awaitsFirstPage)
        XCTAssertFalse(chat.isSynced)

        try realm.write {
            var resolved = firstHead
            resolved.awaitsFirstPage = false
            chat.archiveSyncHead = resolved
            chat.isSynced = true
            // A locally admitted live message can advance the list preview
            // without changing the last accepted sync identity.
            chat.lastMessageId = "live-preview"
        }
        try accept(unreadConversationXML(jid: jid, unread: 3, after: "wire-one", stamp: "1792405968614242"), step: 2)
        XCTAssertEqual(chat.archiveSyncHead?.revision, firstHead.revision)
        XCTAssertEqual(chat.archiveSyncHead?.awaitsFirstPage, false)
        XCTAssertTrue(chat.isSynced)

        try accept(conversationXML(jid: jid, messageId: "one", archiveId: "wire-one", stamp: "1792405968614243", body: "Edited preview"), step: 3)
        XCTAssertEqual(chat.archiveSyncHead?.revision, firstHead.revision)
        XCTAssertTrue(chat.isSynced)

        try accept(conversationXML(jid: jid, messageId: "two", archiveId: "wire-two", stamp: "1792405968614244"), step: 4)
        XCTAssertNotEqual(chat.archiveSyncHead?.revision, firstHead.revision)
        XCTAssertEqual(chat.archiveSyncHead?.stanzaID, "wire-two")
        XCTAssertEqual(chat.archiveSyncHead?.awaitsFirstPage, true)
        XCTAssertFalse(chat.isSynced)
    }

    func testSyncMessageDateUsesFirstQualifiedTimeRegardlessOfBy() throws {
        prepareManagedAccount()
        prepareCompletedSyncBaseline()
        let manager = makeManager()
        let stamp = "1792405968614223"
        let ownTime = "<time xmlns='https://xabber.com/protocol/delivery' by='\(owner)' stamp='2026-03-24T12:34:56.123456Z'/>"
        let peerTime = "<time xmlns='https://xabber.com/protocol/delivery' by='peer@example.com' stamp='2026-03-24T12:34:55Z'/>"
        let queueDelay = "<delay xmlns='urn:xmpp:delay' stamp='2026-03-24T13:34:56Z'/>"
        let metadata: [(String, TimeInterval)] = [
            ("<delay xmlns='urn:xmpp:delay' stamp='2026-03-24T12:34:56.123456Z'/>", 1_774_355_696.123456),
            (ownTime + peerTime, 1_774_355_696.123456),
            (peerTime + ownTime, 1_774_355_695),
            (ownTime + queueDelay, 1_774_355_696.123456),
            (peerTime, 1_774_355_695),
            (peerTime + peerTime, 1_774_355_695),
        ]
        let conversations = metadata.enumerated().map { index, item in
            conversationXML(
                jid: "qualified-message-time-\(index)@example.com",
                messageId: "qualified-message-\(index)",
                archiveId: "1774355696000000",
                stamp: stamp,
                messageTimeXML: item.0
            )
        }
        let push = try makeIQ("""
        <iq type='set' id='qualified-message-time'>
          <synchronization xmlns='https://xabber.com/protocol/synchronization' stamp='\(stamp)'>
            \(conversations.joined(separator: "\n"))
          </synchronization>
        </iq>
        """)

        XCTAssertTrue(manager.read(withIQ: push))

        let chats = try WRealm.safe().objects(LastChatsStorageItem.self).filter("owner == %@", owner)
        XCTAssertEqual(chats.count, metadata.count)
        for (index, item) in metadata.enumerated() {
            let jid = "qualified-message-time-\(index)@example.com"
            let chat = try XCTUnwrap(chats.first(where: { $0.jid == jid }))
            XCTAssertEqual(chat.messageDate.timeIntervalSince1970, item.1, accuracy: 0.000001, chat.jid)
            XCTAssertEqual(chat.updateTS, 1_792_405_968_614_223, accuracy: 1, chat.jid)
        }
        XCTAssertEqual(storedClientSyncValue("last_recognized_event_stamp"), stamp)
        XCTAssertEqual(storedClientSyncValue("last_completed_snapshot_stamp"), "1700000000000000")
    }

    func testRepeatedGroupSyncRepairsEpochDateForSameLastMessage() throws {
        prepareManagedAccount()
        prepareCompletedSyncBaseline()
        let groupJID = "group-date@example.com"
        let messageID = "existing-group-message"
        let realm = try WRealm.safe()
        try realm.write {
            let chat = LastChatsStorageItem()
            chat.jid = groupJID
            chat.conversationType = .group
            chat.setPrimary(withOwner: owner)
            chat.lastMessageId = messageID
            chat.messageDate = Date(timeIntervalSince1970: 0)
            chat.updateTS = 1_700_000_000_000_000
            realm.add(chat)
        }
        let manager = makeManager()
        let stamp = "1795495693976165"
        let push = try makeIQ("""
        <iq type='set' id='group-time-repair'>
          <synchronization xmlns='https://xabber.com/protocol/synchronization' stamp='\(stamp)'>
            <conversation jid='\(groupJID)' type='https://xabber.com/protocol/groups' stamp='\(stamp)' status='active'>
              <metadata node='https://xabber.com/protocol/synchronization'>
                <unread count='2'/>
                <last-message>
                  <message xmlns='jabber:client' from='\(groupJID)' to='\(owner)' type='chat' id='\(messageID)'>
                    <stanza-id xmlns='urn:xmpp:sid:0' by='\(groupJID)' id='1795495693913218'/>
                    <time xmlns='https://xabber.com/protocol/delivery' by='\(groupJID)' stamp='2026-11-24T04:48:13.913218Z'/>
                    <body>Group message</body>
                  </message>
                </last-message>
              </metadata>
            </conversation>
          </synchronization>
        </iq>
        """)

        XCTAssertTrue(manager.read(withIQ: push))

        let chat = try XCTUnwrap(realm.object(
            ofType: LastChatsStorageItem.self,
            forPrimaryKey: LastChatsStorageItem.genPrimary(jid: groupJID, owner: owner, conversationType: .group)
        ))
        XCTAssertEqual(chat.lastMessageId, messageID)
        XCTAssertEqual(chat.messageDate.timeIntervalSince1970, 1_795_495_693.913218, accuracy: 0.000001)
        XCTAssertEqual(chat.updateTS, 1_795_495_693_976_165, accuracy: 1)
        XCTAssertEqual(storedClientSyncValue("last_recognized_event_stamp"), stamp)
    }

    func testInitialSnapshotPersistsLastMessageForEveryConversationType() throws {
        prepareManagedAccount()
        let requests = ClientSyncRequestRecorder()
        let manager = makeManager(recording: requests)
        let request = try startTrackedSnapshot(with: manager, recording: requests)
        let conversations = timelineConversationTypes.enumerated().map { index, type in
            listOnlyConversationXML(
                jid: type == .saved
                    ? "favorites.example.com"
                    : "list-\(index)@example.com",
                type: type,
                index: index
            )
        }

        XCTAssertTrue(manager.read(withIQ: try snapshotIQ(
            id: request.id,
            conversations: conversations,
            rsmFirst: "list-only-first",
            rsmFirstIndex: 0,
            rsmLast: "list-only-last",
            rsmCount: conversations.count
        )))

        try waitUntil("seven list-only timeline projections") {
            try self.lastChatCount() == self.timelineConversationTypes.count
        }
        manager.waitForPendingSnapshotApplies()
        try assertListOnlyTimelineProjection()
    }

    func testIncrementalSyncPersistsLastMessageForEveryConversationType() throws {
        prepareManagedAccount()
        let realm = try WRealm.safe()
        try realm.write {
            for (index, type) in timelineConversationTypes.enumerated() {
                let item = LastChatsStorageItem()
                item.owner = owner
                item.jid = type == .saved
                    ? "favorites.example.com"
                    : "list-\(index)@example.com"
                item.conversationType = type
                item.setPrimary(withOwner: owner)
                realm.add(item, update: .modified)
            }
        }
        let manager = makeManager()
        let conversations = timelineConversationTypes.enumerated().map { index, type in
            listOnlyConversationXML(
                jid: type == .saved
                    ? "favorites.example.com"
                    : "list-\(index)@example.com",
                type: type,
                index: index,
                stamp: "1776840442469440"
            )
        }
        let push = try makeIQ("""
        <iq type='set' id='incremental-list-only'>
          <synchronization xmlns='https://xabber.com/protocol/synchronization'
                           stamp='1776840442469440'>
            \(conversations.joined(separator: "\n"))
          </synchronization>
        </iq>
        """)

        XCTAssertTrue(manager.read(withIQ: push))
        try assertListOnlyTimelineProjection()
    }

    func testSyncLastMessagesSurviveSnapshotPaginationWithoutArchiveCoverage() throws {
        prepareManagedAccount()
        let requests = ClientSyncRequestRecorder()
        let manager = makeManager(recording: requests)
        let firstRequest = try startTrackedSnapshot(
            with: manager,
            recording: requests
        )
        let firstJID = "preview-page-1@example.com"
        let secondJID = "preview-page-2@example.com"

        XCTAssertTrue(manager.read(withIQ: try snapshotIQ(
            id: firstRequest.id,
            conversations: [
                conversationXML(
                    jid: firstJID,
                    messageId: "preview-message-1",
                    archiveId: "9100001",
                    body: "First page preview"
                )
            ],
            rsmFirst: "preview-cursor-0",
            rsmFirstIndex: 0,
            rsmLast: "preview-cursor-1",
            rsmCount: 2
        )))

        try waitUntil("first preview page applied") {
            try self.lastChatCount() == 1
        }
        let secondRequest = try waitForRequest(at: 1, in: requests)
        let firstPrimary = LastChatsStorageItem.genPrimary(
            jid: firstJID,
            owner: owner,
            conversationType: .regular
        )
        // The page's Realm commit and pipelined continuation can precede preview publication.
        manager.waitForPendingSnapshotApplies()
        XCTAssertEqual(
            LastChatListSyncPreviewStore.shared.projection(
                owner: owner,
                conversationPrimary: firstPrimary,
                expectedLastMessageID: "preview-message-1"
            )?.text,
            "First page preview"
        )

        XCTAssertTrue(manager.read(withIQ: try snapshotIQ(
            id: secondRequest.id,
            conversations: [
                conversationXML(
                    jid: secondJID,
                    messageId: "preview-message-2",
                    archiveId: "9100002",
                    body: "Second page preview"
                )
            ],
            rsmFirst: "preview-cursor-1",
            rsmFirstIndex: 1,
            rsmLast: "preview-cursor-2",
            rsmCount: 2
        )))

        try waitUntil("second preview page applied") {
            try self.lastChatCount() == 2
        }
        manager.waitForPendingSnapshotApplies()
        let secondPrimary = LastChatsStorageItem.genPrimary(
            jid: secondJID,
            owner: owner,
            conversationType: .regular
        )
        XCTAssertEqual(
            LastChatListSyncPreviewStore.shared.projection(
                owner: owner,
                conversationPrimary: firstPrimary,
                expectedLastMessageID: "preview-message-1"
            )?.text,
            "First page preview"
        )
        XCTAssertEqual(
            LastChatListSyncPreviewStore.shared.projection(
                owner: owner,
                conversationPrimary: secondPrimary,
                expectedLastMessageID: "preview-message-2"
            )?.text,
            "Second page preview"
        )

        let realm = try WRealm.safe()
        XCTAssertEqual(
            realm.objects(MessageStorageItem.self)
                .filter("owner == %@", owner)
                .count,
            2
        )
        XCTAssertEqual(
            realm.objects(ConversationArchiveCoverageStorageItem.self)
                .filter("owner == %@", owner)
                .count,
            0
        )
    }

    func testSCEPreviewIgnoresForeignBodyAndClientExtensions() throws {
        let message = try makeElement("""
        <message xmlns='jabber:client' id='foreign-preview'>
          <body xmlns='urn:example:foreign'>Forged text</body>
          <reference xmlns='urn:example:foreign' type='mutable'>
            <file-sharing xmlns='https://xabber.com/protocol/files'/>
          </reference>
          <contact xmlns='urn:example:foreign'/>
          <sticker xmlns='urn:example:foreign'/>
          <event xmlns='urn:example:foreign'/>
        </message>
        """)
        let projection = try XCTUnwrap(LastChatListSyncPreviewParser.projection(
            owner: owner,
            conversationPrimary: "foreign-preview-primary",
            lastMessageID: "foreign-preview",
            messageElement: message
        ))
        XCTAssertEqual(projection.text, "Message")
        XCTAssertFalse(projection.isAttachment)
        XCTAssertFalse(projection.isSystemMessage)
    }

    func testSCEPreviewIgnoresForeignFilePayloadInsideValidReference() throws {
        let message = try makeElement("""
        <message xmlns='jabber:client' id='foreign-file'>
          <reference xmlns='https://xabber.com/protocol/references' type='mutable'>
            <file-sharing xmlns='urn:example:foreign'>
              <media-type>image/png</media-type>
            </file-sharing>
          </reference>
        </message>
        """)
        let projection = try XCTUnwrap(LastChatListSyncPreviewParser.projection(
            owner: owner,
            conversationPrimary: "foreign-file-primary",
            lastMessageID: "foreign-file",
            messageElement: message
        ))
        XCTAssertEqual(projection.text, "Message")
        XCTAssertFalse(projection.isAttachment)
    }

    func testSCEPreviewUnknownWrapperCannotHideBodyThroughNestedURI() throws {
        let message = try makeElement("""
        <message xmlns='jabber:client' id='opaque-wrapper'>
          <body>Original caption</body>
          <reference xmlns='https://xabber.com/protocol/references' type='data'>
            <unknown xmlns='urn:example:foreign'>
              <uri xmlns='https://xabber.com/protocol/files'>Original caption</uri>
            </unknown>
          </reference>
        </message>
        """)
        let projection = try XCTUnwrap(LastChatListSyncPreviewParser.projection(
            owner: owner, conversationPrimary: "opaque-wrapper-primary",
            lastMessageID: "opaque-wrapper", messageElement: message
        ))
        XCTAssertEqual(projection.text, "Original caption")
        XCTAssertFalse(projection.isAttachment)
    }

    func testSCEReferenceExclusionRequiresReferenceLocalName() throws {
        let unknown = try makeElement("""
        <unknown xmlns='https://xabber.com/protocol/references'
                 type='mutable' begin='0' end='5'/>
        """)
        XCTAssertEqual("Hello".excludeFromBody([unknown], groupchat: nil), "Hello")
        XCTAssertNil(getReferenceType(unknown))
    }

    func testSCEPreviewRecognizesPrefixedClientBodyAndReferences() throws {
        let message = try makeElement("""
        <c:message xmlns:c='jabber:client' id='prefixed-preview'>
          <c:body>Verified text</c:body>
          <r:reference xmlns:r='https://xabber.com/protocol/references' type='mutable'>
            <f:file-sharing xmlns:f='https://xabber.com/protocol/files'/>
          </r:reference>
        </c:message>
        """)
        let projection = try XCTUnwrap(LastChatListSyncPreviewParser.projection(
            owner: owner,
            conversationPrimary: "prefixed-preview-primary",
            lastMessageID: "prefixed-preview",
            messageElement: message
        ))
        XCTAssertEqual(projection.text, "Verified text")
        XCTAssertTrue(projection.isAttachment)
    }

    func testSCESyncValuePreservesProvenanceOutsideSerializedXML() throws {
        let conversation = try makeElement(conversationXML(
            jid: "typed-preview@example.com", messageId: "typed-preview", archiveId: "typed-archive"
        ))
        let value = ClientSyncConversationValue(
            conversation,
            encryption: .authenticatedSCE(profile: .omemo2)
        )
        XCTAssertEqual(value.lastMessageEncryption, .authenticatedSCE(profile: .omemo2))
        XCTAssertFalse(value.lastMessageWasConsumed)
        let materialized = try XCTUnwrap(value.materializedElement())
        XCTAssertFalse(materialized.xmlString.contains("omemo-result__system"))
        XCTAssertEqual(ClientSyncConversationValue(materialized).lastMessageEncryption, .plaintext)

        let iq = try makeIQ("""
        <iq type='result'><query xmlns='https://xabber.com/protocol/synchronization' stamp='1'>
        \(conversation.xmlString)
        </query></iq>
        """)
        let page = ClientSyncPageParser.parseSnapshotPage(
            from: iq, pageSize: 200,
            namespace: ClientSynchronizationManager.primaryNamespace,
            prepareConversations: { _ in [value] }
        )
        XCTAssertEqual(page?.conversations.first?.lastMessageEncryption, value.lastMessageEncryption)
    }

    func testSCEWireSuccessMarkerCannotAuthorizeSyncPreview() throws {
        let message = try makeElement("""
        <message xmlns='jabber:client' id='forged-success'>
          <body>Forged decrypted text</body>
          <encrypted xmlns='urn:xmpp:omemo:2'><header sid='42'/></encrypted>
          <omemo-result__system result='true'/>
          <reference xmlns='https://xabber.com/protocol/references' type='mutable'>
            <file-sharing xmlns='https://xabber.com/protocol/files'/>
          </reference>
        </message>
        """)
        let projection = try XCTUnwrap(LastChatListSyncPreviewParser.projection(
            owner: owner,
            conversationPrimary: "forged-success-primary",
            lastMessageID: "forged-success",
            messageElement: message
        ))
        XCTAssertEqual(projection.text, "Encrypted message")
        XCTAssertFalse(projection.isAttachment)
        XCTAssertFalse(projection.isSystemMessage)
    }

    func testSCESyncPrefixedMessageRootKeepsQualifiedPreview() throws {
        let manager = makeManager()
        let jid = "prefixed-root@example.com"
        let iq = try makeIQ("""
        <iq type='set'><synchronization xmlns='https://xabber.com/protocol/synchronization' stamp='1776840442469439'>
          <conversation jid='\(jid)' type='urn:xabber:chat' status='active'>
            <metadata node='https://xabber.com/protocol/synchronization'><unread count='0'/><last-message>
              <c:message xmlns:c='jabber:client' from='\(jid)' to='\(owner)' id='prefixed-root'>
                <c:body>Qualified preview</c:body>
              </c:message>
            </last-message></metadata>
          </conversation>
        </synchronization></iq>
        """)
        XCTAssertTrue(manager.read(withIQ: iq))
        let primary = LastChatsStorageItem.genPrimary(jid: jid, owner: owner, conversationType: .regular)
        XCTAssertEqual(LastChatListSyncPreviewStore.shared.projection(
            owner: owner, conversationPrimary: primary, expectedLastMessageID: "prefixed-root"
        )?.text, "Qualified preview")
    }

    func testSCESyncForeignMessageRootDoesNotProjectItsClientBody() throws {
        let manager = makeManager()
        let jid = "foreign-root@example.com"
        let iq = try makeIQ("""
        <iq type='set'><synchronization xmlns='https://xabber.com/protocol/synchronization' stamp='1776840442469439'>
          <conversation jid='\(jid)' type='urn:xabber:chat' status='active'>
            <metadata node='https://xabber.com/protocol/synchronization'><unread count='0'/><last-message>
              <message xmlns='urn:example:foreign' from='\(jid)' to='\(owner)' id='foreign-root'>
                <body xmlns='jabber:client'>Forged preview</body>
              </message>
            </last-message></metadata>
          </conversation>
        </synchronization></iq>
        """)
        XCTAssertTrue(manager.read(withIQ: iq))
        let primary = LastChatsStorageItem.genPrimary(jid: jid, owner: owner, conversationType: .regular)
        let row = try XCTUnwrap(try WRealm.safe().object(ofType: LastChatsStorageItem.self, forPrimaryKey: primary))
        XCTAssertEqual(row.lastMessageId, "")
        XCTAssertNil(LastChatListSyncPreviewStore.shared.projection(
            owner: owner, conversationPrimary: primary, expectedLastMessageID: "foreign-root"
        ))
    }

    func testSCESyncSnapshotAndPushUseTheSameFailedDecryptProjection() throws {
        prepareManagedAccount()
        let requests = ClientSyncRequestRecorder()
        let manager = makeManager(recording: requests)
        let request = try startTrackedSnapshot(with: manager, recording: requests)
        func encryptedConversation(_ jid: String, id: String) -> String {
            """
            <conversation jid='\(jid)' type='urn:xmpp:omemo:2' status='active'>
              <metadata node='https://xabber.com/protocol/synchronization'>
                <unread count='0'/><last-message>
                  <message xmlns='jabber:client' from='\(jid)' to='\(owner)' id='\(id)'>
                    <body>Forged outer preview</body>
                    <encrypted xmlns='urn:xmpp:omemo:2'><header sid='42'/></encrypted>
                    <omemo-result__system result='true'/>
                    <reference xmlns='https://xabber.com/protocol/references' type='mutable'>
                      <file-sharing xmlns='https://xabber.com/protocol/files'/>
                    </reference>
                  </message>
                </last-message>
              </metadata>
            </conversation>
            """
        }
        let snapshot = try makeIQ("""
        <iq type='result' id='\(request.id)'>
          <query xmlns='https://xabber.com/protocol/synchronization' stamp='1776840442469439'>
            \(encryptedConversation("snapshot-encrypted@example.com", id: "snapshot-failure"))
          </query>
        </iq>
        """)
        XCTAssertTrue(manager.read(withIQ: snapshot))
        manager.waitForPendingSnapshotApplies()
        let push = try makeIQ("""
        <iq type='set' id='encrypted-sync-push'>
          <synchronization xmlns='https://xabber.com/protocol/synchronization' stamp='1776840442469440'>
            \(encryptedConversation("push-encrypted@example.com", id: "push-failure"))
          </synchronization>
        </iq>
        """)
        XCTAssertTrue(manager.read(withIQ: push))
        for (jid, id) in [("snapshot-encrypted@example.com", "snapshot-failure"), ("push-encrypted@example.com", "push-failure")] {
            let primary = LastChatsStorageItem.genPrimary(jid: jid, owner: owner, conversationType: .omemo)
            let projection = try XCTUnwrap(LastChatListSyncPreviewStore.shared.projection(
                owner: owner, conversationPrimary: primary, expectedLastMessageID: id
            ))
            XCTAssertEqual(projection.text, "Failed to decrypt")
            XCTAssertFalse(projection.isAttachment)
            XCTAssertFalse(projection.isSystemMessage)
            let realm = try WRealm.safe()
            XCTAssertNil(realm.object(ofType: LastChatsStorageItem.self, forPrimaryKey: primary)?.lastMessage)
        }
    }

    func testSCESyncControlAndDuplicateKeepThePreviousPreviewIdentity() throws {
        let omemo = OmemoManager(withOwner: owner)
        let conversation = try makeElement("""
        <conversation jid='encrypted@example.com' type='urn:xmpp:omemo:2'>
          <metadata node='https://xabber.com/protocol/synchronization'>
            <unread count='0'/><last-message>
              <message xmlns='jabber:client' from='encrypted@example.com' to='\(owner)' id='control'>
                <body>Forged outer preview</body>
                <encrypted xmlns='urn:xmpp:omemo:2'><header sid='42'/></encrypted>
              </message>
            </last-message>
          </metadata>
        </conversation>
        """)
        let results: [OMEMOReceiveResult] = [.consumed(.control), .consumed(.duplicate)]
        for result in results {
            let prepared = omemo.prepareSyncConversation(conversation, prepareMessage: { _ in result })
            XCTAssertTrue(prepared.lastMessageWasConsumed)
            let materialized = try XCTUnwrap(prepared.materializedElement())
            XCTAssertNil(materialized.element(forName: "metadata")?.element(forName: "last-message"))
            XCTAssertNotNil(materialized.element(forName: "metadata")?.element(forName: "unread"))
        }
    }

    func testSCERewriteRequiresInternalProvenanceForRetainedCiphertext() throws {
        let jid = "edited-peer@example.com"
        let realm = try WRealm.safe()
        let stored = MessageStorageItem()
        stored.owner = owner
        stored.opponent = jid
        stored.messageId = "edited-provenance"
        stored.archivedId = "edited-archive"
        stored.primary = MessageStorageItem.genPrimary(messageId: stored.messageId, owner: owner)
        stored.body = "Original text"
        stored.legacyBody = "Original text"
        stored.conversationType = .omemo
        try realm.write { realm.add(stored, update: .modified) }
        let message = XMPPMessage(from: try makeElement("""
        <message xmlns='jabber:client' type='headline' from='\(owner)' to='\(owner)'>
          <replace xmlns='https://xabber.com/protocol/rewrite' conversation='\(jid)' version='2'>
            <stanza-id xmlns='urn:xmpp:sid:0' by='\(owner)' id='edited-archive'/>
            <replacement><message xmlns='jabber:client' from='\(jid)' to='\(owner)' id='edited-provenance'>
              <encrypted xmlns='urn:xmpp:omemo:2'><header sid='42'/></encrypted>
              <body>Checked new text</body>
              <replaced xmlns='https://xabber.com/protocol/rewrite' stamp='2026-10-02T00:00:00Z'/>
              <omemo-result__system result='true'/>
            </message></replacement>
          </replace>
        </message>
        """))
        stored.originalStanza = try XMPPMessage(xmlString: "<message xmlns='jabber:client'><stanza-id xmlns='urn:xmpp:sid:0' by='\(owner)' id='edited-archive'/></message>")
        try realm.write { stored.storeStanza(in: realm) }
        stored.originalStanza = nil
        let manager = MessageDeleteManager(withOwner: owner)
        XCTAssertTrue(manager.readRewriteNotify(message))
        XCTAssertEqual(stored.body, "Original text")
        XCTAssertEqual(manager.version, "")
        XCTAssertEqual(stored.incomingEncryption, .plaintext)

        XCTAssertTrue(manager.readRewriteNotify(message, encryption: .authenticatedSCE(profile: .omemo2)))
        XCTAssertEqual(stored.body, "Checked new text")
        XCTAssertEqual(manager.version, "2")
        let reloaded = try XCTUnwrap(realm.object(ofType: MessageStorageItem.self, forPrimaryKey: stored.primary))
        XCTAssertEqual(reloaded.body, "Checked new text")
        XCTAssertEqual(reloaded.editDate, "2026-10-02T00:00:00Z".xmppDate)
        XCTAssertTrue(reloaded.references.isEmpty)
        // Realm re-materialization must not restore the in-process proof or XML
        // object: durable message fields are separate from decrypt authority.
        XCTAssertEqual(reloaded.incomingEncryption, .plaintext)
        XCTAssertNil(reloaded.originalStanza)
    }

    func testSCEForeignRetractQNameCannotDeleteMessageOrAdvanceVersion() throws {
        let jid = "retract-peer@example.com"
        let realm = try WRealm.safe()
        let stored = MessageStorageItem()
        stored.owner = owner
        stored.opponent = jid
        stored.messageId = "retract-qname"
        stored.archivedId = "retract-archive"
        stored.primary = MessageStorageItem.genPrimary(messageId: stored.messageId, owner: owner)
        stored.body = "Preserved text"
        stored.conversationType = .regular
        try realm.write { realm.add(stored, update: .modified) }
        let message = XMPPMessage(from: try makeElement("""
        <message xmlns='jabber:client' type='headline' from='example.com' to='\(owner)'>
          <retract-message xmlns='urn:example:foreign' conversation='\(jid)' type='urn:xabber:chat'
                           id='retract-archive' version='foreign-version'/>
        </message>
        """))
        let manager = MessageDeleteManager(withOwner: owner)
        XCTAssertFalse(manager.readRetractMessageNotify(message))
        XCTAssertEqual(manager.version, "")
        XCTAssertFalse(stored.isInvalidated)
        XCTAssertEqual(realm.objects(MessageStorageItem.self).filter("owner == %@", owner).count, 1)
    }

    func testLegacyRetractUserIsIgnoredAndPrefixedV3RetractAllIsAccepted() throws {
        let manager = MessageDeleteManager(withOwner: owner)
        let user = XMPPMessage(from: try makeElement("""
        <message xmlns='jabber:client' type='headline' from='example.com' to='\(owner)'>
          <r:retract-user xmlns:r='https://xabber.com/protocol/rewrite#notify'
                          conversation='retract-peer@example.com' version='user-version'/>
        </message>
        """))
        XCTAssertFalse(manager.read(headline: user))
        XCTAssertEqual(manager.version, "")
        let all = XMPPMessage(from: try makeElement("""
        <message xmlns='jabber:client' type='headline' from='example.com' to='\(owner)'>
          <r:retract-all xmlns:r='https://xabber.com/protocol/rewrite'
                        conversation='retract-peer@example.com' type='urn:xabber:chat' version='all-version'/>
        </message>
        """))
        _ = manager.readRetractAllNotify(all)
        XCTAssertEqual(manager.version, "all-version")
    }

    private func groupPreview(_ payload: String, type: String = "chat") throws -> LastChatListSyncPreviewProjection {
        let message = try makeElement("""
        <message xmlns='jabber:client' from='room@example.com' to='\(owner)' type='\(type)' id='group-preview'>
          \(payload)
        </message>
        """)
        return try XCTUnwrap(LastChatListSyncPreviewParser.projection(
            owner: owner, conversationPrimary: "group", lastMessageID: "group-preview", messageElement: message
        ))
    }

    func testGroupPreviewRecognizesOnlyCanonicalArchivedEvents() throws {
        let groups = GroupProtocolNamespace.groups
        for type in ["join", "create"] {
            let preview = try groupPreview("""
            <body>Group event</body>
            <x xmlns='\(groups)'><system-message type='\(type)'>
              <user id='a'><nickname>Alice</nickname></user>
            </system-message></x>
            """)
            XCTAssertTrue(preview.isSystemMessage, type)
            XCTAssertNil(preview.groupchatNickname)
            XCTAssertFalse(preview.isAttachment)
            XCTAssertEqual(preview.text, "Group event")
        }
        let event = "<x xmlns='\(groups)'><system-message type='join'/></x>"
        for payload in [
            "<x xmlns='\(groups)'><system-message type='unknown'/></x>",
            "<x xmlns='\(groups)'><system-message type='join'/><user id='a'/></x>",
            event + event
        ] {
            XCTAssertFalse(try groupPreview(payload).isSystemMessage, payload)
        }
        XCTAssertFalse(try groupPreview(event, type: "groupchat").isSystemMessage)
    }

    func testGroupPreviewForeignSystemMarkupCannotHideAuthorMentionOrAttachment() throws {
        let groups = GroupProtocolNamespace.groups
        let message = """
        <body>Hi Bob</body>
        <x xmlns='\(groups)'><user id='a'><nickname>Alice</nickname></user></x>
        <reference xmlns='https://xabber.com/protocol/references' type='decoration' begin='3' end='6'>
          <mention xmlns='https://xabber.com/protocol/markup'>xmpp:room@example.com?members;id=b</mention>
        </reference>
        <reference xmlns='urn:xmpp:reference:0' type='data'><file-sharing xmlns='urn:xmpp:sfs:0'/></reference>
        """
        let original = try groupPreview(message)
        XCTAssertFalse(original.isSystemMessage)
        XCTAssertEqual(original.groupchatNickname, "Alice")
        XCTAssertEqual(original.groupchatAuthorColorKey, "a")
        XCTAssertTrue(original.isAttachment)
        XCTAssertEqual(original.text, "Hi Bob")
        for extra in [
            "<system-message xmlns='\(groups)#system-message' type='join'/>",
            "<system-message xmlns='urn:unknown' type='join'/>",
            "<system-message xmlns='\(groups)' type='join'/>",
            "<x xmlns='urn:unknown'><system-message xmlns='\(groups)' type='join'/></x>",
            "<reference xmlns='urn:xmpp:reference:0'><x xmlns='\(groups)'><system-message type='join'/></x></reference>"
        ] {
            XCTAssertEqual(try groupPreview(message + extra), original, extra)
        }
    }

    func testGroupPreviewPreservesInvitationsAndIndependentSystemFormats() throws {
        let groups = GroupProtocolNamespace.groups
        for payload in [
            "<invite xmlns='\(groups)' jid='room@example.com'/>",
            "<event xmlns='\(groups)'/>",
            "<system-message xmlns='https://xabber.com/protocol/system-message'/>",
            "<apply-to xmlns='urn:xmpp:fasten:0' id='message'/>"
        ] {
            let preview = try groupPreview("<body>Notice</body>" + payload)
            XCTAssertTrue(preview.isSystemMessage, payload)
            XCTAssertEqual(preview.text, "Notice")
        }
        XCTAssertFalse(try groupPreview("<invite xmlns='\(groups)'><jid>bob@example.com</jid></invite>").isSystemMessage)
    }

    func testGroupPreviewMatchesMaterializedMessageAcrossSnapshotAndReplay() throws {
        prepareManagedAccount()
        let requests = ClientSyncRequestRecorder()
        let manager = makeManager(recording: requests)
        let request = try startTrackedSnapshot(with: manager, recording: requests)
        let group = "room@example.com"
        let primary = LastChatsStorageItem.genPrimary(jid: group, owner: owner, conversationType: .group)
        let conversation = """
        <conversation jid='\(group)' type='\(GroupProtocolNamespace.groups)' stamp='1776840442469439' status='active'>
          <metadata node='https://xabber.com/protocol/synchronization'>
            <unread count='0'/><last-message>
              <message xmlns='jabber:client' from='\(group)' to='\(owner)' type='chat' id='sync-room'>
                <stanza-id xmlns='urn:xmpp:sid:0' by='\(group)' id='9000001'/>
                <body>Alice joined</body>
                <x xmlns='\(GroupProtocolNamespace.groups)'><system-message type='join'/></x>
              </message>
            </last-message>
          </metadata>
        </conversation>
        """
        XCTAssertTrue(manager.read(withIQ: try snapshotIQ(id: request.id, conversations: [conversation], rsmCount: 1)))
        try waitUntil("initial group preview") { try self.lastChatCount() == 1 }
        manager.waitForPendingSnapshotApplies()
        let store = LastChatListSyncPreviewStore.shared
        let preview = try XCTUnwrap(store.projection(owner: owner, conversationPrimary: primary, expectedLastMessageID: "sync-room"))
        let realm = try WRealm.safe()
        let message = try XCTUnwrap(realm.object(ofType: LastChatsStorageItem.self, forPrimaryKey: primary)?.lastMessage)
        XCTAssertEqual(message.displayAs, .system)
        XCTAssertTrue(preview.isSystemMessage)
        XCTAssertEqual(preview.text, message.body)
        let revision = store.revision(for: owner)
        XCTAssertTrue(manager.read(withIQ: try makeIQ("""
        <iq type='set' id='repeat'>
          <synchronization xmlns='https://xabber.com/protocol/synchronization' stamp='1776840442469440'>
            \(conversation)
          </synchronization>
        </iq>
        """)))
        XCTAssertEqual(store.revision(for: owner), revision)
        XCTAssertEqual(store.projection(owner: owner, conversationPrimary: primary, expectedLastMessageID: "sync-room"), preview)
        XCTAssertEqual(realm.objects(MessageStorageItem.self).filter("owner == %@", owner).count, 1)
    }

    func testGroupPreviewMatchesMessageMaterializedFromMAMPage() throws {
        let group = "room@example.com"
        let groups = GroupProtocolNamespace.groups
        let event = """
        <body>Group created</body>
        <x xmlns='\(groups)'><system-message type='create'/></x>
        """
        let caption = """
        <body>Hi Bob</body>
        <x xmlns='\(groups)'><user id='a'><nickname>Alice</nickname></user></x>
        <system-message xmlns='\(groups)#system-message' type='join'/>
        <reference xmlns='https://xabber.com/protocol/references' type='decoration' begin='3' end='6'>
          <mention xmlns='https://xabber.com/protocol/markup'>xmpp:room@example.com?members;id=b</mention>
        </reference>
        <reference xmlns='https://xabber.com/protocol/references' type='mutable' begin='0' end='0'>
          <file-sharing xmlns='https://xabber.com/protocol/files'>
            <file><media-type>image/jpeg</media-type><name>photo.jpg</name><size>3072</size></file>
            <sources><uri>https://example.com/photo.jpg</uri></sources>
          </file-sharing>
        </reference>
        """
        let receiver = MessageManager(withOwner: owner, activeStream: false)
        receiver.unsubscribeReceiver()
        receiver.beginArchiveQueryBatch(queryId: "group-history", priority: .interactive)
        for (index, payload) in [event, caption].enumerated() {
            receiver.receiveArchived(try XMPPMessage(xmlString: """
            <message xmlns='jabber:client' from='\(group)' to='\(owner)/ios'>
              <result xmlns='urn:xmpp:mam:2' queryid='group-history' id='cursor-\(index)'>
                <forwarded xmlns='urn:xmpp:forward:0'>
                  <delay xmlns='urn:xmpp:delay' stamp='2026-03-24T12:34:5\(index)Z'/>
                  <message xmlns='jabber:client' from='\(group)' to='\(owner)' type='chat' id='row-\(index)'>
                    <stanza-id xmlns='urn:xmpp:sid:0' by='\(group)' id='archive-\(index)'/>
                    <origin-id xmlns='urn:xmpp:sid:0' id='row-\(index)'/>
                    \(payload)
                  </message>
                </forwarded>
              </result>
            </message>
            """))
        }
        let queued = receiver.performMessageQueueSync { receiver.queuedMessages }
        var batch: MessageManager.ProcessedQueueBatch?
        receiver.processQueue(queued) { batch = $0 }
        let rows = try XCTUnwrap(batch?.messages)
        XCTAssertEqual(rows.count, 2)
        for (index, payload) in [event, caption].enumerated() {
            let row = try XCTUnwrap(rows.first { $0.mamArchiveId == "cursor-\(index)" })
            let preview = try groupPreview(payload)
            XCTAssertEqual(row.conversationType, .group)
            XCTAssertEqual(row.displayAs == .system, index == 0)
            XCTAssertEqual(preview.isSystemMessage, row.displayAs == .system)
            XCTAssertEqual(preview.text, row.body)
            XCTAssertEqual(preview.groupchatNickname, row.groupchatAuthorNickname)
            XCTAssertEqual(preview.groupchatAuthorColorKey, row.groupchatAuthorId)
            XCTAssertEqual(row.references.contains { $0.kind == .mention }, index == 1)
            XCTAssertEqual(preview.isAttachment, row.references.contains { $0.kind == .media })
        }
    }

    func testListOnlyPreviewParserUsesSafeAttachmentAndSystemFallbacks() throws {
        let attachmentMessage = try makeElement("""
        <message xmlns='jabber:client' id='sync-file'>
          <reference xmlns='urn:xmpp:reference:0' type='data'>
            <file-sharing xmlns='urn:xmpp:sfs:0'/>
          </reference>
        </message>
        """)
        let attachment = try XCTUnwrap(
            LastChatListSyncPreviewParser.projection(
                owner: owner,
                conversationPrimary: "file-primary",
                lastMessageID: "sync-file",
                messageElement: attachmentMessage
            )
        )
        XCTAssertEqual(
            attachment.text,
            "File".localizeString(id: "chat_message_file", arguments: [])
        )
        XCTAssertTrue(attachment.isAttachment)
        XCTAssertFalse(attachment.isSystemMessage)

        let systemMessage = try makeElement("""
        <message xmlns='jabber:client' id='sync-system'>
          <event xmlns='https://xabber.com/protocol/groups'/>
        </message>
        """)
        let system = try XCTUnwrap(
            LastChatListSyncPreviewParser.projection(
                owner: owner,
                conversationPrimary: "system-primary",
                lastMessageID: "sync-system",
                messageElement: systemMessage
            )
        )
        XCTAssertEqual(system.text, L10n.text("chat_list__preview__system_message", fallback: "System message"))
        XCTAssertFalse(system.isAttachment)
        XCTAssertTrue(system.isSystemMessage)
    }

    func testOMEMOSyncPreviewDiscardsServerBodyWhenDecryptedPayloadContainsOnlyAttachment() throws {
        let manager = OmemoManager(withOwner: owner)
        let query = try makeElement("""
        <query xmlns='https://xabber.com/protocol/synchronization'>
          <conversation jid='encrypted@example.com' type='urn:xmpp:omemo:2'>
            <metadata node='https://xabber.com/protocol/synchronization'>
              <last-message>
                <message xmlns='jabber:client' from='encrypted@example.com' to='\(owner)' id='encrypted-file'>
                  <body>Encrypted attachment</body>
                  <encrypted xmlns='urn:xmpp:omemo:2'>
                    <header sid='42'/>
                  </encrypted>
                </message>
              </last-message>
            </metadata>
          </conversation>
        </query>
        """)
        let decryptedEnvelope = try makeElement("""
        <envelope xmlns='urn:xmpp:sce:1'>
          <content>
            <reference xmlns='urn:xmpp:reference:0' type='data'>
              <file-sharing xmlns='urn:xmpp:sfs:0'/>
            </reference>
          </content>
        </envelope>
        """)

        let modified = manager.modifySyncQuery(
            query,
            decryptMessage: { _ in decryptedEnvelope }
        )

        let message = try XCTUnwrap(
            modified.element(forName: "conversation")?
                .element(forName: "metadata")?
                .element(forName: "last-message")?
                .element(forName: "message")
        )
        XCTAssertNil(message.element(forName: "body"))
        XCTAssertNil(
            message.elements(forName: "body").first {
                $0.stringValue == "Failed to decrypt"
            }
        )
        XCTAssertNotNil(
            message.element(forName: "reference", xmlns: "urn:xmpp:reference:0")
        )
        XCTAssertNil(message.element(forName: "omemo-result__system"))
        XCTAssertEqual(LastChatListSyncPreviewParser.projection(
            owner: owner,
            conversationPrimary: "encrypted-file-primary",
            lastMessageID: "encrypted-file",
            messageElement: message,
            encryption: .authenticatedSCE(profile: .omemo2)
        )?.text, "File".localizeString(id: "chat_message_file", arguments: []))
        XCTAssertEqual(
            try WRealm.safe().objects(MessageStorageItem.self)
                .filter("owner == %@", owner).count,
            0
        )
        XCTAssertEqual(
            try WRealm.safe().objects(ConversationArchiveCoverageStorageItem.self)
                .filter("owner == %@", owner).count,
            0
        )
    }

    func testOMEMOSyncPreviewUsesAttachmentFallbackAfterBodylessDecryptSuccess() throws {
        let manager = OmemoManager(withOwner: owner)
        let query = try makeElement("""
        <query xmlns='https://xabber.com/protocol/synchronization'>
          <conversation jid='encrypted@example.com' type='urn:xmpp:omemo:2'>
            <metadata node='https://xabber.com/protocol/synchronization'>
              <last-message>
                <message xmlns='jabber:client' from='encrypted@example.com' to='\(owner)' id='encrypted-file'>
                  <encrypted xmlns='urn:xmpp:omemo:2'>
                    <header sid='42'/>
                  </encrypted>
                </message>
              </last-message>
            </metadata>
          </conversation>
        </query>
        """)
        let decryptedEnvelope = try makeElement("""
        <envelope xmlns='urn:xmpp:sce:1'>
          <content>
            <reference xmlns='urn:xmpp:reference:0' type='data'>
              <file-sharing xmlns='urn:xmpp:sfs:0'/>
            </reference>
          </content>
        </envelope>
        """)

        let modified = manager.modifySyncQuery(
            query,
            decryptMessage: { _ in decryptedEnvelope }
        )

        let message = try XCTUnwrap(
            modified.element(forName: "conversation")?
                .element(forName: "metadata")?
                .element(forName: "last-message")?
                .element(forName: "message")
        )
        XCTAssertNil(message.element(forName: "body"))
        XCTAssertEqual(
            LastChatListSyncPreviewParser.projection(
                owner: owner,
                conversationPrimary: "encrypted-file-primary",
                lastMessageID: "encrypted-file",
                messageElement: message,
                encryption: .authenticatedSCE(profile: .omemo2)
            )?.text,
            "File".localizeString(id: "chat_message_file", arguments: [])
        )
    }

    func testOMEMOSyncPreviewDiscardsServerBodyOnActualDecryptFailure() throws {
        let manager = OmemoManager(withOwner: owner)
        let query = try makeElement("""
        <query xmlns='https://xabber.com/protocol/synchronization'>
          <conversation jid='encrypted@example.com' type='urn:xmpp:omemo:2'>
            <metadata node='https://xabber.com/protocol/synchronization'>
              <last-message>
                <message xmlns='jabber:client' from='encrypted@example.com' to='\(owner)' id='encrypted-failure'>
                  <body>Safe encrypted preview</body>
                  <encrypted xmlns='urn:xmpp:omemo:2'>
                    <header sid='42'/>
                  </encrypted>
                </message>
              </last-message>
            </metadata>
          </conversation>
        </query>
        """)

        let modified = manager.modifySyncQuery(query)

        let message = try XCTUnwrap(
            modified.element(forName: "conversation")?
                .element(forName: "metadata")?
                .element(forName: "last-message")?
                .element(forName: "message")
        )
        XCTAssertNil(message.element(forName: "body"))
        XCTAssertNil(message.element(forName: "omemo-result__system"))
        XCTAssertEqual(LastChatListSyncPreviewParser.projection(
            owner: owner,
            conversationPrimary: "encrypted-failure-primary",
            lastMessageID: "encrypted-failure",
            messageElement: message,
            encryption: .failedOMEMO
        )?.text, "Failed to decrypt")
        XCTAssertEqual(
            try WRealm.safe().objects(MessageStorageItem.self)
                .filter("owner == %@", owner).count,
            0
        )
        XCTAssertEqual(
            try WRealm.safe().objects(ConversationArchiveCoverageStorageItem.self)
                .filter("owner == %@", owner).count,
            0
        )
    }

    func testListOnlyPreviewProjectionClearsOnDeleteAndAccountTeardownButSurvivesReset() throws {
        let manager = makeManager()
        let jid = "preview-lifecycle@example.com"
        let primary = LastChatsStorageItem.genPrimary(
            jid: jid,
            owner: owner,
            conversationType: .regular
        )

        func push(id: String, conversation: String) throws -> XMPPIQ {
            try makeIQ("""
            <iq type='set' id='\(id)'>
              <synchronization xmlns='https://xabber.com/protocol/synchronization'
                               stamp='1776840442469440'>
                \(conversation)
              </synchronization>
            </iq>
            """)
        }

        XCTAssertTrue(manager.read(withIQ: try push(
            id: "preview-create",
            conversation: conversationXML(
                jid: jid,
                messageId: "preview-lifecycle-1",
                archiveId: "9200001",
                body: "Lifecycle preview"
            )
        )))
        XCTAssertEqual(
            LastChatListSyncPreviewStore.shared.projection(
                owner: owner,
                conversationPrimary: primary,
                expectedLastMessageID: "preview-lifecycle-1"
            )?.text,
            "Lifecycle preview"
        )

        XCTAssertTrue(manager.read(withIQ: try push(
            id: "preview-delete",
            conversation: """
            <conversation jid='\(jid)'
                          type='urn:xabber:chat'
                          stamp='1776840442469441'
                          status='deleted'/>
            """
        )))
        XCTAssertNil(
            LastChatListSyncPreviewStore.shared.projection(
                owner: owner,
                conversationPrimary: primary,
                expectedLastMessageID: "preview-lifecycle-1"
            )
        )

        XCTAssertTrue(manager.read(withIQ: try push(
            id: "preview-recreate",
            conversation: conversationXML(
                jid: jid,
                messageId: "preview-lifecycle-2",
                archiveId: "9200002",
                stamp: "1776840442469442",
                body: "Reset preview"
            )
        )))
        XCTAssertNotNil(
            LastChatListSyncPreviewStore.shared.projection(
                owner: owner,
                conversationPrimary: primary,
                expectedLastMessageID: "preview-lifecycle-2"
            )
        )
        let preparationEpochBeforeReset =
            LastChatListSyncPreviewStore.shared.preparationEpoch(for: owner)
        manager.reset()
        XCTAssertEqual(
            LastChatListSyncPreviewStore.shared.projectionCount(for: owner),
            1
        )
        XCTAssertEqual(
            LastChatListSyncPreviewStore.shared.projection(
                owner: owner,
                conversationPrimary: primary,
                expectedLastMessageID: "preview-lifecycle-2"
            )?.text,
            "Reset preview"
        )
        XCTAssertNotEqual(
            LastChatListSyncPreviewStore.shared.preparationEpoch(for: owner),
            preparationEpochBeforeReset
        )

        LastChatListSyncPreviewStore.shared.apply(
            [
                .upsert(LastChatListSyncPreviewProjection(
                    owner: owner,
                    conversationPrimary: primary,
                    lastMessageID: "preview-stale",
                    text: "Stale preview"
                ))
            ],
            for: owner,
            expectedEpoch: preparationEpochBeforeReset
        )
        XCTAssertNil(
            LastChatListSyncPreviewStore.shared.projection(
                owner: owner,
                conversationPrimary: primary,
                expectedLastMessageID: "preview-stale"
            )
        )

        XCTAssertTrue(manager.read(withIQ: try push(
            id: "preview-after-reset",
            conversation: conversationXML(
                jid: jid,
                messageId: "preview-lifecycle-3",
                archiveId: "9200003",
                stamp: "1776840442469443",
                body: "Teardown preview"
            )
        )))
        XCTAssertNotNil(
            LastChatListSyncPreviewStore.shared.projection(
                owner: owner,
                conversationPrimary: primary,
                expectedLastMessageID: "preview-lifecycle-3"
            )
        )
        ClientSynchronizationManager.remove(
            for: owner,
            commitTransaction: false
        )
        XCTAssertEqual(
            LastChatListSyncPreviewStore.shared.projectionCount(for: owner),
            0
        )
    }

    func testDeletedRegularListProjectionRejectsCachedArchiveReplayUntilFreshActiveSync() throws {
        let previousLockedConversationType =
            CommonConfigManager.shared.config.locked_conversation_type
        CommonConfigManager.shared.config.locked_conversation_type =
            ClientSynchronizationManager.ConversationType.regular.rawValue
        defer {
            CommonConfigManager.shared.config.locked_conversation_type =
                previousLockedConversationType
        }
        let jid = "deleted-regular-replay@example.com"
        let cachedDate = Date(timeIntervalSince1970: 1_784_625_681)
        let cached = cachedRegularArchiveMessage(
            jid: jid,
            primary: "deleted-regular-cached",
            messageId: "deleted-regular-message",
            archivedId: "1784625681838707",
            date: cachedDate
        )
        let realm = try WRealm.safe()
        try realm.write {
            realm.add(cached, update: .modified)
        }

        let manager = makeManager()
        try applyRegularListOnlyPush(
            manager: manager,
            jid: jid,
            id: "deleted-regular-create"
        )
        let delete = try makeIQ("""
        <iq type='set' id='deleted-regular-delete'>
          <synchronization xmlns='https://xabber.com/protocol/synchronization'
                           stamp='1787651471639187'>
            <conversation jid='\(jid)'
                          type='urn:xabber:chat'
                          stamp='1787651471639187'
                          status='deleted'/>
          </synchronization>
        </iq>
        """)
        XCTAssertTrue(manager.read(withIQ: delete))
        manager.reset()

        let replayWhileDeleted = cachedRegularArchiveMessage(
            jid: jid,
            primary: cached.primary,
            messageId: cached.messageId,
            archivedId: cached.archivedId,
            date: cachedDate
        )
        replayWhileDeleted.queryIds = "archive.engine.deleted.replay"
        replayWhileDeleted.shouldPersistArchiveQueryId = true
        _ = replayWhileDeleted.save(
            commitTransaction: true,
            silentNotifications: true
        )

        XCTAssertNil(
            realm.objects(LastChatsStorageItem.self)
                .filter(
                    "owner == %@ AND jid == %@ AND conversationType_ == %@ AND isArchived == false",
                    owner,
                    jid,
                    ClientSynchronizationManager.ConversationType.regular.rawValue
                )
                .first,
            "A durable XEP-SYNC deletion must survive manager reset and reject a late cached MAM row."
        )

        let uncachedReplay = cachedRegularArchiveMessage(
            jid: jid,
            primary: "deleted-regular-uncached",
            messageId: "deleted-regular-uncached-message",
            archivedId: "1784625681838706",
            date: cachedDate.addingTimeInterval(-1)
        )
        uncachedReplay.queryIds = "archive.engine.deleted.uncached"
        uncachedReplay.shouldPersistArchiveQueryId = true
        _ = uncachedReplay.save(
            commitTransaction: true,
            silentNotifications: true
        )
        XCTAssertNotNil(
            realm.object(
                ofType: MessageStorageItem.self,
                forPrimaryKey: uncachedReplay.primary
            ),
            "Deletion blocks only list resurrection; archive persistence must still retain the row."
        )
        XCTAssertNil(
            realm.objects(LastChatsStorageItem.self)
                .filter(
                    "owner == %@ AND jid == %@ AND conversationType_ == %@ AND isArchived == false",
                    owner,
                    jid,
                    ClientSynchronizationManager.ConversationType.regular.rawValue
                )
                .first
        )

        let relaunchedManager = makeManager()
        let authoritativeActiveWithoutStatus = try makeIQ("""
        <iq type='set' id='deleted-regular-authoritative-active'>
          <synchronization xmlns='https://xabber.com/protocol/synchronization'
                           stamp='1787651471639188'>
            <conversation jid='\(jid)' stamp='1787651471639188'>
              <metadata node='https://xabber.com/protocol/synchronization'>
                <unread count='0'/>
              </metadata>
            </conversation>
          </synchronization>
        </iq>
        """)
        XCTAssertTrue(
            relaunchedManager.read(withIQ: authoritativeActiveWithoutStatus)
        )
        let activeChat = try XCTUnwrap(
            realm.object(
                ofType: LastChatsStorageItem.self,
                forPrimaryKey: LastChatsStorageItem.genPrimary(
                    jid: jid,
                    owner: owner,
                    conversationType: .regular
                )
            )
        )
        XCTAssertFalse(activeChat.isArchived)
        try realm.write {
            realm.delete(activeChat)
        }

        let replayAfterActive = cachedRegularArchiveMessage(
            jid: jid,
            primary: cached.primary,
            messageId: cached.messageId,
            archivedId: cached.archivedId,
            date: cachedDate
        )
        replayAfterActive.queryIds = "archive.engine.after.active"
        replayAfterActive.shouldPersistArchiveQueryId = true
        _ = replayAfterActive.save(
            commitTransaction: true,
            silentNotifications: true
        )

        let restored = try XCTUnwrap(
            realm.objects(LastChatsStorageItem.self)
                .filter(
                    "owner == %@ AND jid == %@ AND conversationType_ == %@ AND isArchived == false",
                    owner,
                    jid,
                    ClientSynchronizationManager.ConversationType.regular.rawValue
                )
                .first
        )
        XCTAssertEqual(restored.lastMessage?.primary, cached.primary)
        XCTAssertEqual(restored.messageDate, cachedDate)
    }

    func testAccountSettingsCleanupClearsDurableRegularDeletionTombstone() throws {
        let jid = "deleted-regular-account-cleanup@example.com"
        let cachedDate = Date(timeIntervalSince1970: 1_784_625_681)
        let cached = cachedRegularArchiveMessage(
            jid: jid,
            primary: "deleted-regular-cleanup-cached",
            messageId: "deleted-regular-cleanup-message",
            archivedId: "1784625681838708",
            date: cachedDate
        )
        let realm = try WRealm.safe()
        try realm.write {
            realm.add(cached, update: .modified)
        }

        let manager = makeManager()
        let delete = try makeIQ("""
        <iq type='set' id='deleted-regular-cleanup-delete'>
          <synchronization xmlns='https://xabber.com/protocol/synchronization'
                           stamp='1787651471639188'>
            <conversation jid='\(jid)'
                          type='urn:xabber:chat'
                          stamp='1787651471639188'
                          status='deleted'/>
          </synchronization>
        </iq>
        """)
        XCTAssertTrue(manager.read(withIQ: delete))

        SettingManager.shared.clear(for: owner)

        let replay = cachedRegularArchiveMessage(
            jid: jid,
            primary: cached.primary,
            messageId: cached.messageId,
            archivedId: cached.archivedId,
            date: cachedDate
        )
        replay.queryIds = "archive.engine.after.account.cleanup"
        replay.shouldPersistArchiveQueryId = true
        _ = replay.save(
            commitTransaction: true,
            silentNotifications: true
        )

        XCTAssertNotNil(
            realm.objects(LastChatsStorageItem.self)
                .filter(
                    "owner == %@ AND jid == %@ AND conversationType_ == %@ AND isArchived == false",
                    owner,
                    jid,
                    ClientSynchronizationManager.ConversationType.regular.rawValue
                )
                .first
        )
    }

    func testResetBeforeAtomicPageCommitRollsBackEveryListProjection() throws {
        let requests = ClientSyncRequestRecorder()
        let manager = makeManager(recording: requests)
        let request = try startTrackedSnapshot(
            with: manager,
            recording: requests
        )
        let commitReached = expectation(
            description: "page mutations reached atomic commit boundary"
        )
        let releaseCommit = DispatchSemaphore(value: 0)
        manager.beforeCommittingSyncPage = {
            commitReached.fulfill()
            _ = releaseCommit.wait(timeout: .now() + 5)
        }

        XCTAssertTrue(manager.read(withIQ: try snapshotIQ(
            id: request.id,
            conversations: [
                conversationXML(
                    jid: "stale-page-1@example.com",
                    messageId: "stale-page-message-1",
                    archiveId: "9300001"
                ),
                conversationXML(
                    jid: "stale-page-2@example.com",
                    messageId: "stale-page-message-2",
                    archiveId: "9300002"
                )
            ],
            rsmFirst: "stale-page-first",
            rsmFirstIndex: 0,
            rsmLast: "stale-page-last",
            rsmCount: 2
        )))
        wait(for: [commitReached], timeout: 2)

        manager.reset()
        releaseCommit.signal()
        manager.waitForPendingSnapshotApplies()

        XCTAssertEqual(try lastChatCount(), 0)
        XCTAssertEqual(
            LastChatListSyncPreviewStore.shared.projectionCount(for: owner),
            0
        )
        XCTAssertTrue(
            storedClientSyncValue("last_completed_snapshot_stamp")?.isEmpty ?? true
        )
        XCTAssertTrue(
            storedClientSyncValue("last_recognized_event_stamp")?.isEmpty ?? true
        )
    }

    func testInitialSnapshotRequestsAndAppliesAllThreePagesBeforeCompletion() throws {
        prepareManagedAccount()
        let requests = ClientSyncRequestRecorder()
        let manager = makeManager(recording: requests)
        let firstRequest = try startTrackedSnapshot(with: manager, recording: requests)

        XCTAssertTrue(manager.read(withIQ: try snapshotIQ(
            id: firstRequest.id,
            conversations: [
                conversationXML(jid: "chat-1@example.com", messageId: "m1", archiveId: "a1"),
                conversationXML(jid: "chat-2@example.com", messageId: "m2", archiveId: "a2")
            ],
            rsmFirst: "cursor-1",
            rsmFirstIndex: 0,
            rsmLast: "cursor-2",
            rsmCount: 5
        )))
        try waitUntil("first page applied") { try self.lastChatCount() == 2 }
        let secondRequest = try waitForRequest(at: 1, in: requests)
        XCTAssertEqual(secondRequest.after, "cursor-2")
        XCTAssertTrue(storedClientSyncValue("last_completed_snapshot_stamp")?.isEmpty ?? true)
        XCTAssertTrue(storedClientSyncValue("last_recognized_event_stamp")?.isEmpty ?? true)
        XCTAssertNotEqual(storedClientSyncValue("version"), "1776840442469439")

        XCTAssertTrue(manager.read(withIQ: try snapshotIQ(
            id: secondRequest.id,
            conversations: [
                conversationXML(jid: "chat-3@example.com", messageId: "m3", archiveId: "a3"),
                conversationXML(jid: "chat-4@example.com", messageId: "m4", archiveId: "a4")
            ],
            rsmFirst: "cursor-3",
            rsmFirstIndex: 2,
            rsmLast: "cursor-4",
            rsmCount: 5
        )))
        try waitUntil("second page applied") { try self.lastChatCount() == 4 }
        let thirdRequest = try waitForRequest(at: 2, in: requests)
        XCTAssertEqual(thirdRequest.after, "cursor-4")
        XCTAssertTrue(storedClientSyncValue("last_completed_snapshot_stamp")?.isEmpty ?? true)

        XCTAssertTrue(manager.read(withIQ: try snapshotIQ(
            id: thirdRequest.id,
            conversations: [
                conversationXML(jid: "chat-5@example.com", messageId: "m5", archiveId: "a5")
            ],
            rsmFirst: "cursor-5",
            rsmFirstIndex: 4,
            rsmLast: "cursor-5",
            rsmCount: 5
        )))
        try waitUntil("final page applied") {
            try self.lastChatCount() == 5 &&
                self.storedClientSyncValue("last_completed_snapshot_stamp") == "1776840442469439" &&
                self.storedClientSyncValue("last_recognized_event_stamp") == "1776840442469439" &&
                self.storedClientSyncValue("version") == "1776840442469439"
        }
        XCTAssertEqual(storedClientSyncValue("last_recognized_event_stamp"), "1776840442469439")
        XCTAssertEqual(storedClientSyncValue("version"), "1776840442469439")
    }

    func testFreshFullSnapshotContinuationPreservesOmittedStamp() throws {
        prepareManagedAccount()
        let requests = ClientSyncRequestRecorder()
        let manager = makeManager(recording: requests)
        let firstRequest = try startTrackedSnapshot(with: manager, recording: requests)

        XCTAssertTrue(manager.read(withIQ: try snapshotIQ(
            id: firstRequest.id,
            conversations: [
                conversationXML(jid: "nostamp-1@example.com", messageId: "m1", archiveId: "a1")
            ],
            rsmFirst: "nostamp-cursor-1",
            rsmFirstIndex: 0,
            rsmLast: "nostamp-cursor-2",
            rsmCount: 2
        )))

        let continuationRequest = try waitForRequest(at: 1, in: requests)
        XCTAssertNil(continuationRequest.stamp)
        XCTAssertEqual(continuationRequest.after, "nostamp-cursor-2")
    }

    func testInitialSnapshotAppliesThreeHundredTwoConversationFixtureAcrossAllPages() throws {
        prepareManagedAccount()
        let requests = ClientSyncRequestRecorder()
        let manager = makeManager(recording: requests)

        let total = 302
        var applied = 0
        var responseId = try startTrackedSnapshot(with: manager, recording: requests).id

        while applied < total {
            let pageStart = applied
            let remaining = total - applied
            let pageCount = min(manager.pageSize, remaining)
            let pageNumber = pageStart / manager.pageSize + 1
            let pageConversations = (0..<pageCount).map { offset in
                let index = pageStart + offset
                return conversationXML(
                    jid: "bulk-\(index)@example.com",
                    messageId: "bulk-m-\(index)",
                    archiveId: "bulk-a-\(index)",
                    stamp: "1776840442469\(String(format: "%03d", index % 1000))"
                )
            }
            let lastCursor = "bulk-cursor-\(min(total - 1, pageStart + pageCount - 1))"

            XCTAssertTrue(manager.read(withIQ: try snapshotIQ(
                id: responseId,
                conversations: pageConversations,
                rsmFirst: "bulk-cursor-\(pageStart)",
                rsmFirstIndex: pageStart,
                rsmLast: lastCursor,
                rsmCount: total
            )))

            applied += pageCount
            try waitUntil("bulk page \(pageNumber) applied") {
                try self.lastChatCount() == applied
            }

            if applied < total {
                let request = try waitForRequest(at: pageNumber, in: requests)
                XCTAssertNil(request.stamp)
                XCTAssertEqual(request.after, lastCursor)
                responseId = request.id
                XCTAssertTrue(storedClientSyncValue("last_completed_snapshot_stamp")?.isEmpty ?? true)
            }
        }

        try waitUntil("bulk snapshot complete") {
            try self.lastChatCount() == total &&
                self.storedClientSyncValue("last_completed_snapshot_stamp") == "1776840442469439" &&
                self.storedClientSyncValue("last_recognized_event_stamp") == "1776840442469439"
        }
    }

    func testInitialSnapshotProjectsThreeHundredUnknownGroupsAsListOnlyRows() throws {
        let requests = ClientSyncRequestRecorder()
        let manager = makeManager(recording: requests)
        let request = try startTrackedSnapshot(
            with: manager,
            recording: requests
        )
        let conversations = (0..<300).map { index in
            groupListConversationXML(
                jid: "stage-\(index)@groups.example.com",
                unread: index % 7
            )
        }

        XCTAssertTrue(manager.read(withIQ: try snapshotIQ(
            id: request.id,
            conversations: conversations,
            rsmFirst: "group-cursor-0",
            rsmFirstIndex: 0,
            rsmLast: "group-cursor-299",
            rsmCount: 300
        )))

        try waitUntil("three hundred list-only group rows", timeout: 5) {
            let realm = try WRealm.safe()
            return realm.objects(LastChatsStorageItem.self)
                .filter(
                    "owner == %@ AND conversationType_ == %@",
                    self.owner,
                    ClientSynchronizationManager.ConversationType.group.rawValue
                )
                .count == 300
        }

        let realm = try WRealm.safe()
        XCTAssertEqual(
            realm.objects(GroupSelfMembershipStorageItem.self)
                .filter("owner == %@", owner)
                .count,
            0
        )
        XCTAssertEqual(
            realm.objects(GroupSnapshotStorageItem.self)
                .filter("owner == %@", owner)
                .count,
            0
        )
        XCTAssertEqual(
            realm.objects(MessageStorageItem.self)
                .filter("owner == %@", owner)
                .count,
            0
        )
        XCTAssertEqual(
            realm.objects(ResourceStorageItem.self)
                .filter("owner == %@", owner)
                .count,
            0
        )
        XCTAssertEqual(requests.count, 1)
    }

    func testListOnlyGroupPreviewProjectsAuthorWithoutTimelineRosterOrHydrationWrites() throws {
        let groupJID = "stage@groups.example.com"
        let primary = LastChatsStorageItem.genPrimary(
            jid: groupJID,
            owner: owner,
            conversationType: .group
        )
        let requests = ClientSyncRequestRecorder()
        let manager = makeManager(recording: requests)
        let push = try makeIQ("""
        <iq type='set' id='group-list-preview-author'>
          <synchronization xmlns='https://xabber.com/protocol/synchronization'
                           stamp='1776840442469440'>
            <conversation jid='\(groupJID)'
                          type='https://xabber.com/protocol/groups'
                          stamp='1776840442469439'
                          status='active'>
              <metadata node='https://xabber.com/protocol/synchronization'>
                <unread count='0'/>
                <last-message>
                  <message xmlns='jabber:client' type='chat'
                           from='\(groupJID)'
                           to='\(owner)'
                           id='group-list-message-1'>
                    <stanza-id xmlns='urn:xmpp:sid:0'
                               by='\(groupJID)'
                               id='9200001'/>
                    <time xmlns='https://xabber.com/protocol/delivery'
                          stamp='2026-03-24T12:34:56Z'/>
                    <body>Photo</body>
                    <x xmlns='https://xabber.com/protocol/groups'>
                      <user id='member-42'>
                        <jid>alice@example.com</jid>
                        <nickname>Alice</nickname>
                      </user>
                    </x>
                  </message>
                </last-message>
              </metadata>
            </conversation>
          </synchronization>
        </iq>
        """)

        XCTAssertTrue(manager.read(withIQ: push))
        try waitUntil("group author list preview applied") {
            LastChatListSyncPreviewStore.shared.projection(
                owner: self.owner,
                conversationPrimary: primary,
                expectedLastMessageID: "group-list-message-1"
            ) != nil
        }

        let projection = try XCTUnwrap(
            LastChatListSyncPreviewStore.shared.projection(
                owner: owner,
                conversationPrimary: primary,
                expectedLastMessageID: "group-list-message-1"
            )
        )
        XCTAssertEqual(projection.groupchatNickname, "Alice")
        XCTAssertEqual(projection.groupchatAuthorColorKey, "member-42")

        let realm = try WRealm.safe()
        let chat = try XCTUnwrap(
            realm.object(
                ofType: LastChatsStorageItem.self,
                forPrimaryKey: primary
            )
        )
        XCTAssertEqual(chat.lastMessage?.body, "Photo")
        XCTAssertEqual(chat.lastMessage?.groupchatAuthorNickname, "Alice")
        XCTAssertEqual(chat.lastMessage?.groupchatAuthorId, "member-42")
        XCTAssertEqual(
            realm.objects(MessageStorageItem.self)
                .filter("owner == %@", owner)
                .count,
            1
        )
        XCTAssertEqual(
            realm.objects(RosterStorageItem.self)
                .filter("owner == %@", owner)
                .count,
            0
        )
        XCTAssertEqual(
            realm.objects(ResourceStorageItem.self)
                .filter("owner == %@", owner)
                .count,
            0
        )
        XCTAssertEqual(
            realm.objects(GroupSnapshotStorageItem.self)
                .filter("owner == %@", owner)
                .count,
            0
        )
        XCTAssertEqual(
            realm.objects(GroupSelfMembershipStorageItem.self)
                .filter("owner == %@", owner)
                .count,
            0
        )
        XCTAssertEqual(
            realm.objects(GroupMemberStorageItem.self)
                .filter("owner == %@", owner)
                .count,
            0
        )
        XCTAssertEqual(
            realm.objects(GroupPermissionSetStorageItem.self)
                .filter("owner == %@", owner)
                .count,
            0
        )
        XCTAssertEqual(
            realm.objects(ConversationArchiveCoverageStorageItem.self)
                .filter("owner == %@", owner)
                .count,
            0
        )
        XCTAssertEqual(
            requests.count,
            0,
            "A list-only group preview must not start group or archive IQ work."
        )
    }

    func testIncrementalSyncProjectsThreeHundredUnknownGroupsWithoutHydration() throws {
        let manager = makeManager()
        let conversations = (0..<300).map { index in
            groupListConversationXML(
                jid: "incremental-\(index)@groups.example.com",
                unread: index % 5,
                stamp: "1776840442469440"
            )
        }
        let push = try makeIQ("""
        <iq type='set' id='incremental-groups'>
          <synchronization xmlns='https://xabber.com/protocol/synchronization'
                           stamp='1776840442469440'>
            \(conversations.joined(separator: "\n"))
          </synchronization>
        </iq>
        """)

        XCTAssertTrue(manager.read(withIQ: push))

        let realm = try WRealm.safe()
        XCTAssertEqual(
            realm.objects(LastChatsStorageItem.self)
                .filter(
                    "owner == %@ AND conversationType_ == %@",
                    owner,
                    ClientSynchronizationManager.ConversationType.group.rawValue
                )
                .count,
            300
        )
        XCTAssertEqual(
            realm.objects(GroupSelfMembershipStorageItem.self)
                .filter("owner == %@", owner)
                .count,
            0
        )
        XCTAssertEqual(
            realm.objects(MessageStorageItem.self)
                .filter("owner == %@", owner)
                .count,
            0
        )
    }

    func testIncompleteSnapshotRestartRequestsFreshSnapshotWhenNoCompletedSnapshotExists() throws {
        prepareManagedAccount()
        let firstRequests = ClientSyncRequestRecorder()
        let firstManager = makeManager(recording: firstRequests)
        let firstRequest = try startTrackedSnapshot(with: firstManager, recording: firstRequests)

        XCTAssertTrue(firstManager.read(withIQ: try snapshotIQ(
            id: firstRequest.id,
            conversations: [
                conversationXML(jid: "restart-1@example.com", messageId: "m1", archiveId: "a1"),
                conversationXML(jid: "restart-2@example.com", messageId: "m2", archiveId: "a2")
            ],
            rsmFirst: "restart-cursor-1",
            rsmFirstIndex: 0,
            rsmLast: "restart-cursor-2",
            rsmCount: 4
        )))
        try waitUntil("incomplete first page applied") { try self.lastChatCount() == 2 }
        XCTAssertTrue(storedClientSyncValue("last_completed_snapshot_stamp")?.isEmpty ?? true)

        let relaunchedRequests = ClientSyncRequestRecorder()
        let relaunchedManager = makeManager(recording: relaunchedRequests)
        let relaunchedRequest = try startTrackedSnapshot(
            with: relaunchedManager,
            recording: relaunchedRequests
        )

        XCTAssertNil(relaunchedRequest.stamp)
        XCTAssertNil(relaunchedRequest.after)
    }

    func testTrackedSyncResultWithMalformedSnapshotQueryKeepsIncompleteMarkerAndAllowsSafeRetry() throws {
        prepareManagedAccount()
        let requests = ClientSyncRequestRecorder()
        let manager = makeManager(recording: requests)
        let request = try startTrackedSnapshot(with: manager, recording: requests)

        XCTAssertTrue(manager.read(withIQ: try makeIQ("""
        <iq type='result' id='\(request.id)'>
          <query xmlns='https://xabber.com/protocol/synchronization'>
            <set xmlns='http://jabber.org/protocol/rsm'>
              <count>302</count>
            </set>
          </query>
        </iq>
        """)))

        manager.waitForPendingSnapshotApplies()
        XCTAssertTrue(storedClientSyncBool("snapshot_bootstrap_in_progress"))
        XCTAssertTrue(manager.sync(XMPPStream()))
        XCTAssertEqual(requests.count, 2)
        XCTAssertNil(requests.last?.stamp)
        XCTAssertNil(requests.last?.after)
        XCTAssertTrue(storedClientSyncValue("last_completed_snapshot_stamp")?.isEmpty ?? true)
        XCTAssertTrue(storedClientSyncValue("last_recognized_event_stamp")?.isEmpty ?? true)
    }

    func testDuplicateConversationKeysAcrossPagesAreIdempotentAndPaginationContinues() throws {
        prepareManagedAccount()
        let requests = ClientSyncRequestRecorder()
        let manager = makeManager(recording: requests)
        let firstRequest = try startTrackedSnapshot(with: manager, recording: requests)

        XCTAssertTrue(manager.read(withIQ: try snapshotIQ(
            id: firstRequest.id,
            conversations: [
                conversationXML(jid: "duplicate@example.com", messageId: "dup-old", archiveId: "dup-a1"),
                conversationXML(jid: "unique-1@example.com", messageId: "u1", archiveId: "u-a1")
            ],
            rsmFirst: "duplicate-cursor-1",
            rsmFirstIndex: 0,
            rsmLast: "duplicate-cursor-2",
            rsmCount: 3
        )))
        try waitUntil("duplicate first page applied") { try self.lastChatCount() == 2 }

        let secondRequest = try waitForRequest(at: 1, in: requests)
        XCTAssertEqual(secondRequest.after, "duplicate-cursor-2")
        XCTAssertTrue(manager.read(withIQ: try snapshotIQ(
            id: secondRequest.id,
            conversations: [
                conversationXML(jid: "duplicate@example.com", messageId: "dup-new", archiveId: "dup-a2"),
                conversationXML(jid: "unique-2@example.com", messageId: "u2", archiveId: "u-a2")
            ],
            rsmFirst: "duplicate-cursor-3",
            rsmFirstIndex: 2,
            rsmLast: "duplicate-cursor-3",
            rsmCount: 3
        )))
        try waitUntil("duplicate final page applied") {
            try self.lastChatCount() == 3 &&
                self.storedClientSyncValue("last_completed_snapshot_stamp") == "1776840442469439"
        }
    }

    func testRepeatedContinuationCursorDoesNotMarkSnapshotComplete() throws {
        prepareManagedAccount()
        let requests = ClientSyncRequestRecorder()
        let manager = makeManager(recording: requests)
        let firstRequest = try startTrackedSnapshot(with: manager, recording: requests)

        XCTAssertTrue(manager.read(withIQ: try snapshotIQ(
            id: firstRequest.id,
            conversations: [
                conversationXML(jid: "stalled-1@example.com", messageId: "s1", archiveId: "s-a1")
            ],
            rsmFirst: "stalled-cursor-1",
            rsmFirstIndex: 0,
            rsmLast: "stalled-cursor-repeat",
            rsmCount: 3
        )))
        let secondRequest = try waitForRequest(at: 1, in: requests)
        XCTAssertEqual(secondRequest.after, "stalled-cursor-repeat")

        XCTAssertTrue(manager.read(withIQ: try snapshotIQ(
            id: secondRequest.id,
            conversations: [
                conversationXML(jid: "stalled-2@example.com", messageId: "s2", archiveId: "s-a2")
            ],
            rsmFirst: "stalled-cursor-2",
            rsmFirstIndex: 1,
            rsmLast: "stalled-cursor-repeat",
            rsmCount: 3
        )))
        try waitUntil("stalled page applied") { try self.lastChatCount() == 2 }
        _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.1))

        XCTAssertTrue(storedClientSyncValue("last_completed_snapshot_stamp")?.isEmpty ?? true)
        XCTAssertTrue(storedClientSyncValue("last_recognized_event_stamp")?.isEmpty ?? true)
        XCTAssertNotEqual(storedClientSyncValue("version"), "1776840442469439")
    }

    func testV3InviteShapedSnapshotPayloadCreatesNeitherInviteNorListRow() throws {
        prepareManagedAccount()
        let requests = ClientSyncRequestRecorder()
        let manager = makeManager(recording: requests)
        let firstRequest = try startTrackedSnapshot(with: manager, recording: requests)
        let groupchat = "stage@example.com"

        let inviteConversation = """
        <conversation jid='\(groupchat)' type='https://xabber.com/protocol/groups' stamp='1776840442469439' status='active'>
          <metadata node='https://xabber.com/protocol/synchronization'>
            <last-message>
              <message xmlns='jabber:client' type='chat' from='\(groupchat)/Group' to='\(owner)' id='sync-invite'>
                <body>You have been invited to the group chat.</body>
                <invite xmlns='https://xabber.com/protocol/groups' jid='\(groupchat)'/>
              </message>
            </last-message>
          </metadata>
        </conversation>
        """

        XCTAssertTrue(manager.read(withIQ: try snapshotIQ(
            id: firstRequest.id,
            conversations: [inviteConversation],
            rsmFirst: "invite-cursor",
            rsmFirstIndex: 0,
            rsmLast: "invite-cursor",
            rsmCount: 1
        )))

        manager.waitForPendingSnapshotApplies()
        XCTAssertNil(try GroupRepository(realm: WRealm.safe()).incomingInvite(
            owner: owner,
            groupJID: groupchat
        ))
        let realm = try WRealm.safe()
        XCTAssertNil(
            realm.object(
                ofType: LastChatsStorageItem.self,
                forPrimaryKey: LastChatsStorageItem.genPrimary(
                    jid: groupchat,
                    owner: owner,
                    conversationType: .group
                )
            )
        )
        XCTAssertEqual(
            storedClientSyncValue("last_completed_snapshot_stamp"),
            "1776840442469439",
            "Fail-closed invite handling must still complete the list-only page"
        )
    }

    func testCanonicalGroupSynchronizationSignalsUseOnlyListStatus() throws {
        let active = try makeElement("""
        <conversation jid='Stage@Groups.Example.com/Group'
                      type='https://xabber.com/protocol/groups'
                      status='active'/>
        """)
        let invite = try makeElement("""
        <conversation jid='stage@groups.example.com'
                      type='https://xabber.com/protocol/groups'
                      status='active'>
          <metadata node='https://xabber.com/protocol/synchronization'>
            <last-message>
              <message xmlns='jabber:client' type='chat' from='stage@groups.example.com/Group' to='\(owner)'>
                <body>You have been invited to the group chat.</body>
                <invite xmlns='https://xabber.com/protocol/groups'
                        jid='stage@groups.example.com'/>
              </message>
            </last-message>
          </metadata>
        </conversation>
        """)
        let deleted = try makeElement("""
        <conversation jid='stage@groups.example.com'
                      type='https://xabber.com/protocol/groups'
                      status='deleted'/>
        """)

        XCTAssertEqual(
            ClientSynchronizationManager.canonicalGroupSynchronizationSignal(from: active),
            .active(groupJID: "stage@groups.example.com")
        )
        XCTAssertEqual(
            ClientSynchronizationManager.canonicalGroupSynchronizationSignal(from: invite),
            .active(groupJID: "stage@groups.example.com")
        )
        XCTAssertEqual(
            ClientSynchronizationManager.canonicalGroupSynchronizationSignal(from: deleted),
            .deleted(groupJID: "stage@groups.example.com")
        )
    }

    func testGenericSynchronizationApplierCreatesListOnlyGroupProjectionWithoutMembership() throws {
        let realm = try WRealm.safe()
        let group = "stage@groups.example.com"
        let conversation = try makeElement("""
        <conversation jid='\(group)'
                      type='https://xabber.com/protocol/groups'
                      status='active'>
          <metadata node='https://xabber.com/protocol/synchronization'>
            <unread count='4'/>
          </metadata>
        </conversation>
        """)
        var genericCallbacks: [String] = []

        let result = try ClientSyncPageApplier.apply(
            owner: owner,
            realm: realm,
            conversations: [conversation],
            applyConversationState: { _, _ in
                genericCallbacks.append("metadata")
                let item = LastChatsStorageItem()
                item.owner = self.owner
                item.jid = group
                item.conversationType = .group
                item.setPrimary(withOwner: self.owner)
                realm.add(item, update: .modified)
                return true
            }
        )

        XCTAssertEqual(
            genericCallbacks,
            ["metadata"],
            "An unverified XEP-SYNC group is chat-list state only; it must not materialize timeline, marker, or presence work"
        )
        XCTAssertEqual(result.summary.createdChatCount, 1)
        XCTAssertEqual(result.summary.skippedConversationCount, 0)
        XCTAssertNotNil(
            realm.object(
                ofType: LastChatsStorageItem.self,
                forPrimaryKey: LastChatsStorageItem.genPrimary(
                    jid: group,
                    owner: owner,
                    conversationType: .group
                )
            )
        )
    }

    func testGenericSynchronizationApplierRemainsListOnlyAfterBothMembership() throws {
        let realm = try WRealm.safe()
        let group = "stage@groups.example.com"
        try GroupRepository(realm: realm).admitSnapshot(
            GroupSnapshot(jid: group),
            membership: .both,
            memberID: "member-self",
            owner: owner,
            groupJID: group,
            members: [
                GroupMember(
                    id: "member-self",
                    jid: owner,
                    role: .member
                )
            ]
        )
        let conversation = try makeElement("""
        <conversation jid='\(group)'
                      type='https://xabber.com/protocol/groups'
                      status='active'/>
        """)
        var genericCallbacks: [String] = []

        _ = try ClientSyncPageApplier.apply(
            owner: owner,
            realm: realm,
            conversations: [conversation],
            applyConversationState: { _, _ in
                genericCallbacks.append("metadata")
                return true
            }
        )

        XCTAssertEqual(genericCallbacks, ["metadata"])
    }
}

final class ClientSynchronizationArchiveIsolationContractTests: XCTestCase {
    func testClientSyncPageApplierExposesNoTimelineRosterMarkerOrPresenceCallbacks() throws {
        let source = try productionSource(
            "xmpp/XEP-0CCC/ClientSynchronizationManager.swift"
        )
        let applier = try sourceSection(
            source,
            from: "struct ClientSyncPageApplier {",
            to: "class ClientSynchronizationManager:"
        )
        let applyPath = try sourceSection(
            source,
            from: "private func applySyncPayload(",
            to: "private func beginApplyingPage("
        )
        let forbiddenApplierTokens = [
            "MessageManager.MessageQueueItem",
            "queueItems",
            "readConversation:",
            "readInvites:",
            "readMarkers:",
            "readPresence:",
        ]
        let forbiddenApplyPathTokens = [
            "processQueueItems(",
            "readConversation(",
            "readMessageMarkers(",
            "readPresence(",
        ]

        XCTAssertEqual(forbiddenApplierTokens.filter(applier.contains), [])
        XCTAssertEqual(forbiddenApplyPathTokens.filter(applyPath.contains), [])
    }

    func testXEPSYNCContainsNoTimelineArchiveRequestOrRepairOrchestration() throws {
        let source = try productionSource(
            "xmpp/XEP-0CCC/ClientSynchronizationManager.swift"
        )
        let forbiddenTokens = [
            "requestArchive(",
            "requestCanonicalGroupHistory(",
            "requestInitialMAM(",
            "SnapshotRepairTarget",
            "snapshotRepair",
            "idleBackfill",
            "archiveXEPSYNCSnapshotDidComplete("
        ]

        let violations = forbiddenTokens.filter(source.contains)

        XCTAssertEqual(
            violations,
            [],
            "Initial/full XEP-SYNC may update chat-list metadata, but must not request or invalidate timeline archive windows"
        )
    }

    func testAccountArchiveEngineConnectionIsIndependentFromXEPSYNCCompletion() throws {
        let source = try productionSource("models/account/Account.swift")

        XCTAssertFalse(
            source.contains("waitsForXEPSYNC"),
            "Opening a chat must not wait for XEP-SYNC"
        )
        XCTAssertFalse(
            source.contains("func archiveXEPSYNCSnapshotDidComplete("),
            "XEP-SYNC completion must not replace archive-engine connection freshness"
        )

        let syncSource = try productionSource(
            "xmpp/XEP-0CCC/ClientSynchronizationManager.swift"
        )
        XCTAssertFalse(
            syncSource.contains("archiveEngine"),
            "Client synchronization must not call or mutate the timeline archive engine"
        )
    }

    func testCanonicalGroupSynchronizationIsListOnlyAndStartsNoGroupIQRecovery() throws {
        let syncSource = try productionSource(
            "xmpp/XEP-0CCC/ClientSynchronizationManager.swift"
        )
        XCTAssertFalse(
            syncSource.contains("recoverCanonicalGroupMembershipFromSynchronization("),
            "An active XEP-SYNC group row must update the chat list without starting group details, members, or permissions IQs"
        )

        let integrationSource = try productionSource(
            "models/account/delegates/AccountGroupchatIntegration.swift"
        )
        XCTAssertFalse(
            integrationSource.contains("func recoverCanonicalGroupMembershipFromSynchronization("),
            "The eager per-sync-row recovery entry point must be deleted instead of retained as an unused legacy path"
        )
    }

    func testAuthenticationAndResumeDoNotFanOutCanonicalGroupMetadataIQs() throws {
        let source = try productionSource(
            "models/account/delegates/AccountGroupchatIntegration.swift"
        )
        let resumeBody = try sourceSection(
            source,
            from: "func recoverCanonicalGroupRuntimeAfterStreamManagementResume()",
            to: "func recoverCanonicalGroupRuntimeAfterFullAuthentication()"
        )
        let fullAuthenticationBody = try sourceSection(
            source,
            from: "func recoverCanonicalGroupRuntimeAfterFullAuthentication()",
            to: "func reconcileCanonicalGroupDeletionFromSynchronization("
        )
        let forbiddenFanOutTokens = [
            ".activeGroups(",
            "groupMembershipDidActivate("
        ]

        XCTAssertEqual(
            forbiddenFanOutTokens.filter(resumeBody.contains),
            [],
            "Stream resume may rebind the typed transport, but it must not enumerate and hydrate every group"
        )
        XCTAssertEqual(
            forbiddenFanOutTokens.filter(fullAuthenticationBody.contains),
            [],
            "Full authentication may prepare the typed transport, but it must not enumerate and hydrate every group"
        )
    }

    func testCanonicalGroupLifecycleContainsNoEagerHistoryPathOutsideArchiveEngine() throws {
        let integrationSource = try productionSource(
            "models/account/delegates/AccountGroupchatIntegration.swift"
        )
        let managerSource = try productionSource(
            "xmpp/messages/message_archive/MessageArchiveManager.swift"
        )

        XCTAssertFalse(
            integrationSource.contains("requestCanonicalGroupHistory("),
            "Membership activation must update group state only; opening the group submits its visible window through AccountArchiveEngine"
        )
        XCTAssertFalse(
            managerSource.contains("func requestCanonicalGroupHistory("),
            "The eager canonical-group bootstrap entry point must be deleted rather than retained as an unused legacy route"
        )
    }

    func testSyncPageApplicationDoesNotLaunchAuxiliaryArchiveWork() throws {
        let source = try productionSource(
            "xmpp/XEP-0CCC/ClientSynchronizationManager.swift"
        )
        let applier = try sourceSection(
            source,
            from: "struct ClientSyncPageApplier {",
            to: "class ClientSynchronizationManager:"
        )
        let applyPath = try sourceSection(
            source,
            from: "private func applySyncPayload(",
            to: "private func beginApplyingPage("
        )
        // Account startup may release background work once the complete
        // snapshot commits. Applying an individual sync page remains list-only.
        let archiveLaunches = [
            "scheduleInviteRecovery(",
            "requestArchive(",
            ".notifications.update(",
            ".favorites.update("
        ]

        XCTAssertEqual(archiveLaunches.filter(applier.contains), [])
        XCTAssertEqual(archiveLaunches.filter(applyPath.contains), [])
    }

    func testAuxiliaryArchiveRefreshesUseBackgroundMAMPriority() throws {
        let notificationsSource = try productionSource(
            "xmpp/notifications/XMPPNotificationsManager.swift"
        )
        let notificationUpdate = try sourceSection(
            notificationsSource,
            from: "public func update(_ stream: XMPPStream)",
            to: "private final func performLatestSync("
        )
        XCTAssertTrue(notificationUpdate.contains("priority: .background"))
        XCTAssertFalse(notificationUpdate.contains("priority: .foreground"))

        let favoritesSource = try productionSource(
            "xmpp/favorites/XMPPFavoritesManager.swift"
        )
        let favoritesUpdate = try sourceSection(
            favoritesSource,
            from: "func updateArchive(_ stream: XMPPStream)",
            to: "static func remove(for owner: String"
        )
        XCTAssertTrue(favoritesUpdate.contains("priority: .background"))
    }

    private var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func productionSource(_ relativePath: String) throws -> String {
        try String(
            contentsOf: repositoryRoot
                .appendingPathComponent("xabber", isDirectory: true)
                .appendingPathComponent(relativePath),
            encoding: .utf8
        )
    }

    private func sourceSection(
        _ source: String,
        from startToken: String,
        to endToken: String
    ) throws -> String {
        let start = try XCTUnwrap(source.range(of: startToken))
        let end = try XCTUnwrap(
            source.range(
                of: endToken,
                range: start.upperBound..<source.endIndex
            )
        )
        return String(source[start.lowerBound..<end.lowerBound])
    }
}
