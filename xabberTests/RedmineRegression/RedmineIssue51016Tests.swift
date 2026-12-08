import XCTest
import RealmSwift
import RxSwift
@testable import xabber

final class RedmineIssue51016Tests: XCTestCase {
    // Regression coverage for https://redmine.redsolution.ru/issues/51016
    func testRedmineIssue51016_notificationsRegression() throws {
        // Arrange
        let previousConfiguration = Realm.Configuration.defaultConfiguration
        let previousLockedType = CommonConfigManager.shared.config.locked_conversation_type
        CommonConfigManager.shared.config.locked_conversation_type = ""
        Realm.Configuration.defaultConfiguration = Realm.Configuration(
            inMemoryIdentifier: "RedmineIssue51016Tests-\(name)-\(UUID().uuidString)"
        )
        defer {
            Realm.Configuration.defaultConfiguration = previousConfiguration
            CommonConfigManager.shared.config.locked_conversation_type = previousLockedType
        }

        let owner = "romeo@example.org"
        let contact = "juliet@example.org"
        let neighbor = "mercutio@example.org"
        let realm = try WRealm.safe()
        let chat = makeChat(owner: owner, jid: contact)
        let neighborChat = makeChat(owner: owner, jid: neighbor)
        neighborChat.syncUnreadCount = 7
        neighborChat.unread = 7
        let account = AccountStorageItem()
        account.jid = owner
        account.enabled = true
        try realm.write {
            realm.add(account)
            realm.add([chat, neighborChat], update: .modified)
        }
        let notificationManager = NotifyManager()
        defer {
            notificationManager.bag = DisposeBag()
            notificationManager.unreadsBag = DisposeBag()
        }

        let first = makeMessage(owner: owner, opponent: contact, primary: "live-101", archivedId: "101")
        let second = makeMessage(owner: owner, opponent: contact, primary: "live-102", archivedId: "102")
        let fourth = makeMessage(owner: owner, opponent: contact, primary: "live-104", archivedId: "104")

        // Act
        try realm.write {
            _ = first.applyMessagePersistence(in: realm, silentNotifications: true)
            _ = second.applyMessagePersistence(in: realm, silentNotifications: true)
        }
        XCTAssertEqual(chat.unread, 2)
        XCTAssertTrue(waitForUnread(9, manager: notificationManager))

        try realm.write {
            LastChatUnreadCounter.applySynchronizationSnapshot(
                to: chat,
                count: 3,
                afterId: "100",
                snapshotLastArchiveId: "103",
                in: realm
            )
            _ = fourth.applyMessagePersistence(in: realm, silentNotifications: true)
            _ = makeMessage(
                owner: owner,
                opponent: contact,
                primary: "live-104",
                archivedId: "104"
            ).applyMessagePersistence(in: realm, silentNotifications: true)
            _ = makeMessage(
                owner: owner,
                opponent: contact,
                primary: "live-104",
                archivedId: "104",
                isRead: true,
                countsAsRuntimeUnread: false
            ).applyMessagePersistence(in: realm, silentNotifications: true)
        }

        // Assert
        XCTAssertEqual(chat.syncUnreadCount, 3)
        XCTAssertEqual(chat.runtimeUnreadCount, 1)
        XCTAssertEqual(chat.unread, 4, "Two live messages covered by the snapshot plus one new live message must total four, not be double-counted")
        XCTAssertEqual(neighborChat.unread, 7)
        XCTAssertTrue(waitForUnread(11, manager: notificationManager))
        XCTAssertEqual(
            realm.objects(MessageStorageItem.self)
                .filter("owner == %@ AND opponent == %@", owner, contact)
                .count,
            3,
            "Duplicate live/push replay must retain one stable message row"
        )
        XCTAssertEqual(
            realm.object(ofType: MessageStorageItem.self, forPrimaryKey: "live-104")?.unreadCounterBucket,
            .runtime
        )
    }

    private func waitForUnread(_ expected: Int, manager: NotifyManager, timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if manager.unreadMessagesCount == expected { return true }
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        return manager.unreadMessagesCount == expected
    }

    private func makeChat(owner: String, jid: String) -> LastChatsStorageItem {
        let chat = LastChatsStorageItem()
        chat.owner = owner
        chat.jid = jid
        chat.conversationType = .regular
        chat.primary = LastChatsStorageItem.genPrimary(jid: jid, owner: owner, conversationType: .regular)
        chat.messageDate = Date(timeIntervalSince1970: 1_711_283_200)
        return chat
    }

    private func makeMessage(
        owner: String,
        opponent: String,
        primary: String,
        archivedId: String,
        isRead: Bool = false,
        countsAsRuntimeUnread: Bool = true
    ) -> MessageStorageItem {
        let message = MessageStorageItem()
        message.primary = primary
        message.owner = owner
        message.opponent = opponent
        message.conversationType = .regular
        message.body = primary
        message.legacyBody = primary
        message.displayAs = .text
        message.messageId = primary
        message.archivedId = archivedId
        message.date = Date(timeIntervalSince1970: 1_711_283_200 + (TimeInterval(archivedId) ?? 0))
        message.sentDate = message.date
        message.outgoing = false
        message.isRead = isRead
        message.state = .deliver
        message.countsAsRuntimeUnread = countsAsRuntimeUnread
        return message
    }
}
