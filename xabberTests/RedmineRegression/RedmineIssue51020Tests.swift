import XCTest
import RealmSwift
import XMPPFramework
@testable import xabber

final class RedmineIssue51020Tests: XCTestCase {
    private var previousRealm: Realm.Configuration!
    private var previousLockedType = ""
    private var previousUsers: [Account] = []
    private var previousActive: Set<String> = []
    private var previousConnecting: Set<String> = []
    private var previousAuthenticated: Set<String> = []
    private var realm: Realm!
    private var owner = ""
    private let peer = "juliet@example.org"
    private var manager: ClientSynchronizationManager!

    override func setUpWithError() throws {
        try super.setUpWithError()
        previousRealm = Realm.Configuration.defaultConfiguration
        previousLockedType = CommonConfigManager.shared.config.locked_conversation_type
        previousUsers = AccountManager.shared.users
        previousActive = AccountManager.shared.activeUsers.value
        previousConnecting = AccountManager.shared.connectingUsers.value
        previousAuthenticated = AccountManager.shared.authenticatedUsers.value
        owner = "redmine-51020-\(UUID().uuidString.lowercased())@example.org"
        CommonConfigManager.shared.config.locked_conversation_type = ""
        Realm.Configuration.defaultConfiguration = Realm.Configuration(inMemoryIdentifier: "RedmineIssue51020-\(UUID())")
        realm = try WRealm.safe()
        AccountManager.shared.users = []
        AccountManager.shared.activeUsers.accept([])
        AccountManager.shared.connectingUsers.accept([])
        AccountManager.shared.authenticatedUsers.accept([])
        try realm.write {
            let item = AccountStorageItem()
            item.jid = owner
            item.username = "redmine-51020"
            item.enabled = true
            realm.add(item, update: .modified)
        }
        AccountManager.shared.add(withJid: owner, autoConnect: false)
        manager = ClientSynchronizationManager(withOwner: owner)
    }

    override func tearDownWithError() throws {
        manager?.beforeApplyingSyncPayload = nil
        manager?.beforeCommittingSyncPage = nil
        manager?.waitForPendingSnapshotApplies()
        manager?.reset()
        ClientSynchronizationManager.remove(for: owner, commitTransaction: false)
        AccountManager.shared.users = previousUsers
        AccountManager.shared.activeUsers.accept(previousActive)
        AccountManager.shared.connectingUsers.accept(previousConnecting)
        AccountManager.shared.authenticatedUsers.accept(previousAuthenticated)
        manager = nil
        realm = nil
        Realm.Configuration.defaultConfiguration = previousRealm
        CommonConfigManager.shared.config.locked_conversation_type = previousLockedType
        try super.tearDownWithError()
    }

    // Regression coverage for https://redmine.redsolution.ru/issues/51020.
    // These are XMPP synchronization IQs, not APNs notifications.
    func testRedmineIssue51020_syncRecoveryAfterDisconnectedStream() throws {
        let account = try XCTUnwrap(AccountManager.shared.find(for: owner))
        let first = try syncPush(index: 1)
        let second = try syncPush(index: 2)
        let gate = AccountStreamLifecycleGate()
        guard case .start(let initialAttempt) = gate.beginConnect(trigger: .initialLoad) else {
            return XCTFail("Expected the initial connection attempt")
        }
        moveConnectionToOnline(gate)

        XCTAssertTrue(manager.read(withIQ: first))
        XCTAssertTrue(manager.read(withIQ: first))
        try assertConversation(index: 1)

        let recovery = AccountStreamConnectPreflight.decide(
            gate: gate, trigger: .restore, forceReset: false,
            frameworkActivePhase: nil, streamIsDisconnected: true
        )
        guard case .start(let recoveryAttempt, let stalePhase) = recovery else {
            return XCTFail("A disconnected stream must permit a new connection attempt")
        }
        XCTAssertEqual(stalePhase, .online)
        XCTAssertNotEqual(initialAttempt, recoveryAttempt)
        XCTAssertEqual(
            AccountStreamConnectPreflight.decide(
                gate: gate, trigger: .restore, forceReset: false,
                frameworkActivePhase: nil, streamIsDisconnected: false
            ),
            .skip(phase: .connecting, activeAttemptID: recoveryAttempt, reason: .gateActive)
        )
        XCTAssertTrue(AccountManager.shared.find(for: owner) === account)
        XCTAssertNotNil(realm.object(ofType: AccountStorageItem.self, forPrimaryKey: owner))

        moveConnectionToOnline(gate)
        XCTAssertTrue(manager.read(withIQ: second))
        XCTAssertTrue(manager.read(withIQ: second))

        XCTAssertEqual(gate.snapshot().phase, .online)
        XCTAssertTrue(AccountManager.shared.find(for: owner) === account)
        XCTAssertNotNil(realm.object(ofType: AccountStorageItem.self, forPrimaryKey: owner))
        try assertConversation(index: 2)
    }

    func testFailedSyncApplyDoesNotAdvanceCursorAndCanBeRetried() throws {
        XCTAssertTrue(manager.read(withIQ: try syncPush(index: 1)))
        try assertConversation(index: 1)
        let second = try syncPush(index: 2)
        manager.beforeApplyingSyncPayload = {
            throw NSError(domain: "RedmineIssue51020", code: 1)
        }

        XCTAssertTrue(manager.read(withIQ: second))
        try assertConversation(index: 1)

        manager.beforeApplyingSyncPayload = nil
        XCTAssertTrue(manager.read(withIQ: second))
        XCTAssertTrue(manager.read(withIQ: second))
        try assertConversation(index: 2)
    }

    func testInterruptedSyncCommitRollsBackAndCanBeRetried() throws {
        XCTAssertTrue(manager.read(withIQ: try syncPush(index: 1)))
        try assertConversation(index: 1)
        let second = try syncPush(index: 2)
        manager.beforeCommittingSyncPage = { [weak manager] in manager?.reset() }

        XCTAssertTrue(manager.read(withIQ: second))
        manager.beforeCommittingSyncPage = nil
        try assertConversation(index: 1)

        XCTAssertTrue(manager.read(withIQ: second))
        try assertConversation(index: 2)
    }

    private func assertConversation(index: Int, file: StaticString = #filePath, line: UInt = #line) throws {
        let primary = LastChatsStorageItem.genPrimary(jid: peer, owner: owner, conversationType: .regular)
        let chat = try XCTUnwrap(realm.object(ofType: LastChatsStorageItem.self, forPrimaryKey: primary), file: file, line: line)
        XCTAssertEqual(chat.unread, index, file: file, line: line)
        XCTAssertEqual(chat.syncUnreadCount, index, file: file, line: line)
        XCTAssertEqual(chat.syncUnreadAfterId, "1711283295000001", file: file, line: line)
        XCTAssertEqual(chat.lastMessageId, "sync-51020-message-\(index)", file: file, line: line)
        XCTAssertEqual(
            SettingManager.shared.getKey(for: owner, scope: .clientSynchronization, key: "last_recognized_event_stamp"),
            "171128329600000\(index)", file: file, line: line
        )
        XCTAssertEqual(realm.objects(LastChatsStorageItem.self).filter("owner == %@ AND jid == %@", owner, peer).count, 1, file: file, line: line)
        let preview = LastChatListSyncPreviewStore.shared.projection(
            owner: owner, conversationPrimary: primary, expectedLastMessageID: chat.lastMessageId
        )
        XCTAssertEqual(preview?.text, "sync-51020-message-\(index)", file: file, line: line)
        XCTAssertEqual(LastChatListSyncPreviewStore.shared.projectionCount(for: owner), 1, file: file, line: line)
    }

    private func syncPush(index: Int) throws -> XMPPIQ {
        let document = try DDXMLDocument(xmlString: """
        <iq type='set' id='push-51020-\(index)' from='\(owner)' to='\(owner)'>
          <query xmlns='https://xabber.com/protocol/synchronization' stamp='171128329600000\(index)'>
            <conversation jid='\(peer)' type='urn:xabber:chat' stamp='171128329600000\(index)' status='active'>
              <metadata node='https://xabber.com/protocol/synchronization'>
                <unread count='\(index)' after='1711283295000001'/>
                <last-message>
                  <message xmlns='jabber:client' from='\(peer)' to='\(owner)' id='sync-51020-message-\(index)'>
                    <body>sync-51020-message-\(index)</body>
                    <time xmlns='https://xabber.com/protocol/delivery' stamp='2026-03-24T12:3\(index):00Z'/>
                  </message>
                </last-message>
              </metadata>
            </conversation>
          </query>
        </iq>
        """, options: 0)
        return XMPPIQ(from: try XCTUnwrap(document.rootElement()))
    }

    private func moveConnectionToOnline(_ gate: AccountStreamLifecycleGate) {
        gate.markAuthenticating()
        gate.markBinding()
        gate.markPostAuthSetup()
        gate.markOnline()
    }
}
