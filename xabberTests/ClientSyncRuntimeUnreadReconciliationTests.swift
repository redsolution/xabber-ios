import XCTest
import RealmSwift
import XMPPFramework
@testable import xabber

/// Exercises the actual XEP-SYNC persistence path rather than a counter helper.
final class ClientSyncRuntimeUnreadReconciliationTests: XCTestCase {
    private var previousConfiguration: Realm.Configuration!
    private var realm: Realm!
    private var manager: ClientSynchronizationManager!
    private var owner = ""
    private let jid = "peer@example.test"
    private let stamp = "1700000000000200"

    override func setUpWithError() throws {
        previousConfiguration = Realm.Configuration.defaultConfiguration
        owner = "sync-unread-\(UUID().uuidString.lowercased())@example.test"
        Realm.Configuration.defaultConfiguration = Realm.Configuration(inMemoryIdentifier: owner)
        realm = try WRealm.safe()
        ClientSynchronizationManager.remove(for: owner, commitTransaction: false)
        AccountManager.shared.users.removeAll()
        AccountManager.shared.activeUsers.accept([])
        AccountManager.shared.connectingUsers.accept([])
        AccountManager.shared.authenticatedUsers.accept([])
        let accountStorage = AccountStorageItem()
        accountStorage.jid = owner
        accountStorage.username = "sync-unread"
        accountStorage.enabled = true
        try realm.write { realm.add(accountStorage, update: .modified) }
        let account = Account(jid: owner, queue: DispatchQueue(label: owner))
        account.blocked.lastUpdate = Date()
        AccountManager.shared.users.append(account)
        manager = ClientSynchronizationManager(withOwner: owner)
        manager.isAvailable = true
    }

    override func tearDownWithError() throws {
        manager?.waitForPendingSnapshotApplies()
        manager?.beforeApplyingSyncPayload = nil
        manager?.syncRequestObserver = nil
        manager?.reset()
        manager = nil
        ClientSynchronizationManager.remove(for: owner, commitTransaction: false)
        AccountManager.shared.users.removeAll()
        AccountManager.shared.activeUsers.accept([])
        AccountManager.shared.connectingUsers.accept([])
        AccountManager.shared.authenticatedUsers.accept([])
        realm = nil
        Realm.Configuration.defaultConfiguration = previousConfiguration
        previousConfiguration = nil
    }

    func testSnapshotWithUnresolvedMembershipDoesNotEraseRuntimeContribution() throws {
        let (chat, message) = try seed(owner: owner, jid: jid, primary: "runtime-unknown", archiveID: "live-id")
        XCTAssertTrue(manager.readPush(try push(jid: jid, unread: 2, lastArchiveID: "not-materialized")))
        realm.refresh()

        XCTAssertEqual(message.unreadCounterBucket, .unresolvedSnapshotOverlap,
                       "Keep the row evidence separate when snapshot membership is unknown")
        XCTAssertTrue(message.liveUnreadMembershipUnknown)
        XCTAssertEqual(chat.runtimeUnreadCount, 0)
        XCTAssertEqual(chat.syncUnreadCount, 2)
        XCTAssertEqual(chat.unread, 2, "Only the authoritative aggregate is presented; its coverage of this row remains unknown")
        XCTAssertFalse(message.isRead)
    }

    func testMatchingRawSnapshotIDWithoutIssuerProofDoesNotConsumeContribution() throws {
        let (chat, message) = try seed(owner: owner, jid: jid, primary: "runtime-unverified", archiveID: "same-raw-id")
        XCTAssertTrue(manager.readPush(try push(jid: jid, unread: 1, lastArchiveID: "same-raw-id")))
        realm.refresh()

        XCTAssertEqual(chat.syncSnapshotLastArchiveId, "same-raw-id")
        XCTAssertEqual(chat.syncUnreadCount, 1)
        XCTAssertEqual(chat.runtimeUnreadCount, 0)
        XCTAssertEqual(message.unreadCounterBucket, .unresolvedSnapshotOverlap,
                       "Matching unvalidated raw IDs do not establish snapshot membership")
        XCTAssertTrue(message.liveUnreadMembershipUnknown)
        XCTAssertFalse(message.isRead)
    }

    func testLegacyRuntimeRowIsRetainedWithoutInventingLiveProvenance() throws {
        let (chat, message) = try seed(owner: owner, jid: jid, primary: "legacy-runtime", archiveID: "legacy-id")
        try realm.write { message.liveUnreadIngressKind_ = "" }
        XCTAssertTrue(manager.readPush(try push(jid: jid, unread: 1, lastArchiveID: "legacy-id")))
        realm.refresh()
        XCTAssertEqual(message.unreadCounterBucket, .unresolvedSnapshotOverlap)
        XCTAssertFalse(message.liveUnreadMembershipUnknown, "Legacy rows must not gain unproven live provenance")
        XCTAssertEqual(chat.runtimeUnreadCount, 0)
        XCTAssertEqual(chat.unread, 1)
        XCTAssertFalse(message.isRead)
    }

    func testSnapshotDoesNotChangeContributionsInAnotherConversationOrAccount() throws {
        let (_, otherConversation) = try seed(owner: owner, jid: "other@example.test", primary: "other-conversation", archiveID: "other-id")
        let otherOwner = "other-owner@example.test"
        let (otherChat, otherAccountMessage) = try seed(owner: otherOwner, jid: jid, primary: "other-owner", archiveID: "other-account-id")
        _ = try seed(owner: owner, jid: jid, primary: "target", archiveID: "target-id")
        XCTAssertTrue(manager.readPush(try push(jid: jid, unread: 1, lastArchiveID: "target-id")))
        realm.refresh()

        XCTAssertEqual(otherConversation.unreadCounterBucket, .runtime)
        XCTAssertEqual(otherAccountMessage.unreadCounterBucket, .runtime)
        XCTAssertEqual(otherChat.runtimeUnreadCount, 1)
        let otherChatSameAccount = try XCTUnwrap(realm.object(ofType: LastChatsStorageItem.self,
            forPrimaryKey: LastChatsStorageItem.genPrimary(jid: "other@example.test", owner: owner, conversationType: .regular)))
        XCTAssertEqual(otherChatSameAccount.runtimeUnreadCount, 1)
    }

    func testStaleSyncGenerationCannotChangeUnreadContributions() throws {
        let (chat, message) = try seed(owner: owner, jid: jid, primary: "stale-runtime", archiveID: "stale-id")
        var requestID: String?
        manager.syncRequestObserver = { requestID = $0.id }
        let entered = expectation(description: "snapshot waits before applying")
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        manager.beforeApplyingSyncPayload = { entered.fulfill(); _ = release.wait(timeout: .now() + 5) }
        XCTAssertTrue(manager.sync(XMPPStream()))
        XCTAssertTrue(manager.readSnapshot(try page(id: XCTUnwrap(requestID), jid: jid, unread: 1, lastArchiveID: "stale-id")))
        wait(for: [entered], timeout: 3)
        manager.reset()
        release.signal()
        manager.waitForPendingSnapshotApplies()
        realm.refresh()

        XCTAssertEqual(chat.runtimeUnreadCount, 1)
        XCTAssertEqual(message.unreadCounterBucket, .runtime)
        XCTAssertFalse(message.isRead)
    }

    private func seed(owner: String, jid: String, primary: String, archiveID: String) throws -> (LastChatsStorageItem, MessageStorageItem) {
        let chat = LastChatsStorageItem()
        chat.jid = jid
        chat.conversationType = .regular
        chat.setPrimary(withOwner: owner)
        chat.runtimeUnreadCount = 1
        chat.unread = 1
        let message = MessageStorageItem()
        message.primary = primary
        message.owner = owner
        message.opponent = jid
        message.conversationType = .regular
        message.messageId = primary
        message.archivedId = archiveID
        message.mamArchiveId = archiveID
        message.date = Date(timeIntervalSince1970: 100)
        message.sentDate = message.date
        message.outgoing = false
        message.isRead = false
        message.liveUnreadIngressKind_ = "direct"
        message.unreadCounterBucket = .runtime
        try realm.write {
            realm.add(message, update: .modified)
            realm.add(chat, update: .modified)
        }
        return (chat, message)
    }

    private func conversation(jid: String, unread: Int, lastArchiveID: String) -> String {
        """
        <conversation jid='\(jid)' type='\(ClientSynchronizationManager.ConversationType.regular.rawValue)' stamp='\(stamp)' status='active'>
          <metadata node='https://xabber.com/protocol/synchronization'>
            <unread count='\(unread)'/>
            <last-message><message xmlns='jabber:client' from='\(jid)' to='\(owner)' id='snapshot-message'>
              <stanza-id xmlns='urn:xmpp:sid:0' by='\(owner)' id='\(lastArchiveID)'/>
              <body>snapshot</body>
            </message></last-message>
          </metadata>
        </conversation>
        """
    }

    private func push(jid: String, unread: Int, lastArchiveID: String) throws -> XMPPIQ {
        try iq("<iq type='set'><synchronization xmlns='https://xabber.com/protocol/synchronization' stamp='\(stamp)'>\(conversation(jid: jid, unread: unread, lastArchiveID: lastArchiveID))</synchronization></iq>")
    }

    private func page(id: String, jid: String, unread: Int, lastArchiveID: String) throws -> XMPPIQ {
        try iq("<iq type='result' id='\(id)'><query xmlns='https://xabber.com/protocol/synchronization' stamp='\(stamp)'>\(conversation(jid: jid, unread: unread, lastArchiveID: lastArchiveID))<set xmlns='http://jabber.org/protocol/rsm'><first index='0'>first</first><last>last</last><count>1</count></set></query></iq>")
    }

    private func iq(_ xml: String) throws -> XMPPIQ {
        let document = try DDXMLDocument(xmlString: xml, options: 0)
        return XMPPIQ(from: try XCTUnwrap(document.rootElement()))
    }
}
