import XCTest
import UIKit
import RealmSwift
import XMPPFramework
@testable import xabber

@MainActor
final class RedmineIssue56627Tests: XCTestCase {
    private var previousConfiguration: Realm.Configuration!
    private var previousConnecting: Set<String>!
    private var previousChatStates: Set<CommonChatStatesManager.ChatStateMetadata>!
    private var previousLockedType = ""
    private var previousAutoDelete = 0
    private var realm: Realm!
    private var controllers: [LastChatsViewController] = []
    private var owner = ""
    private let peer = "peer@example.test"

    override func setUpWithError() throws {
        try super.setUpWithError()
        previousConfiguration = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = Realm.Configuration(inMemoryIdentifier: "Redmine56627-\(UUID())")
        previousConnecting = AccountManager.shared.connectingUsers.value
        AccountManager.shared.connectingUsers.accept([])
        previousChatStates = CommonChatStatesManager.shared.observed.value
        CommonChatStatesManager.shared.observed.accept([])
        previousLockedType = CommonConfigManager.shared.config.locked_conversation_type
        previousAutoDelete = CommonConfigManager.shared.config.auto_delete_messages_interval
        CommonConfigManager.shared.config.locked_conversation_type = ""
        CommonConfigManager.shared.config.auto_delete_messages_interval = 0
        ChatUIResponsivenessGate.shared.resetForTesting()
        realm = try WRealm.safe()
        owner = "owner-\(UUID().uuidString.lowercased())@example.test"
        try addAccount(owner)
    }

    override func tearDownWithError() throws {
        controllers.forEach { $0.unsubscribe() }
        controllers.removeAll()
        LastChatListSyncPreviewStore.shared.removeAll(for: owner)
        CommonChatStatesManager.shared.observed.accept(previousChatStates)
        AccountManager.shared.connectingUsers.accept(previousConnecting)
        CommonConfigManager.shared.config.locked_conversation_type = previousLockedType
        CommonConfigManager.shared.config.auto_delete_messages_interval = previousAutoDelete
        ChatUIResponsivenessGate.shared.resetForTesting()
        realm = nil
        Realm.Configuration.defaultConfiguration = previousConfiguration
        try super.tearDownWithError()
    }

    func testNewestIncomingOutgoingAndMissedCallsAppearInRecentChats() throws {
        let cases: [(String, Bool, MessageStorageItem.VoIPCallState)] = [
            ("incoming@example.test", false, .received),
            ("outgoing@example.test", true, .made),
            ("missed@example.test", false, .missed)
        ]
        for (jid, outgoing, state) in cases {
            let call = MessageStorageItem()
            call.configureVoIPCallMessage(opponent: jid, owner: owner, date: Date(), isRead: true,
                callId: UUID().uuidString, archivedId: nil, outgoing: outgoing, duration: 0, callState: state)
            XCTAssertTrue(call.save(commitTransaction: true, silentNotifications: true))
            let chat = try chat(owner: owner, jid: jid)
            XCTAssertEqual(chat.lastMessage?.primary, call.primary)
            XCTAssertEqual(chat.lastMessage?.displayAs, .call)
            let preview = try row(owner: owner, jid: jid).message
            XCTAssertFalse(preview.isEmpty)
            XCTAssertEqual(preview, "Call".localizeString(id: "chat_message_call", arguments: []))
        }
    }

    func testOlderArchivedCallPreservesNewerMessageAndChatState() throws {
        let now = Date()
        let text = MessageStorageItem()
        text.owner = owner
        text.opponent = peer
        text.conversationType = .regular
        text.messageId = "newer-text"
        text.body = "A newer message"
        text.date = now
        text.sentDate = now
        text.isRead = true
        XCTAssertTrue(text.save(commitTransaction: true, silentNotifications: true))
        let chat = try chat(owner: owner, jid: peer)
        try realm.write {
            chat.isArchived = true
            chat.unread = 3
            chat.syncUnreadCount = 3
        }

        let stanza = try propose(from: peer, to: owner, id: "old-call")
        XCTAssertTrue(VoIPManager().onReceiveMessage(stanza, owner: owner, archivedDate: now.addingTimeInterval(-3600)))

        XCTAssertEqual(chat.lastMessage?.primary, text.primary)
        XCTAssertEqual(chat.lastMessage?.displayedBody(), "A newer message")
        XCTAssertTrue(chat.isArchived)
        XCTAssertEqual(chat.unread, 3)
        XCTAssertEqual(chat.syncUnreadCount, 3)
        XCTAssertEqual(realm.objects(MessageStorageItem.self).filter("owner == %@ AND opponent == %@", owner, peer).count, 2)
        // Archived chats are excluded from the normal dataset; unarchive only to inspect the row.
        try realm.write { chat.isArchived = false }
        XCTAssertEqual(try row(owner: owner, jid: peer).message, "A newer message")
    }

    func testRepeatedArchivedCallDoesNotDuplicateOrModifyAnotherOwnersChat() throws {
        let otherOwner = "other-\(UUID().uuidString.lowercased())@example.test"
        try addAccount(otherOwner)
        let callId = "same-call-id"
        let date = Date().addingTimeInterval(-60)
        let manager = VoIPManager()
        let first = try propose(from: peer, to: owner, id: callId)
        let second = try propose(from: peer, to: otherOwner, id: callId)
        XCTAssertTrue(manager.onReceiveMessage(first, owner: owner, archivedDate: date))
        XCTAssertTrue(manager.onReceiveMessage(second, owner: otherOwner, archivedDate: date))
        let otherChat = try chat(owner: otherOwner, jid: peer)
        let otherPrimary = try XCTUnwrap(otherChat.lastMessage?.primary)
        try realm.write { otherChat.unread = 2; otherChat.syncUnreadCount = 2 }

        XCTAssertTrue(manager.onReceiveMessage(first, owner: owner, archivedDate: date))

        XCTAssertEqual(realm.objects(MessageStorageItem.self).filter("owner == %@ AND opponent == %@", owner, peer).count, 1)
        XCTAssertEqual(realm.objects(MessageStorageItem.self).filter("owner == %@ AND opponent == %@", otherOwner, peer).count, 1)
        XCTAssertEqual(otherChat.lastMessage?.primary, otherPrimary)
        XCTAssertEqual(otherChat.unread, 2)
        XCTAssertEqual(try row(owner: owner, jid: peer).message,
                       "Call".localizeString(id: "chat_message_call", arguments: []))
        XCTAssertEqual(try row(owner: otherOwner, jid: peer).message,
                       "Call".localizeString(id: "chat_message_call", arguments: []))
        LastChatListSyncPreviewStore.shared.removeAll(for: otherOwner)
    }

    private func addAccount(_ jid: String) throws {
        try realm.write {
            let account = AccountStorageItem()
            account.jid = jid
            account.enabled = true
            realm.add(account)
        }
    }

    private func chat(owner: String, jid: String) throws -> LastChatsStorageItem {
        try XCTUnwrap(realm.object(ofType: LastChatsStorageItem.self,
            forPrimaryKey: LastChatsStorageItem.genPrimary(jid: jid, owner: owner, conversationType: .regular)))
    }

    private func row(owner: String, jid: String) throws -> LastChatsViewController.Datasource {
        let controller = LastChatsViewController()
        controllers.append(controller)
        controller.enabledAccounts.accept([owner])
        controller.showSkeleton.accept(false)
        return try XCTUnwrap(controller.mapDataset(in: realm, showsSpecialMessageBanners: false,
            dismissedInvitePrimaries: []).first { $0.owner == owner && $0.jid == jid })
    }

    private func propose(from: String, to: String, id: String) throws -> DDXMLElement {
        let document = try DDXMLDocument(xmlString: """
        <message type="chat" from="\(from)" to="\(to)">
          <propose xmlns="\(VoIPCall.namespace)" id="\(id)"/>
        </message>
        """, options: 0)
        return try XCTUnwrap(document.rootElement())
    }
}
