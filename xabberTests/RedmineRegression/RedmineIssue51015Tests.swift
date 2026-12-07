import XCTest
import RealmSwift
@testable import xabber

@MainActor
final class RedmineIssue51015Tests: XCTestCase {
    // Regression coverage for https://redmine.redsolution.ru/issues/51015
    func testRedmineIssue51015_notificationsRegression() throws {
        // Arrange
        let previousConfiguration = Realm.Configuration.defaultConfiguration
        let previousCurrentDialog = NotifyManager.shared.currentDialog
        Realm.Configuration.defaultConfiguration = Realm.Configuration(
            inMemoryIdentifier: "RedmineIssue51015Tests-\(name)-\(UUID().uuidString)"
        )
        defer {
            NotifyManager.shared.currentDialog = previousCurrentDialog
            Realm.Configuration.defaultConfiguration = previousConfiguration
        }

        let owner = "romeo@example.org"
        let contact = "juliet@example.org"
        let conversationKey = [contact, owner].prp()
        let realm = try WRealm.safe()
        let chat = LastChatsStorageItem()
        chat.owner = owner
        chat.jid = contact
        chat.conversationType = .regular
        chat.primary = LastChatsStorageItem.genPrimary(jid: contact, owner: owner, conversationType: .regular)
        chat.isPrereaded = true
        chat.syncUnreadCount = 2
        chat.runtimeUnreadCount = 0
        chat.unread = 2
        try realm.write { realm.add(chat, update: .modified) }

        let controller = ChatViewController()
        controller.owner = owner
        controller.jid = contact
        controller.conversationType = .regular
        NotifyManager.shared.currentDialog = conversationKey

        // Act
        controller.handleApplicationDidEnterBackground()
        let afterFirstBackground = try XCTUnwrap(
            realm.object(ofType: LastChatsStorageItem.self, forPrimaryKey: chat.primary)
        )
        controller.willEnterForeground()
        let restoredForegroundDialog = NotifyManager.shared.currentDialog
        controller.handleApplicationDidEnterBackground()
        let afterRepeatedBackground = try XCTUnwrap(
            realm.object(ofType: LastChatsStorageItem.self, forPrimaryKey: chat.primary)
        )

        // Assert
        XCTAssertNil(NotifyManager.shared.currentDialog, "A backgrounded chat must not suppress notifications for its contact")
        XCTAssertFalse(afterFirstBackground.isPrereaded)
        XCTAssertEqual(afterFirstBackground.unread, 2, "Entering background must not auto-read the active conversation")
        XCTAssertEqual(restoredForegroundDialog, conversationKey)
        XCTAssertFalse(afterRepeatedBackground.isPrereaded)
        XCTAssertEqual(afterRepeatedBackground.unread, 2)
    }
    func testIncomingMessageRemainsUnreadAndPreparesNotificationInBackground() throws {
        let previousConfiguration = Realm.Configuration.defaultConfiguration
        let previousCurrentDialog = NotifyManager.shared.currentDialog
        Realm.Configuration.defaultConfiguration = Realm.Configuration(
            inMemoryIdentifier: "Redmine51015-incoming-\(UUID().uuidString)"
        )
        defer {
            NotifyManager.shared.currentDialog = previousCurrentDialog
            Realm.Configuration.defaultConfiguration = previousConfiguration
        }
        let owner = "background51015@example.org"
        let contact = "contact@example.org"
        let realm = try WRealm.safe()
        let chat = LastChatsStorageItem()
        chat.owner = owner
        chat.jid = contact
        chat.conversationType = .regular
        chat.primary = LastChatsStorageItem.genPrimary(jid: contact, owner: owner, conversationType: .regular)
        chat.isPrereaded = true
        try realm.write { realm.add(chat) }
        let controller = ChatViewController()
        controller.owner = owner
        controller.jid = contact
        controller.conversationType = .regular
        NotifyManager.shared.currentDialog = [contact, owner].prp()

        controller.handleApplicationDidEnterBackground()
        XCTAssertNil(NotifyManager.shared.currentDialog)
        XCTAssertFalse(chat.isPrereaded)

        let message = MessageStorageItem()
        message.owner = owner
        message.opponent = contact
        message.conversationType = .regular
        message.messageId = "background-51015"
        message.archivedId = "background-archive-51015"
        message.body = "Message received in background"
        message.legacyBody = message.body
        message.displayAs = .text
        message.date = Date()
        message.sentDate = message.date
        message.outgoing = false
        message.isRead = false
        message.countsAsRuntimeUnread = true
        var result: MessageStorageItem.SaveSideEffects?
        try realm.write { result = message.applyMessagePersistence(in: realm) }

        let stored = try XCTUnwrap(realm.objects(MessageStorageItem.self).first)
        XCTAssertFalse(stored.isRead)
        XCTAssertEqual(chat.unread, 1)
        let notification = try XCTUnwrap(result?.notification)
        XCTAssertEqual(notification.owner, owner)
        XCTAssertEqual(notification.opponent, contact)
        XCTAssertEqual(notification.messageId, "background-archive-51015")
        XCTAssertEqual(notification.message, "Message received in background")
        XCTAssertNil(NotifyManager.shared.currentDialog)

        controller.handleApplicationDidEnterBackground()
        XCTAssertEqual(chat.unread, 1)
        XCTAssertFalse(stored.isRead)
        controller.willEnterForeground()
        XCTAssertEqual(NotifyManager.shared.currentDialog, [contact, owner].prp())
    }

}
