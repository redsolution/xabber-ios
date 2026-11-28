import XCTest
import RealmSwift
import XMPPFramework
@testable import xabber

final class NormalDisplayedReadRaceTests: XCTestCase {
    private var previousConfiguration: Realm.Configuration!
    private let owner = "range-race@example.test"
    private let jid = "peer@example.test"

    override func setUp() {
        super.setUp()
        previousConfiguration = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = Realm.Configuration(
            inMemoryIdentifier: "NormalDisplayedReadRace-\(UUID().uuidString)"
        )
        AccountManager.shared.users.removeAll()
        AccountManager.shared.activeUsers.accept([])
        AccountManager.shared.connectingUsers.accept([])
        AccountManager.shared.authenticatedUsers.accept([])
    }

    override func tearDown() {
        AccountManager.shared.users.removeAll()
        AccountManager.shared.activeUsers.accept([])
        AccountManager.shared.connectingUsers.accept([])
        AccountManager.shared.authenticatedUsers.accept([])
        Realm.Configuration.defaultConfiguration = previousConfiguration
        previousConfiguration = nil
        super.tearDown()
    }

    func testUnresolvedIngressBeforeDurableReadCannotClearCounterOrSendDisplayed() throws {
        try exerciseIngressRace(phase: .attempted)
    }

    func testUnresolvedIngressAfterReadCommitStillBlocksDelayedMarker() throws {
        try exerciseIngressRace(phase: .committed)
    }

    func testUnverifiedOriginalStanzaDoesNotCreateNormalDurableIntent() throws {
        try exerciseIngressRace(phase: .committed, validIdentity: false)
    }

    private func exerciseIngressRace(phase: MessageManager.ReadMessageDurableMutationPhase,
        validIdentity: Bool = true) throws {
        let realm = try WRealm.safe()
        let chat = LastChatsStorageItem()
        chat.jid = jid
        chat.conversationType = .regular
        chat.setPrimary(withOwner: owner)
        chat.syncUnreadCount = 1
        chat.unread = 1
        let target = MessageStorageItem()
        target.primary = "race-target"
        target.owner = owner
        target.opponent = jid
        target.conversationType = .regular
        target.messageId = "race-target-id"
        target.archivedId = "target-archive"
        target.mamArchiveId = "target-mam"
        target.date = Date(timeIntervalSince1970: 200)
        target.sentDate = target.date
        target.outgoing = false
        target.isRead = false
        let stanza = MessageStanzaStorageItem()
        let rootID = validIdentity ? "race-target-id" : "different-root-id"
        stanza.set(target.messageId, for: owner,
            with: "<message from='\(jid)/phone' to='\(owner)' id='\(rootID)' type='chat'><body>x</body></message>",
            at: target.date, primary: target.primary)
        try realm.write { realm.add([chat, target, stanza] as [Object]) }

        let queue = DispatchQueue(label: "normal-read-race-account")
        let account = Account(jid: owner, queue: queue)
        let wire = NormalReadRaceStream()
        account.xmppStream = wire
        account.chatMarkers = ChatMarkersManager(withOwner: owner, withoutAfterburnTimer: true)
        AccountManager.shared.users.append(account)
        defer { account.messages.updateSendingMessagesTimer?.invalidate() }
        let config = Realm.Configuration.defaultConfiguration
        var insertionError: Error?
        var inserted = false
        account.messages.readMessageDurableMutationObserverForTests = { event in
            guard event.primary == target.primary, event.phase == phase, !inserted else { return }
            inserted = true
            DispatchQueue.global(qos: .userInitiated).sync {
                do {
                    let writer = try Realm(configuration: config)
                    let unseen = MessageStorageItem()
                    unseen.primary = "unseen-unknown"
                    unseen.owner = self.owner
                    unseen.opponent = self.jid
                    unseen.conversationType = .regular
                    unseen.messageId = "unseen-unknown-id"
                    unseen.date = Date(timeIntervalSince1970: 100)
                    unseen.sentDate = unseen.date
                    unseen.outgoing = false
                    unseen.isRead = false
                    unseen.liveUnreadIngressKind_ = "direct"
                    unseen.liveUnreadMembershipUnknown = true
                    try writer.write { writer.add(unseen) }
                } catch { insertionError = error }
            }
        }
        account.messages.readMessage(target.primary, last: false)
        queue.sync {}
        realm.refresh()
        XCTAssertTrue(inserted)
        XCTAssertNil(insertionError)
        if phase == .attempted {
            XCTAssertFalse(target.isRead)
            XCTAssertEqual(chat.syncUnreadCount, 1)
            XCTAssertEqual(chat.unread, 1)
            XCTAssertTrue(target.normalDisplayedStanzaID.isEmpty)
        } else {
            XCTAssertTrue(target.isRead, "A row committed before ingress stays read")
            XCTAssertEqual(target.normalDisplayedStanzaID.isEmpty, !validIdentity,
                "A durable retry needs an exactly matched original stanza")
            XCTAssertFalse(target.pendingDeferredDisplayed,
                "An ordinary range read must not manufacture exact-visible evidence")
        }
        let unseen = try XCTUnwrap(realm.object(ofType: MessageStorageItem.self, forPrimaryKey: "unseen-unknown"))
        XCTAssertFalse(unseen.isRead)
        XCTAssertTrue(wire.displayedIDs.isEmpty)
        if phase == .committed && validIdentity {
            try realm.write { unseen.liveUnreadMembershipUnknown = false }
            account.sendReadiness.markStreamManagementEnabled()
            DeferredDisplayedMarkerCoordinator.shared.kickPending(owner: owner)
            queue.sync {}
            XCTAssertEqual(wire.displayedIDs, ["race-target-id"],
                "The ordinary receipt must resume once the scoped gate clears")
        }
    }
    func testMissingLastRowCannotClearOrSendWhileUnresolvedRowExists() throws {
        let realm = try WRealm.safe()
        let chat = LastChatsStorageItem()
        chat.jid = jid
        chat.conversationType = .regular
        chat.setPrimary(withOwner: owner)
        chat.syncUnreadCount = 1
        chat.unread = 1
        chat.lastMessageId = "missing-last"
        let unseen = MessageStorageItem()
        unseen.primary = "fallback-unseen"
        unseen.owner = owner
        unseen.opponent = jid
        unseen.conversationType = .regular
        unseen.messageId = "fallback-unseen-id"
        unseen.outgoing = false
        unseen.isRead = false
        unseen.liveUnreadIngressKind_ = "direct"
        unseen.liveUnreadMembershipUnknown = true
        try realm.write { realm.add(chat); realm.add(unseen) }
        let queue = DispatchQueue(label: "normal-read-fallback")
        let account = Account(jid: owner, queue: queue)
        let wire = NormalReadRaceStream()
        account.xmppStream = wire
        account.chatMarkers = ChatMarkersManager(withOwner: owner, withoutAfterburnTimer: true)
        AccountManager.shared.users.append(account)
        defer { account.messages.updateSendingMessagesTimer?.invalidate() }

        account.messages.readLastMessage(MessageManager.LastChatReadTarget(jid: jid, conversationType: .regular,
            lastMessagePrimary: nil, lastMessageId: "missing-last"))
        queue.sync {}
        realm.refresh()
        XCTAssertFalse(unseen.isRead)
        XCTAssertEqual(chat.syncUnreadCount, 1)
        XCTAssertEqual(chat.unread, 1)
        XCTAssertTrue(wire.displayedIDs.isEmpty)
    }

}

private final class NormalReadRaceStream: XMPPStream {
    private let lock = NSLock()
    private var stored: [String] = []
    override var isAuthenticated: Bool { true }
    override var isConnected: Bool { true }
    override func send(_ element: DDXMLElement) {
        guard let marker = element.element(forName: "displayed", xmlns: "urn:xmpp:chat-markers:0"),
              let id = marker.attributeStringValue(forName: "id") else { return }
        lock.lock(); stored.append(id); lock.unlock()
    }
    var displayedIDs: [String] {
        lock.lock(); defer { lock.unlock() }; return stored
    }
}
